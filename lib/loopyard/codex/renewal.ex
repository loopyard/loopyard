defmodule Loopyard.Codex.Renewal do
  @moduledoc """
  Renewing a ChatGPT sign-in, with OpenAI's own Codex: it is given the
  sign-in in a home of its own, asked to renew it (`account/read` with
  `refreshToken`, its app server), and what it wrote there is read back.

  The renewal token works once, so what Codex got for it must not be lost:
  the home is the account's own under Loopyard's, and one left by a server
  that ended meanwhile is read first the next time.
  """
  alias Loopyard.Codex.Credentials
  alias Loopyard.CodexSignIn
  alias Loopyard.Inference.SignInCLI
  alias LoopyardRunner.{OS, Tools}

  @wait_ms 90_000
  @end_ms 10_000

  @doc """
  `{:ok, credential}` renewed; `:refused` when OpenAI no longer takes it;
  `{:error, why}` when it could not be asked.
  """
  def renew(id, credential) do
    home = Loopyard.path(["accounts", id <> ".renewing"])
    left = with {:ok, text} <- File.read(file(home)), do: text, else: (_ -> "")

    if kept?(left, credential) do
      {:ok, left}
    else
      with {:ok, codex} <- codex(), :ok <- room(home), do: ask(codex, home, credential)
    end
  end

  defp kept?(new, old), do: Credentials.newer?(new, old) or Credentials.replaces?(new, old)

  # What comes back can be had once. With no room to write it down, the
  # sign-in would be spent and lost, so none is asked for.
  defp room(home) do
    file = home <> ".room"
    made = File.write(file, :binary.copy(<<1>>, 1_000_000), [:sync])
    File.rm(file)

    case made do
      :ok -> :ok
      {:error, _} -> {:error, "There is no room on this server's disk to renew this sign-in."}
    end
  end

  @doc "What was renewed is kept: its home goes."
  def done(id), do: File.rm_rf(Loopyard.path(["accounts", id <> ".renewing"]))

  defp ask(codex, home, credential) do
    File.rm_rf!(home)
    File.mkdir_p!(home)
    File.chmod!(home, 0o700)
    Loopyard.write_private!(file(home), credential)

    vars =
      case Application.get_env(:loopyard, :codex_renew_url) do
        nil -> %{}
        url -> %{"CODEX_REFRESH_TOKEN_URL_OVERRIDE" => url}
      end

    case SignInCLI.open(
           codex,
           ["app-server"],
           "CODEX_HOME",
           Map.put(vars, "RUST_LOG", "off"),
           home
         ) do
      {:ok, port, ^home} ->
        pid = with {:os_pid, pid} <- Port.info(port, :os_pid), do: pid, else: (_ -> nil)

        for m <- [
              %{
                "id" => 1,
                "method" => "initialize",
                "params" => %{"clientInfo" => %{"name" => "loopyard", "version" => "2"}}
              },
              %{"method" => "initialized"},
              %{"id" => 2, "method" => "account/read", "params" => %{"refreshToken" => true}}
            ],
            do: Port.command(port, Jason.encode!(m) <> "\n")

        answer = answer(port, "", System.monotonic_time(:millisecond) + @wait_ms)
        # Read only once it has ended: it may still be writing.
        finish(port, pid)
        now = with {:ok, text} <- File.read(file(home)), do: text, else: (_ -> "")

        cond do
          kept?(now, credential) ->
            {:ok, now}

          match?(%{"result" => %{"account" => nil, "requiresOpenaiAuth" => true}}, answer) ->
            :refused

          true ->
            {:error, "OpenAI could not be reached to renew this sign-in."}
        end

      :error ->
        {:error, "Codex could not be started to renew this sign-in."}
    end
  rescue
    # Its port ended as it was written to. Nothing of the sign-in is said.
    ArgumentError -> {:error, "Codex ended before it renewed this sign-in."}
  end

  defp answer(port, buffer, until) do
    receive do
      {^port, {:data, data}} ->
        lines = String.split(buffer <> data, "\n")

        found =
          Enum.find_value(Enum.drop(lines, -1), fn line ->
            case Jason.decode(line) do
              {:ok, %{"id" => 2} = m} -> m
              _ -> nil
            end
          end)

        found || answer(port, List.last(lines), until)

      {^port, {:exit_status, _}} ->
        nil
    after
      max(until - System.monotonic_time(:millisecond), 0) -> nil
    end
  end

  # Its input closed, it ends by itself; else it is told to.
  defp finish(port, pid) do
    if Port.info(port), do: Port.close(port)
    if pid && not gone?(pid, @end_ms), do: OS.signal("TERM", [pid])
    if pid && not gone?(pid, @end_ms), do: OS.signal("KILL", [pid])
  rescue
    ArgumentError -> :ok
  end

  defp gone?(pid, left) do
    cond do
      OS.alive([pid]) == [] ->
        true

      left <= 0 ->
        false

      true ->
        Process.sleep(200)
        gone?(pid, left - 200)
    end
  end

  defp file(home), do: Path.join(home, "auth.json")

  defp codex do
    if path = CodexSignIn.codex() do
      {:ok, path}
    else
      Tools.ensure("codex", nil, fn _ -> :ok end)

      case CodexSignIn.codex() do
        nil -> {:error, "Codex could not be installed here to renew this sign-in."}
        path -> {:ok, path}
      end
    end
  end
end
