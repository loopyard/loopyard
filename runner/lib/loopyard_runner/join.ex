defmodule LoopyardRunner.Join do
  @moduledoc """
  Asking to join a server with the one-time code in its command, and
  waiting for an owner there to allow it.

  The runner posts the code to the server, over TLS held to the server's
  key (`Loopyard.Pin`), with this machine's name, its model and macOS, and
  the certificate of its own key (`LoopyardRunner.MachineKey`). That makes
  a request on the server, bound to this key; nothing is let in by it. An
  owner allows it there, having checked the key's end against the one this
  side prints, or turns it away.

  Until then the runner asks after its request (`wait/5`), over the same
  pinned https, by the code and its key's pin: the server holds each
  question up to ten seconds and answers as soon as someone decides, so
  the answer is heard at once and the asking never runs hot. The code, the
  server's name and when the request runs out are kept in the runner's
  folder (`asking.json`, owner-only) while it waits, so a runner started
  again (launchd's, after a restart) goes on waiting for the same answer.
  The machine link is not used to wait: the server turns away an unallowed
  key there before any message.

  Nothing secret goes either way: the code works once, for an hour, and
  buys only the request; the private key stays here.
  """

  @timeout 15_000
  @file_name "asking.json"

  @typedoc "What became of a request."
  @type answer ::
          {:asking, server :: String.t(), expires_at :: integer()}
          | {:allowed, name :: String.t(), server :: String.t()}
          | {:refused, server :: String.t()}
          | {:expired, server :: String.t()}

  @doc """
  Ask to join: `{:asking, server, expires_at}` (waiting for an owner),
  `{:allowed, name, server}` (this key is already that server's machine
  `name`), or `{:error, text}`, the server's own words where it gave them.
  """
  def ask(url, pin, code, name, certificate, facts \\ %{}) do
    body =
      URI.encode_query(
        %{"name" => name, "certificate" => Base.encode64(certificate)}
        |> Map.merge(Map.take(facts, ["model", "system"]))
      )

    case LoopyardRunner.Fetch.request(url, pin, "POST", "/machines/join/" <> code, body) do
      {:ok, 200, text} ->
        read(text)

      {:ok, status, text} when status in [400, 403, 404] and text != "" ->
        {:error, String.trim(text)}

      {:ok, _status, _text} ->
        {:error,
         "The server did not take that code: it works once, for an hour. " <>
           "Open the server's Add a machine page for a new command."}

      {:error, text} ->
        {:error, text}
    end
  end

  @doc """
  What became of the request made with `code` by the key `key_pin`, the
  server holding the question a while if nobody has answered: an `answer`,
  `:unknown` when the server has no such request (it ran out long ago, or
  the machine it became was removed), or `{:error, text}` when the server
  could not be asked.
  """
  def answer(url, pin, code, key_pin) do
    body = URI.encode_query(%{"key" => key_pin})

    case LoopyardRunner.Fetch.request(url, pin, "POST", "/machines/join/#{code}/wait", body) do
      {:ok, 200, text} -> read(text)
      {:ok, 404, _text} -> :unknown
      {:ok, status, _text} -> {:error, "The server answered #{status}."}
      {:error, text} -> {:error, text}
    end
  end

  defp read(text) do
    case String.split(String.trim(text), "\n") do
      ["asking", server, expires | _] ->
        case Integer.parse(expires) do
          {at, ""} -> {:asking, server, at}
          _ -> {:error, "The server's answer was not understood."}
        end

      ["allowed", name, server | _] ->
        {:allowed, name, server}

      ["refused", server | _] ->
        {:refused, server}

      ["expired", server | _] ->
        {:expired, server}

      _ ->
        {:error, "The server's answer was not understood."}
    end
  end

  @doc """
  Wait for an owner's answer to the request kept in `asking`
  (`%{"url", "code", "server", "expires_at"}`), made by the key `key_pin`
  and held to the server's `pin`. Returns `{:allowed, name, server}`,
  `{:refused, server}` or `{:expired, server}`; it never gives up before
  the request runs out. When the server cannot be reached it says so once
  through `say` and tries again, a little longer apart each time (at most
  half a minute), until the request would have run out.
  """
  def wait(asking, pin, key_pin, say \\ fn _ -> :ok end, opts \\ []) do
    pause = Keyword.get(opts, :pause, 2_000)
    loop(asking, pin, key_pin, say, pause, nil)
  end

  defp loop(asking, pin, key_pin, say, pause, failing) do
    %{"url" => url, "code" => code, "server" => server, "expires_at" => until} = asking
    asked_at = System.monotonic_time(:millisecond)

    case answer(url, pin, code, key_pin) do
      {:asking, _server, _at} ->
        if failing, do: say.("#{server} answers again. Still waiting to be allowed.")
        # The server held the question; one that came back at once (a
        # proxy, a server about to stop) is not asked again at once.
        took = System.monotonic_time(:millisecond) - asked_at
        if took < pause, do: Process.sleep(pause - took)
        loop(asking, pin, key_pin, say, pause, nil)

      {:error, text} ->
        if System.os_time(:millisecond) > until + 5 * 60_000 do
          {:expired, server}
        else
          if failing == nil,
            do:
              say.(
                "Cannot reach #{server} just now (#{String.replace_prefix(text, "Cannot reach the server: ", "")}). Still waiting; trying again by itself."
              )

          wait_ms = min(max((failing || 0) * 2, 5_000), 30_000)
          Process.sleep(min(wait_ms, pause * 15))
          loop(asking, pin, key_pin, say, pause, wait_ms)
        end

      :unknown ->
        {:expired, server}

      done ->
        done
    end
  end

  @doc "Where a request being waited for is kept."
  def file, do: Path.join(LoopyardRunner.state_dir(), @file_name)

  @doc "Keep the request being waited for, owner-only."
  def keep(%{} = asking) do
    dir = LoopyardRunner.state_dir()
    File.mkdir_p!(dir)
    File.chmod(dir, 0o700)
    temp = file() <> ".new"
    File.write!(temp, "")
    File.chmod!(temp, 0o600)
    File.write!(temp, JSON.encode!(asking))
    File.rename!(temp, file())
  end

  @doc "The request being waited for, or nil."
  def kept do
    with {:ok, json} <- File.read(file()),
         {:ok, %{"url" => url, "code" => code, "server" => server, "expires_at" => at} = asking}
         when is_binary(url) and is_binary(code) and is_binary(server) and is_integer(at) <-
           JSON.decode(json) do
      asking
    else
      _ -> nil
    end
  end

  @doc """
  Keep what the server this machine joined is called, as it said it when
  it allowed this machine, for the runner's lines to name it by.
  """
  def keep_server(server) when is_binary(server) do
    dir = LoopyardRunner.state_dir()
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "server-name"), server)
  end

  @doc "What the server this machine joined is called, or nil when it was never said."
  def server do
    case File.read(Path.join(LoopyardRunner.state_dir(), "server-name")) do
      {:ok, name} -> if String.trim(name) != "", do: String.trim(name)
      _ -> nil
    end
  end

  @doc "Forget the request: it was answered, or ran out."
  def forget, do: File.rm(file())

  @doc """
  After a refusal or a request that ran out: forget the request and the
  key it asked with, which no server holds a place for. What else is left
  is said by `leftovers/0`.
  """
  def give_up do
    forget()
    File.rm(LoopyardRunner.MachineKey.file())
    :ok
  end

  @doc """
  What remains of Loopyard on this machine once it has given up, as a
  command that removes it: the program, the files it unpacks itself into,
  and the runner's folder. Nil when none of them is there.
  """
  def leftovers do
    home = System.user_home() || "~"

    paths =
      [
        System.get_env("LOOPYARD_EXE"),
        Path.join(home, ".local/share/loopyard"),
        LoopyardRunner.state_dir()
      ]
      |> Enum.filter(&(is_binary(&1) and File.exists?(&1)))
      |> Enum.uniq()
      |> Enum.map(&tilde(&1, home))

    if paths != [], do: "rm -r " <> Enum.join(paths, " ")
  end

  defp tilde(path, home) do
    cond do
      path == home -> "~"
      String.starts_with?(path, home <> "/") -> "~" <> String.replace_prefix(path, home, "")
      true -> path
    end
  end

  @doc false
  def timeout, do: @timeout
end
