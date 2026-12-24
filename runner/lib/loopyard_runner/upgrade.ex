defmodule LoopyardRunner.Upgrade do
  @moduledoc """
  Taking the server's build of Loopyard over the machine link, trying it,
  and going back by itself when it does not prove itself.

  The server says which build it runs when this runner's differs
  (`{:run_build, build, sha, size, how}`, `Loopyard.Wire`). The runner pulls
  the program from it over the same link, one part of `part_bytes/0` at a
  time (`{:build_part, sha, n}`, a Tether call), into a file beside its own
  program, and checks the whole file's SHA-256 against the hash the server
  gave: the link is TLS 1.3 held to the server's key, so the hash and the
  bytes both come from the server and nothing else. Only then is the file
  made runnable, and run once (`version`, which also unpacks it) to see it
  says the build it was offered.

  Everything lives beside the installed program (`exe`, the path launchd
  starts, `~/.local/bin/loopyard`), so every switch is a rename within one
  folder:

    * `exe` is always the last program that proved itself here. It is never
      replaced by one that has not.
    * `exe.next` is the new program, verified; `exe.next.part` and
      `exe.next.want` the transfer under way (resumed from the last whole
      part after a cut).
    * `exe.trial` says what is to be tried (from, to, sha, the deadline),
      written before the runner stops. The launcher of `exe`
      (`rel/launcher.sh`) claims it at the next `runner start`, starts
      `exe.next` in its place with a watch on the deadline, and, at the
      start after one that did not prove itself, goes back to `exe` and
      keeps the trial as `exe.refused`. The decision is in the program that
      is known to work here, so a new program too broken to start at all
      is still gone from, and a crash loop is one bounce.
    * When the server acknowledges the new build attached
      (`{:build_good, build}`), the new runner marks the trial good (one
      rename the watch can no longer win), keeps `exe` as `exe.previous`
      and renames `exe.next` over `exe`: the switch is that one rename.
    * `exe.refused` is what was refused and why: said in every hello until
      the server offers another build or an owner presses Try again.

  The files are the user's own: the program 0700, the records 0600, in a
  folder no one else can write. A transfer is written only to a file this
  process made (never through a link or into one that was there), and a
  part file kept from before is taken up only when it is the file that was
  checked.

  A runner too old for this is still brought up to date the old way when
  the server turns it away (`LoopyardRunner.Update`).
  """

  import Bitwise

  @part Keel.Transfer.part_bytes()
  # No build of Loopyard comes near this; a larger size is not one.
  @most 536_870_912
  # How long a new program has to attach and be acknowledged.
  @deadline_s 180
  @record_max 8_192
  @keys ~w(from to sha size at deadline claim reason kernel)

  @doc "The size of one part of a program sent over the link."
  def part_bytes, do: @part

  @doc "The largest program taken."
  def most_bytes, do: @most

  @doc "Seconds a new program has to be acknowledged, unless told otherwise."
  def deadline_s, do: @deadline_s

  @doc "This program's build, as the launcher names it (`LOOPYARD_BUILD`); nil from a checkout."
  def own do
    case System.get_env("LOOPYARD_BUILD") do
      build when is_binary(build) and build != "" -> build
      _ -> nil
    end
  end

  @doc "The program this kind of machine runs, as the server keeps builds: `loopyard-macos-arm64`."
  def program, do: LoopyardRunner.Update.build_name()

  @doc "Whether `sha` is a SHA-256 as the server writes one: 64 lower-case hex digits."
  def sha?(sha), do: is_binary(sha) and sha =~ ~r/\A[0-9a-f]{64}\z/

  def next(exe), do: exe <> ".next"
  def partial(exe), do: exe <> ".next.part"
  def want(exe), do: exe <> ".next.want"
  def trial(exe), do: exe <> ".trial"
  def trying(exe), do: exe <> ".trial.trying"
  def good(exe), do: exe <> ".trial.good"
  def expired(exe), do: exe <> ".trial.expired"
  def refused(exe), do: exe <> ".refused"
  def previous(exe), do: exe <> ".previous"

  @doc """
  Whether something starts this runner again when it stops: launchd, from
  its own login item. Started by hand, it does not stop itself to switch.
  """
  def kept? do
    LoopyardRunner.Login.started_by(:runner) == {"service", nil}
  rescue
    _ -> false
  end

  # --- where it stands ---

  @doc """
  What this runner says of its program in its hello (the "update" fact):
  on trial, refusing a build, or nil.
  """
  def report(nil, _build), do: nil

  def report(exe, build) do
    cond do
      on_trial?(exe, build) ->
        %{"state" => "trying", "build" => build, "from" => record(trying(exe))["from"]}

      refusal = record(refused(exe)) ->
        failed(refusal)

      true ->
        nil
    end
  end

  @doc "The report of a refused build."
  def failed(refusal) do
    %{
      "state" => "failed",
      "build" => refusal["to"],
      "from" => refusal["from"],
      "reason" => refusal["reason"] || "it did not prove itself",
      "went_back" => Map.has_key?(refusal, "claim")
    }
    |> Map.reject(fn {_k, v} -> is_nil(v) end)
  end

  @doc "Whether this program is the one on trial (started from `exe.next`, not yet good)."
  def on_trial?(nil, _build), do: false

  def on_trial?(exe, build) do
    is_binary(build) and match?(%{"to" => ^build}, record(trying(exe)))
  end

  @doc "Whether the build with `sha` was refused here."
  def refused?(exe, sha), do: match?(%{"sha" => ^sha}, record(refused(exe)))

  @doc "Forget a refusal: another build was offered, or an owner pressed Try again."
  def forget_refusal(exe), do: File.rm(refused(exe))

  @doc "Refuse the build `sha` without having tried it: it could not be taken or checked."
  def refuse(exe, from, to, sha, reason) do
    write_record(refused(exe), %{
      "from" => from,
      "to" => to,
      "sha" => sha,
      "at" => System.os_time(:second),
      "reason" => reason
    })
  end

  # --- taking it ---

  @doc """
  Pull the build `sha` of `size` bytes with `call` (`n -> {:ok, bytes} |
  {:error, reason}`, one part at a time), resuming a transfer cut short,
  then check and stage it as `exe.next`. `progress` hears the bytes so
  far now and then. `:ok`, `{:cut, text}` (the link went: it resumes),
  `{:gone, text}` (the server has another build now), or `{:error, text}`
  (this build cannot be taken: refuse it).
  """
  def take(exe, build, sha, size, call, progress \\ fn _ -> :ok end) do
    with :ok <- takeable(exe, sha, size),
         :ok <- want_record(exe, sha, size) do
      ask = fn n ->
        case call.(n) do
          {:error, :unknown_build} -> {:error, :gone}
          other -> other
        end
      end

      told = fn {have, _of} -> if rem(have, 8) == 0, do: progress.(have * @part) end

      case Keel.Transfer.take(ask, size, partial(exe),
             resume: resumable?(exe, sha, size),
             told: told
           ) do
        :ok -> stage(exe, build, sha)
        {:error, :gone, _} -> {:gone, "the server no longer has that build"}
        {:error, :bad, text} -> {:error, text}
        {:error, :cut, text} -> {:cut, text}
      end
    end
  end

  defp takeable(exe, sha, size) do
    cond do
      not sha?(sha) ->
        {:error, "the server's hash is not a SHA-256"}

      not (is_integer(size) and size > 0 and size <= @most) ->
        {:error, "the size is not a program's"}

      true ->
        safe_place(exe)
    end
  end

  @doc """
  Whether the program's folder is one only this user can change, and the
  program a plain file there: `:ok` or `{:error, text}`. Anything else (a
  folder others can write, a link where the program should be) is not
  changed by a runner.
  """
  def safe_place(exe) do
    dir = Path.dirname(exe)

    with {:ok, %File.Stat{type: :regular, uid: uid}} <- File.lstat(exe),
         {:ok, %File.Stat{type: :directory, uid: ^uid, mode: mode}} <- File.lstat(dir),
         0 <- mode &&& 0o022 do
      :ok
    else
      _ ->
        {:error,
         "#{exe} is not a plain file in a folder only its owner can change, so it is not " <>
           "replaced here; put the server's loopyard program there by hand"}
    end
  end

  # The part file beside the program is gone on from only when it was
  # started for this same build (`exe.next.want`); how it is written, and
  # when a part file is taken up, is `Keel.Transfer`'s, the same as a
  # kernel's bundles.
  defp resumable?(exe, sha, size) do
    match?(%{"sha" => ^sha}, record(want(exe))) and
      record(want(exe))["size"] == Integer.to_string(size)
  end

  defp want_record(exe, sha, size) do
    if resumable?(exe, sha, size) do
      :ok
    else
      File.rm(partial(exe))

      case write_record(want(exe), %{"sha" => sha, "size" => size}) do
        :ok -> :ok
        {:error, reason} -> {:error, "could not write beside #{exe}: #{inspect(reason)}"}
      end
    end
  end

  # The whole file against the hash the server gave, read a part at a
  # time; only then is it made runnable and put where the launcher tries it,
  # and run once to see it says the build it was offered.
  defp stage(exe, build, sha) do
    part = partial(exe)

    if hash(part) == sha do
      next = next(exe)

      with :ok <- File.chmod(part, 0o700),
           :ok <- File.rename(part, next),
           _ <- File.rm(want(exe)),
           :ok <- says(next, build) do
        :ok
      else
        {:error, text} when is_binary(text) ->
          File.rm(next)
          {:error, text}

        {:error, reason} ->
          File.rm(next)
          {:error, "could not put the new program beside #{exe}: #{inspect(reason)}"}
      end
    else
      File.rm(part)
      File.rm(want(exe))
      {:error, "the program that arrived does not match the server's hash"}
    end
  end

  @doc "The SHA-256 of a file, in lower-case hex, read a part at a time."
  defdelegate hash(file), to: Keel.Transfer, as: :sha_file

  # Run once, it starts (the first start unpacks it, which takes a while on
  # a slow disk) and says the build it was offered as.
  defp says(file, build) do
    task =
      Task.async(fn ->
        System.cmd(file, ["version"], stderr_to_stdout: true, env: [{"LOOPYARD_EXE_AS", nil}])
      end)

    case Task.yield(task, 120_000) || Task.shutdown(task, :brutal_kill) do
      {:ok, {out, 0}} ->
        if String.contains?(out, "(build #{build})"),
          do: :ok,
          else: {:error, "the new program says it is another build: #{String.trim(out)}"}

      {:ok, {out, status}} ->
        {:error, "the new program did not start (#{status}): #{String.trim(out)}"}

      nil ->
        {:error, "the new program did not start within two minutes"}
    end
  end

  # --- trying it ---

  @doc """
  Write down the trial, for the launcher to start at the runner's next
  start: from this build to `to`, by its hash, with `deadline` seconds to
  be acknowledged. `linked?`: whether this program's kernel is linked to the
  server, which the new one's must be then too (`waits_for/1`).
  """
  def ready(exe, from, to, sha, deadline \\ @deadline_s, linked? \\ false) do
    write_record(trial(exe), %{
      "from" => from,
      "to" => to,
      "sha" => sha,
      "at" => System.os_time(:second),
      "deadline" => deadline,
      "kernel" => if(linked?, do: "linked", else: "not linked")
    })
  end

  @doc """
  What a program the server acknowledged must still do to be this
  machine's, or nil. The server saw its runner; were its kernel's own link
  one that never comes up, nothing it runs could be replaced after that but
  by another program. Only asked where the program before it was linked
  (a server may not let the kernel link through at all), and written down
  as the reason, for when the trial's time runs out first.
  """
  def waits_for(exe, linked? \\ LoopyardRunner.UnderKernel.linked?()) do
    trial = record(trying(exe)) || %{}

    if trial["kernel"] == "linked" and not linked? do
      why = "its kernel did not link to the server"
      if trial["reason"] == nil, do: File.write(trying(exe), "reason=#{why}\n", [:append])
      why
    end
  end

  @doc """
  The server acknowledged this build, on trial: it becomes the program.
  `:ok`, or `{:error, text}` (the watch ended the trial first: this
  program is on its way out).
  """
  def promote(exe) do
    case File.rename(trying(exe), good(exe)) do
      :ok ->
        keep_previous(exe)

        case File.rename(next(exe), exe) do
          :ok ->
            File.rm(good(exe))
            :ok

          {:error, reason} ->
            # The launcher finishes it at the next start (`.trial.good`).
            {:error, "could not put the new program in place: #{inspect(reason)}"}
        end

      {:error, _} ->
        {:error, "the trial was over before the acknowledgement came"}
    end
  end

  # The program that was good until now stays, beside it, for a person to
  # put back by hand (`mv loopyard.previous loopyard`).
  defp keep_previous(exe) do
    tmp = previous(exe) <> ".tmp"
    File.rm(tmp)

    with {:error, _} <- File.ln(exe, tmp), do: File.cp(exe, tmp)
    File.rename(tmp, previous(exe))
  end

  # --- records: `key=value` lines, as the launcher writes and reads them ---

  @doc """
  A record kept beside the program, or nil: only a plain file, small,
  of text, and only the keys a record has.
  """
  def record(path) do
    with {:ok, %File.Stat{type: :regular, size: size}} when size <= @record_max <-
           File.lstat(path),
         {:ok, text} <- File.read(path),
         true <- String.valid?(text) do
      for line <- String.split(text, "\n", trim: true),
          [key, value] <- [String.split(line, "=", parts: 2)],
          key in @keys,
          into: %{},
          do: {key, String.slice(value, 0, 1_000)}
    else
      _ -> nil
    end
  end

  # Written whole: to a file made for it, then renamed into place.
  defp write_record(path, map) do
    tmp = path <> ".tmp"
    File.rm(tmp)

    text =
      for {key, value} <- map, value != nil, key in @keys, into: "" do
        "#{key}=#{value |> to_string() |> String.replace("\n", " ")}\n"
      end

    with {:ok, io} <- File.open(tmp, [:write, :exclusive, :binary, :raw]),
         :ok <- File.chmod(tmp, 0o600),
         :ok <- IO.binwrite(io, text),
         :ok <- File.close(io) do
      File.rename(tmp, path)
    end
  end
end
