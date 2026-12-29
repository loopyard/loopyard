defmodule LoopyardRunner.Keeper do
  @moduledoc """
  `loopyard-keeper` (`c_src/loopyard_keeper.c`), the small C program that
  holds one long-lived child, an agent's process or a terminal's shell, so
  that it outlives the runner: a runner can stop and start again (a
  bundle switch, a new program, a crash) and take the child back where it
  left it. This module starts keepers, finds them, and speaks their
  protocol; `LoopyardRunner.Proc` and `LoopyardRunner.Shell` use it.

  A keeper is its own session, outside the runner's process group, with a
  socket file in a folder of the runner's own (`dir/1`, 0700; the socket
  0600). It takes one runner at a time, and only a process of this same
  user; the runner checks the same of the file and the keeper before it
  talks. Each frame is four bytes of length, a kind and a body, as a
  socket with `packet: 4` reads them (the C file's header lists them).

  **Resuming.** Output is numbered by its byte offset from the child's
  first byte. The runner says where to send from (`from/2`), and releases
  what it has passed on for good (`release/3`), with a cookie of its own
  that the keeper hands to the next runner: for an agent, the line number
  at that offset, so a runner that starts again numbers the same bytes
  with the same line numbers. Input lines carry the mothership's numbers
  and are written once, in order (`input/3`); the keeper says how many it
  took. So nothing is lost or repeated across a runner restart in either
  direction.

  **Bounds.** At most 64 MiB of output not yet released for an agent
  (256 KiB for a shell, which also keeps the last 4 MiB released, for a
  viewer that comes back); past it the keeper stops reading, and the child
  waits in its write: back-pressure, never loss. At most 16 MiB of input
  waiting for the child.

  **Ends.** A child that exits is reported (`{:ended, status}`) after all
  it wrote, and the keeper keeps that until a runner says it is passed on
  (`collected/1`), at most a day. A keeper told to end (`quit/1`) ends the
  child, its session and everything below it. If the keeper dies any
  other way, a guard process it started beside the child ends them: no
  orphans.

  **Versions.** The keeper says its protocol version first. A running
  keeper is the program of the runner that started it, which may be older
  than the runner that adopts it, so this module speaks every version in
  `versions/0`; a keeper change takes effect for children started after
  it. It may be newer too: a runner that goes back from a build finds the
  children that build started. So a keeper of a new version is started
  (`starts/0`) only by builds after the first that reads it
  (`read_before/0`): reading comes one build before starting, and the build
  a machine goes back to can always take back what the one it left started.
  """

  import Bitwise

  @name "loopyard-keeper"
  @versions [1]
  # The version of the keeper this build carries and starts, and the versions
  # the build before this one reads. To bring version 2: a build with
  # `@versions [1, 2]` and nothing else; then, once that one is out,
  # `@starts 2` and `@read_before [1, 2]`. The first byte of a cookie
  # (`LoopyardRunner.Proc`) goes the same way.
  @starts 1
  @read_before [1]
  # The longest socket path a Unix socket takes, with room (macOS: 104).
  @max_path 100

  @typedoc "What a keeper says when a runner attaches."
  @type hello :: %{
          version: pos_integer(),
          mode: :pipes | :shell,
          exited: boolean(),
          out_ended: boolean(),
          status: integer(),
          child: pos_integer(),
          base: non_neg_integer(),
          taken: non_neg_integer(),
          cookie: binary(),
          label: map() | nil
        }

  @doc "The protocol versions this runner speaks with a keeper."
  def versions, do: @versions

  @doc "The protocol version of the keepers this build starts."
  def starts, do: @starts

  @doc "The versions the build before this one speaks: what it may be left to take back."
  def read_before, do: @read_before

  @doc "Whether this runner carries the keeper."
  def carried?, do: LoopyardRunner.Pty.carried?(@name)

  @doc """
  The keeper program, ready to run: always a private copy in the state
  dir's `bin/` named by its hash, never the file in the program's own
  folder, which the next program's start may remove while the keeper runs.
  """
  def path(state_dir \\ LoopyardRunner.state_dir()),
    do: LoopyardRunner.Pty.helper(@name, state_dir, always_copy: true)

  # --- where keepers are ---

  @doc """
  The folder keepers' socket files are in, made if need be: the state
  dir's `keep/`, or, when that path is too long for a socket, a folder of
  this user's own under `/tmp` named for the state dir. `{:ok, dir}` or
  `{:error, text}`: a folder that is a link, someone else's or open to
  others is refused.
  """
  def dir(state_dir \\ LoopyardRunner.state_dir()) do
    File.mkdir_p!(state_dir)
    File.chmod(state_dir, 0o700)
    me = File.stat!(state_dir).uid
    inside = Path.join(state_dir, "keep")

    dir =
      if byte_size(inside) + 30 <= @max_path,
        do: inside,
        else: Path.join("/tmp", "loopyard-keep-#{me}-#{short(state_dir, 12)}")

    with :ok <- make(dir), :ok <- owned(dir, me), do: {:ok, dir}
  end

  defp make(dir) do
    case File.mkdir(dir) do
      :ok -> File.chmod(dir, 0o700)
      {:error, :eexist} -> :ok
      {:error, reason} -> {:error, "cannot make #{dir}: #{:file.format_error(reason)}"}
    end
  end

  defp owned(dir, me) do
    case File.lstat(dir) do
      {:ok, %File.Stat{type: :directory, uid: ^me, mode: mode}} when (mode &&& 0o077) == 0 -> :ok
      _ -> {:error, "#{dir} is not a folder of this user's alone"}
    end
  end

  @doc "The socket file of the keeper for `key` (an agent's process id, a shell's id)."
  def socket(dir, key), do: Path.join(dir, short(key, 24) <> ".sock")

  defp short(text, n),
    do: :sha256 |> :crypto.hash(text) |> Base.encode16(case: :lower) |> binary_part(0, n)

  @doc "Every keeper socket file in `dir`."
  def list(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        for name <- Enum.sort(names), String.ends_with?(name, ".sock"), do: Path.join(dir, name)

      _ ->
        []
    end
  end

  # --- starting ---

  @doc """
  Start a keeper for an agent's process: `spec` has `:exe`, `:args`,
  `:cwd`, `:stderr` and `:env` (the child's whole environment; nothing of
  the runner's own is passed on). `{:ok, socket, keeper_pid, child_pid}` or
  `{:error, text}`.
  """
  def start_pipes(dir, key, label, spec, opts \\ []) do
    socket = socket(dir, key)

    args =
      ["pipes", socket, hex(label), spec.stderr, spec.cwd, spec.exe | spec.args]

    run(args, spec.env, socket, opts)
  end

  @doc "Start a keeper for a login shell of `rows` by `cols`, as `start_pipes/5`."
  def start_shell(dir, key, label, rows, cols, opts \\ []) do
    socket = socket(dir, key)
    args = ["shell", socket, hex(label), Integer.to_string(rows), Integer.to_string(cols)]
    run(args, Map.new(System.get_env()), socket, opts)
  end

  defp hex(label), do: label |> :erlang.term_to_binary() |> Base.encode16(case: :lower)

  defp run(args, env, socket, opts) do
    state_dir = Keyword.get(opts, :state_dir, LoopyardRunner.state_dir())

    with {:ok, exe} <- path(state_dir) |> ok_or("this runner has no keeper") do
      port =
        Port.open({:spawn_executable, String.to_charlist(exe)}, [
          :binary,
          :exit_status,
          :stderr_to_stdout,
          {:args, args},
          {:env, env(env)}
        ])

      case collect(port, "") do
        {"ok " <> pids, 0} ->
          [keeper, child] = pids |> String.trim() |> String.split(" ")
          {:ok, socket, String.to_integer(keeper), String.to_integer(child)}

        {"error " <> why, _} ->
          {:error, String.trim(why)}

        {other, status} ->
          {:error, "the keeper did not start (#{status}): #{String.trim(other)}"}
      end
    end
  rescue
    e -> {:error, "the keeper did not start: #{Exception.message(e)}"}
  end

  defp ok_or({:ok, _} = ok, _text), do: ok
  defp ok_or(_, text), do: {:error, text}

  defp collect(port, acc) do
    receive do
      {^port, {:data, data}} -> collect(port, acc <> data)
      {^port, {:exit_status, status}} -> {acc, status}
    after
      30_000 ->
        Port.close(port)
        {acc, :timeout}
    end
  end

  # Exactly `env`: everything else the runner has is unset.
  defp env(env) do
    unset =
      for {key, _} <- System.get_env(),
          not Map.has_key?(env, key),
          do: {String.to_charlist(key), false}

    unset ++ for {key, value} <- env, do: {String.to_charlist(key), String.to_charlist(value)}
  end

  # --- attaching ---

  @doc """
  Whether what was kept for `key` has surely ended: nothing answers at its
  socket, and a keeper takes its process with it. False when that cannot be
  told: one that answers and was not taken back, or a missing file in
  `/tmp`, which the system sweeps while keepers run.
  """
  def ended?(state_dir \\ LoopyardRunner.state_dir(), key) do
    with {:ok, dir} <- dir(state_dir) do
      case attach(socket(dir, key), 1_000) do
        {:ok, conn, _hello} -> close_with(conn, false)
        {:error, :econnrefused} -> true
        {:error, :enoent} -> not String.starts_with?(dir, "/tmp/loopyard-keep-")
        {:error, _} -> false
      end
    else
      _ -> false
    end
  end

  @doc """
  Attach to the keeper at `socket`: `{:ok, conn, hello}` with the
  connection owned by the caller (passive; `active/1` turns frames into
  messages), `{:error, :taken}` when another runner holds it, or `{:error,
  reason}` (a keeper that is gone leaves `:econnrefused` or `:enoent`).
  """
  def attach(socket, timeout \\ 5_000) do
    with :ok <- mine(socket),
         {:ok, conn} <-
           :gen_tcp.connect({:local, socket}, 0, [:binary, active: false, packet: 4], timeout),
         :ok <- same_user(conn) do
      case :gen_tcp.recv(conn, 0, timeout) do
        {:ok, "h" <> _ = frame} ->
          case decode(frame) do
            {:hello, %{version: v} = hello} ->
              if v in @versions,
                do: {:ok, conn, hello},
                else: close_with(conn, {:error, {:version, v}})

            _ ->
              close_with(conn, {:error, :not_understood})
          end

        {:ok, "n" <> _} ->
          close_with(conn, {:error, :taken})

        {:ok, _} ->
          close_with(conn, {:error, :not_understood})

        {:error, reason} ->
          close_with(conn, {:error, reason})
      end
    end
  end

  defp close_with(conn, result) do
    :gen_tcp.close(conn)
    result
  end

  # The file is a socket of this user's: a keeper never speaks to anyone
  # else's, and a runner never feeds a stranger's.
  defp mine(socket) do
    with {:ok, %File.Stat{type: type, uid: uid}} <- File.lstat(socket),
         {:ok, %File.Stat{uid: me}} <- File.stat(Path.dirname(socket)) do
      if type == :other and uid == me, do: :ok, else: {:error, :not_ours}
    end
  end

  defp same_user(conn) do
    with {:ok, %File.Stat{uid: me}} <- File.stat(LoopyardRunner.state_dir()) |> or_home(),
         {:ok, uid} <- peer_uid(conn, :os.type()) do
      if uid == me, do: :ok, else: close_with(conn, {:error, :not_ours})
    else
      :unknown -> :ok
      _ -> close_with(conn, {:error, :not_ours})
    end
  end

  defp or_home({:ok, _} = ok), do: ok
  defp or_home(_), do: File.stat(System.user_home!())

  # LOCAL_PEERCRED (SOL_LOCAL 0, option 1) on macOS: a xucred, whose
  # second word is the uid. SO_PEERCRED on Linux: pid, uid, gid.
  defp peer_uid(conn, {:unix, :darwin}) do
    case :inet.getopts(conn, [{:raw, 0, 1, 76}]) do
      {:ok, [{:raw, 0, 1, <<_version::native-32, uid::native-32, _::binary>>}]} -> {:ok, uid}
      _ -> :error
    end
  end

  defp peer_uid(conn, {:unix, :linux}) do
    case :inet.getopts(conn, [{:raw, 1, 17, 12}]) do
      {:ok, [{:raw, 1, 17, <<_pid::native-32, uid::native-32, _gid::native-32>>}]} -> {:ok, uid}
      _ -> :error
    end
  end

  defp peer_uid(_conn, _os), do: :unknown

  @doc "Frames from the keeper arrive as `{:tcp, conn, frame}` messages to the owner."
  def active(conn), do: :inet.setopts(conn, active: true)

  # --- what a runner says ---

  @doc "Send output from byte `offset` on."
  def from(conn, offset), do: send_frame(conn, ["f", <<offset::64>>])

  @doc "Output before byte `offset` is passed on for good; `cookie` is kept for the next runner."
  def release(conn, offset, cookie) when byte_size(cookie) <= 1024,
    do: send_frame(conn, ["r", <<offset::64>>, cookie])

  @doc "Input line `n` (with its newline), written to the child once, in order."
  def input(conn, n, data), do: send_frame(conn, ["i", <<n::64>>, data])

  @doc "Bytes typed into a shell."
  def data(conn, bytes), do: send_frame(conn, ["d", bytes])

  @doc "A shell's terminal is now `rows` by `cols`."
  def size(conn, rows, cols),
    do: send_frame(conn, ["z", <<clamp(rows)::16, clamp(cols)::16>>])

  @doc "The child's end is passed on: the keeper may go."
  def collected(conn), do: send_frame(conn, "x")

  @doc "End the child, its session and everything below it, and the keeper."
  def quit(conn), do: send_frame(conn, "q")

  defp clamp(n), do: n |> max(1) |> min(1000)

  defp send_frame(conn, frame) do
    case :gen_tcp.send(conn, frame) do
      :ok -> :ok
      {:error, _} -> :closed
    end
  end

  @doc """
  End every keeper in `dir` that answers: the machine was removed, or its
  runner is being taken off. A keeper held by another runner (`:taken`)
  is asked again for a few seconds (a runner just stopped may not have
  let go yet), then told nothing. Answers how many were told.
  """
  def end_all(dir) do
    dir
    |> list()
    |> Enum.count(&end_one(&1, 20))
  end

  # A runner that was just stopped may not have let go yet: asked again,
  # for a few seconds.
  defp end_one(socket, tries) do
    case attach(socket, 2_000) do
      {:ok, conn, _hello} ->
        quit(conn)
        # It answers by going: wait for that, briefly.
        _ = :gen_tcp.recv(conn, 0, 3_000)
        :gen_tcp.close(conn)
        true

      {:error, reason} when reason in [:econnrefused, :enoent] ->
        File.rm(socket)
        false

      {:error, :taken} when tries > 0 ->
        Process.sleep(250)
        end_one(socket, tries - 1)

      _ ->
        false
    end
  end

  # --- what a keeper says ---

  @doc "One frame from a keeper, as a term."
  def decode(
        <<"h", version::16, mode, flags, status::signed-32, child::32, base::64, taken::64,
          cookie_len::16, rest::binary>>
      )
      when byte_size(rest) >= cookie_len do
    <<cookie::binary-size(^cookie_len), label::binary>> = rest

    {:hello,
     %{
       version: version,
       mode: if(mode == ?t, do: :shell, else: :pipes),
       exited: (flags &&& 1) != 0,
       out_ended: (flags &&& 2) != 0,
       status: status,
       child: child,
       base: base,
       taken: taken,
       cookie: cookie,
       label: label(label)
     }}
  end

  def decode(<<"o", offset::64, bytes::binary>>), do: {:output, offset, bytes}
  def decode(<<"t", n::64>>), do: {:taken, n}
  def decode(<<"e", status::signed-32>>), do: {:ended, status}
  def decode(<<"n", text::binary>>), do: {:refused, text}
  def decode(_other), do: :unknown

  defp label(bytes) do
    case :erlang.binary_to_term(bytes, [:safe]) do
      %{} = map -> map
      _ -> nil
    end
  rescue
    _ -> nil
  end
end
