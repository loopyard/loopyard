defmodule LoopyardRunner.Update do
  @moduledoc """
  Bringing this machine's Loopyard up to the server's, when the server turns
  the runner away as speaking another version (`unwelcome`).

  The server's own build for this kind of machine is fetched from
  `/download/<file>`, held to the server's key like everything else the
  runner fetches (`LoopyardRunner.Fetch`), and checked by running it once.
  Only then does it take the place of the program this runner was started
  from, in one rename, so the file is always one whole build or the other.
  The runner then stops: launchd starts the new one where `runner install`
  keeps it going, and someone running it by hand starts it again.

  This is the one way a program still comes over https, and only for this
  case: a runner that speaks another version cannot be let onto the link,
  so the link cannot carry the program to it. Every other update comes over
  the link, verified, tried and gone back from by itself
  (`LoopyardRunner.Upgrade`); nothing else is to use this path.
  """

  alias LoopyardRunner.Fetch

  @doc "The file the server keeps for this kind of machine: `loopyard-macos-arm64` and so on."
  def build_name do
    os =
      case :os.type() do
        {:unix, :darwin} -> "macos"
        _ -> "linux"
      end

    arch = :erlang.system_info(:system_architecture) |> to_string()
    arch = if arch =~ ~r/^(aarch64|arm)/, do: "arm64", else: "x86_64"
    "loopyard-#{os}-#{arch}"
  end

  @doc """
  Put the server's build where this runner's program is: `:ok`, or
  `{:error, text}` with the program as it was. `exe` is that program
  (`LOOPYARD_EXE`, set by the packed build); nil when run from a checkout,
  which is not updated this way.
  """
  def replace(nil, _url, _pin),
    do:
      {:error, "this runner was not started from the packed loopyard file, so it is not replaced"}

  def replace(exe, url, pin) do
    new = exe <> ".new"

    with :ok <- Fetch.download(url, pin, "/download/" <> build_name(), new),
         :ok <- File.chmod(new, 0o755),
         :ok <- starts?(new),
         :ok <- File.rename(new, exe) do
      :ok
    else
      {:error, text} when is_binary(text) ->
        File.rm(new)
        {:error, text}

      {:error, reason} ->
        File.rm(new)
        {:error, inspect(reason)}
    end
  end

  # A build that does not start is not put in place. The first start of a
  # new build unpacks it, which takes a while on a slow disk.
  defp starts?(file) do
    task = Task.async(fn -> System.cmd(file, ["version"], stderr_to_stdout: true) end)

    case Task.yield(task, 120_000) || Task.shutdown(task, :brutal_kill) do
      {:ok, {_out, 0}} ->
        :ok

      {:ok, {out, status}} ->
        {:error, "the new build did not start (#{status}): #{String.trim(out)}"}

      nil ->
        {:error, "the new build did not start within two minutes"}
    end
  end
end
