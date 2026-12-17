defmodule LoopyardRunner.Join do
  @moduledoc """
  Trading the one-time code in a join line for this machine's token.

  The line a person copies from the Machines page carries a code that works
  once, for ten minutes. The runner sends it to the server, over TLS held to
  the server's key (`Loopyard.Pin`) exactly as its link will be, and is
  given the token it keeps from then on. So nothing secret is typed or
  pasted, and a line seen later by someone else is worth nothing.
  """

  @timeout 15_000

  @doc "`{:ok, token}` or `{:error, text}`."
  def token(url, pin, code) do
    %URI{scheme: scheme, host: host, port: port, path: path} = URI.parse(url)
    http = if scheme == "https", do: :https, else: :http
    base = String.trim_trailing(path || "", "/")

    trust =
      if http == :https and is_binary(pin),
        do: [verify: :verify_none, log_level: :error],
        else: []

    with {:ok, conn} <-
           Mint.HTTP.connect(http, host, port,
             protocols: [:http1],
             mode: :passive,
             transport_opts: [timeout: @timeout] ++ trust
           ),
         :ok <- proven(conn, http, pin),
         {:ok, conn, ref} <-
           Mint.HTTP.request(
             conn,
             "POST",
             base <> "/runner/join",
             [{"content-type", "application/x-www-form-urlencoded"}],
             "code=" <> URI.encode_www_form(code)
           ),
         {:ok, status, body} <- read(conn, ref, nil, "") do
      Mint.HTTP.close(conn)

      case {status, String.trim(body)} do
        {200, token} when token != "" ->
          {:ok, token}

        _ ->
          {:error,
           "The server did not take that join code: it works once, for ten minutes. " <>
             "Get a new line from the server's Machines page."}
      end
    else
      {:error, text} when is_binary(text) -> {:error, text}
      {:error, _conn, reason} -> {:error, "Cannot reach the server: #{describe(reason)}"}
      {:error, reason} -> {:error, "Cannot reach the server: #{describe(reason)}"}
    end
  end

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

  defp read(conn, ref, status, body) do
    case Mint.HTTP.recv(conn, 0, @timeout) do
      {:ok, conn, responses} ->
        {status, body, done?} =
          Enum.reduce(responses, {status, body, false}, fn
            {:status, ^ref, code}, {_, body, done?} -> {code, body, done?}
            {:data, ^ref, data}, {status, body, done?} -> {status, body <> data, done?}
            {:done, ^ref}, {status, body, _} -> {status, body, true}
            _, acc -> acc
          end)

        if done?, do: {:ok, status, body}, else: read(conn, ref, status, body)

      {:error, _conn, reason, _responses} ->
        {:error, reason}
    end
  end

  defp describe(reason) when is_exception(reason), do: Exception.message(reason)
  defp describe(reason), do: inspect(reason)
end
