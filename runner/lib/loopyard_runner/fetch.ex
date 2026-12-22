defmodule LoopyardRunner.Fetch do
  @moduledoc """
  One HTTP request to the server, held to its key.

  The server's certificate is its own, signed by nobody, so the ordinary
  check is off and the key it proved it holds is checked against the pin
  (`Loopyard.Pin`) before anything is sent. This side shows no certificate,
  so nothing is learnt of it before that check. A pin is only ever
  checked over https: given one, plain http is refused, since nothing
  there could prove a key. Without a pin, https is checked the ordinary
  way (a proxy in front with a certificate from a public authority), and
  plain http is for this machine's own loopback.
  """

  @timeout 15_000

  @doc "`{:ok, status, body}` or `{:error, text}`."
  def request(url, pin, method, path, body \\ nil) do
    with {:ok, conn, ref} <- open(url, pin, method, path, body) do
      read(conn, ref, nil, "", fn data, acc -> acc <> data end)
    end
  end

  @doc """
  Fetch `path` into `file`, a piece at a time: `:ok`, or `{:error, text}`
  with nothing left at `file`. Only a 200 is written.
  """
  def download(url, pin, path, file) do
    File.rm(file)

    result =
      with {:ok, conn, ref} <- open(url, pin, "GET", path, nil),
           {:ok, device} <- File.open(file, [:write, :binary]) do
        try do
          read(conn, ref, nil, :ok, fn data, :ok -> IO.binwrite(device, data) end)
        after
          File.close(device)
        end
      end

    case result do
      {:ok, 200, :ok} ->
        :ok

      {:ok, status, _} ->
        File.rm(file)
        {:error, "The server answered #{status} for #{path}."}

      {:error, text} ->
        File.rm(file)
        {:error, text}
    end
  end

  defp open(url, pin, method, path, body) do
    case URI.parse(url) do
      %URI{scheme: "https"} = uri ->
        open(:https, uri, pin, method, path, body)

      %URI{} when is_binary(pin) ->
        {:error,
         "The server is held to its key, which only https can prove; #{url} is not https, " <>
           "so nothing was sent."}

      uri ->
        open(:http, uri, nil, method, path, body)
    end
  end

  # TLS 1.3 and nothing older, as every Loopyard listener offers.
  defp tls(:https), do: [versions: [:"tlsv1.3"]]
  defp tls(_http), do: []

  defp open(http, %URI{host: host, port: port, path: base}, pin, method, path, body) do
    trust = if http == :https and is_binary(pin), do: [verify: :verify_none, log_level: :error]

    headers =
      if body, do: [{"content-type", "application/x-www-form-urlencoded"}], else: []

    with {:ok, conn} <-
           Mint.HTTP.connect(http, host, port,
             protocols: [:http1],
             mode: :passive,
             transport_opts: [timeout: @timeout] ++ tls(http) ++ (trust || [])
           ),
         :ok <- proven(conn, http, pin),
         {:ok, conn, ref} <-
           Mint.HTTP.request(
             conn,
             method,
             String.trim_trailing(base || "", "/") <> path,
             headers,
             body
           ) do
      {:ok, conn, ref}
    else
      {:error, text} when is_binary(text) -> {:error, text}
      {:error, _conn, reason} -> {:error, "Cannot reach the server: #{describe(reason)}"}
      {:error, reason} -> {:error, unreached(host, port, reason)}
    end
  end

  @doc false
  # Nothing was connected, so the address is the useful part. macOS gives
  # "host is unreachable" to a program it does not let onto the local
  # network, even while other programs there reach the same address.
  def unreached(host, port, reason) do
    "Cannot reach the server: #{describe(reason)} (#{host}:#{port})" <> hint(reason)
  end

  defp hint(%{reason: :ehostunreach}) do
    if match?({:unix, :darwin}, :os.type()) do
      "\nIf other programs on this Mac reach that address, this one is not allowed onto " <>
        "the local network: turn on your terminal app under System Settings, " <>
        "Privacy & Security, Local Network, reopen it and run this again."
    else
      ""
    end
  end

  defp hint(_reason), do: ""

  # The handshake proved the server holds the key of the certificate it
  # showed; this checks that key is the one this runner was given. Before
  # any request, so nothing is sent to anything else.
  defp proven(conn, :https, pin) when is_binary(pin) do
    with {:ok, der} <- conn |> Mint.HTTP.get_socket() |> :ssl.peercert(),
         true <- Loopyard.Pin.matches?(der, pin) do
      :ok
    else
      _ ->
        Mint.HTTP.close(conn)

        {:error,
         "What answered there did not prove it holds the server's key (#{pin}); nothing was sent to it."}
    end
  end

  defp proven(_conn, _http, _pin), do: :ok

  defp read(conn, ref, status, acc, put) do
    case Mint.HTTP.recv(conn, 0, @timeout) do
      {:ok, conn, responses} ->
        {status, acc, done?} =
          Enum.reduce(responses, {status, acc, false}, fn
            {:status, ^ref, code}, {_, acc, done?} ->
              {code, acc, done?}

            {:data, ^ref, data}, {200 = status, acc, done?} ->
              {status, put.(data, acc), done?}

            {:data, ^ref, data}, {status, acc, done?} when is_binary(acc) ->
              {status, acc <> data, done?}

            {:done, ^ref}, {status, acc, _} ->
              {status, acc, true}

            _, acc ->
              acc
          end)

        if done? do
          Mint.HTTP.close(conn)
          {:ok, status, acc}
        else
          read(conn, ref, status, acc, put)
        end

      {:error, conn, reason, _responses} ->
        Mint.HTTP.close(conn)
        {:error, "Cannot reach the server: #{describe(reason)}"}
    end
  end

  defp describe(reason) when is_exception(reason), do: Exception.message(reason)
  defp describe(reason), do: inspect(reason)
end
