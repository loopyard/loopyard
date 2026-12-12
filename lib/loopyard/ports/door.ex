defmodule Loopyard.Ports.Door do
  @moduledoc """
  What stands in front of every forwarded port: encryption, the same
  sign-in as Loopyard's own pages, and a wall between Loopyard's session
  and the dev server behind.

  A forwarded port is a web server some agent started. Left open it would
  be reachable by anyone on the network, in the clear; and because a
  browser sends a site's cookies to every port of that host, the dev server
  (code an agent wrote) would be handed the visitor's Loopyard session. So
  for each connection, before a byte reaches the agent's machine:

  1. **TLS**, with the server's own key (`Loopyard.ServerKey`), for anyone
     not on this machine. From this machine it is plain http, which never
     leaves it.
  2. **Sign-in.** The request must carry the session of a signed-in device
     (`Loopyard.People`). Otherwise it is sent to Loopyard to sign in, and
     nothing is forwarded.
  3. **The session is taken off.** Loopyard's cookie is removed from the
     request before it is passed on, so the dev server never sees it.

  It reads one request's head and then carries bytes, so it asks for the
  connection to close after each answer (`Connection: close`): the next
  request comes on a new connection and is checked and stripped again. An
  upgrade (a WebSocket) is checked once and then carried as it is.
  """

  alias Loopyard.{People, ServerKey}

  @head_limit 64_000
  @timeout 10_000

  @doc """
  Take a visitor's connection through the door. `forward` is given a socket
  to send the request on to (it becomes the tunnel's end); this process
  then carries bytes until either side closes. Runs in, and ends with, the
  calling process, which must own `client`.
  """
  def run(client, forward) when is_function(forward, 1) do
    with {:ok, visitor} <- secure(client) do
      through(visitor, forward)
    else
      _ -> close(client)
    end
  end

  @doc """
  The same door for a visitor the relay carried, who comes from this
  machine but is not on it: always TLS, and `find` is asked for the way
  on by the name the visitor asked for (nil for none).
  """
  def run_sealed(client, find) when is_function(find, 1) do
    with {:ok, {:ssl, tls} = visitor} <- handshake(client),
         {:ok, [sni_hostname: name]} when is_list(name) <-
           :ssl.connection_information(tls, [:sni_hostname]),
         forward when is_function(forward, 1) <- find.(name |> to_string() |> String.downcase()) do
      through(visitor, forward)
    else
      {:ok, {:ssl, tls}} -> :ssl.close(tls)
      nil -> :ok
      _ -> close(client)
    end
  end

  defp through(visitor, forward) do
    with {:ok, head, rest} <- read_head(visitor, ""),
         {:ok, request} <- parse(head) do
      if signed_in?(request) do
        {near, far} = pair()
        forward.(far)
        :ok = :gen_tcp.send(near, [rewrite(request), rest])
        Relay.Splice.run(visitor, {:tcp, near})
      else
        turn_away(visitor, request)
      end
    else
      _ -> close(visitor)
    end
  end

  # TLS for anyone who is not on this machine.
  defp secure(client) do
    case :inet.peername(client) do
      {:ok, {address, _port}} ->
        if loopback?(address) do
          {:ok, {:tcp, client}}
        else
          handshake(client)
        end

      _ ->
        :error
    end
  end

  defp handshake(client) do
    :ok = ServerKey.ensure!()

    options = [
      certfile: String.to_charlist(ServerKey.certfile()),
      keyfile: String.to_charlist(ServerKey.keyfile()),
      versions: [:"tlsv1.3", :"tlsv1.2"],
      alpn_preferred_protocols: ["http/1.1"]
    ]

    with {:ok, tls} <- :ssl.handshake(client, options, @timeout), do: {:ok, {:ssl, tls}}
  end

  defp loopback?({127, _, _, _}), do: true
  defp loopback?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp loopback?({0, 0, 0, 0, 0, 0xFFFF, 0x7F00, _}), do: true
  defp loopback?(_), do: false

  defp read_head(_visitor, so_far) when byte_size(so_far) > @head_limit, do: :error

  defp read_head(visitor, so_far) do
    case :binary.split(so_far, "\r\n\r\n") do
      [head, rest] ->
        {:ok, head, rest}

      [_] ->
        case recv(visitor) do
          {:ok, more} -> read_head(visitor, so_far <> more)
          _ -> :error
        end
    end
  end

  defp recv({:tcp, socket}), do: :gen_tcp.recv(socket, 0, @timeout)
  defp recv({:ssl, socket}), do: :ssl.recv(socket, 0, @timeout)

  @doc "A request's head as its first line and its headers, or `:error` if it is not HTTP/1."
  def parse(head) do
    with [line | lines] <- String.split(head, "\r\n"),
         [_method, _target, "HTTP/1." <> _] <- String.split(line, " ") do
      headers =
        for text <- lines, [name, value] <- [String.split(text, ":", parts: 2)] do
          {name, String.trim(value)}
        end

      {:ok, %{line: line, headers: headers}}
    else
      _ -> :error
    end
  end

  defp header(request, name) do
    Enum.find_value(request.headers, fn {key, value} -> String.downcase(key) == name && value end)
  end

  @probe "x-loopyard-probe"

  @doc """
  What Loopyard's own look at a port carries in place of a session
  (`Loopyard.Ports.health/2`): a secret made when the server starts, kept
  in memory only, and taken off the request like the cookie is.
  """
  def probe do
    case :persistent_term.get(__MODULE__, nil) do
      nil ->
        secret = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
        :persistent_term.put(__MODULE__, secret)
        secret

      secret ->
        secret
    end
  end

  @doc "The head of the request Loopyard's own look at a port sends."
  def probe_request, do: "GET / HTTP/1.1\r\nHost: localhost\r\n#{@probe}: #{probe()}\r\n\r\n"

  @doc "Whether a request carries the session of a device that is signed in."
  def signed_in?(request) do
    case header(request, @probe) do
      nil -> session?(request) or pass?(request)
      given -> Plug.Crypto.secure_compare(given, probe())
    end
  end

  defp session?(request) do
    with cookies when is_binary(cookies) <- header(request, "cookie"),
         %{} = jar <- Plug.Conn.Cookies.decode(cookies),
         cookie when is_binary(cookie) <- jar[session_key()],
         %{"device" => secret} <- session(cookie),
         {_person, _device} <- People.authenticate(secret) do
      true
    else
      _ -> false
    end
  end

  # The app's pass (`LoopyardWeb.Pass`): what signs it in at an address
  # where it has no session yet, as a port's own name at the relay is.
  defp pass?(request) do
    with cookies when is_binary(cookies) <- header(request, "cookie"),
         %{} = jar <- Plug.Conn.Cookies.decode(cookies) do
      LoopyardWeb.Pass.held?(jar)
    else
      _ -> false
    end
  end

  defp session_key, do: Keyword.fetch!(LoopyardWeb.Endpoint.session_options(), :key)

  # The session as Loopyard's own pages read it: the same store, the same
  # secret, so a cookie it would not take is not taken here either.
  defp session(cookie) do
    options = LoopyardWeb.Endpoint.session_options()
    store = Plug.Session.COOKIE.init(Keyword.drop(options, [:store, :key]))
    conn = %Plug.Conn{secret_key_base: LoopyardWeb.Endpoint.config(:secret_key_base)}

    case Plug.Session.COOKIE.get(conn, cookie, store) do
      {_id, %{} = session} -> session
      _ -> nil
    end
  end

  @doc """
  The request as the dev server is to see it: without Loopyard's cookie, and
  asking for the connection to close after this answer unless it is an
  upgrade.
  """
  def rewrite(request) do
    upgrade? = header(request, "upgrade") != nil
    key = session_key()

    headers =
      Enum.flat_map(request.headers, fn {name, value} ->
        case String.downcase(name) do
          "cookie" ->
            kept =
              value
              |> String.split(";")
              |> Enum.map(&String.trim/1)
              # Nor anything else of Loopyard's own (the app's pass).
              |> Enum.reject(
                &(&1 == "" or String.starts_with?(&1, key <> "=") or
                    String.starts_with?(&1, "_loopyard") or
                    String.starts_with?(&1, "__Host-loopyard"))
              )

            if kept == [], do: [], else: [{name, Enum.join(kept, "; ")}]

          "connection" when not upgrade? ->
            []

          @probe ->
            []

          _ ->
            [{name, value}]
        end
      end)

    headers = if upgrade?, do: headers, else: headers ++ [{"Connection", "close"}]

    IO.iodata_to_binary([
      request.line,
      "\r\n",
      Enum.map(headers, fn {name, value} -> [name, ": ", value, "\r\n"] end),
      "\r\n"
    ])
  end

  # Not signed in: sent to Loopyard itself, at the same host.
  defp turn_away(visitor, request) do
    host = (header(request, "host") || "localhost") |> String.split(":") |> hd()
    port = Application.get_env(:loopyard, :port, 4040)
    scheme = if match?({:ssl, _}, visitor), do: "https", else: "http"

    # A port's own name at the relay: Loopyard is at the server's name there.
    to =
      with [label, rest] <- String.split(host, ".", parts: 2),
           {_listen, server} <- Relay.Protocol.port_of(label),
           true <- Loopyard.Remote.relayed?(server <> "." <> rest) do
        "https://#{server}.#{rest}/welcome"
      else
        _ -> "#{scheme}://#{host}:#{port}/welcome"
      end

    body = "Sign in to Loopyard first: #{to}\n"

    Relay.Splice.write(visitor, [
      "HTTP/1.1 302 Found\r\n",
      "Location: #{to}\r\n",
      "Content-Type: text/plain; charset=utf-8\r\n",
      "Content-Length: #{byte_size(body)}\r\n",
      "Cache-Control: no-store\r\n",
      "Connection: close\r\n\r\n",
      body
    ])

    close(visitor)
  end

  # Two ends of one connection on loopback: one for the tunnel, one this
  # process writes the request to. The far end is checked to be the one this
  # process dialled, so nothing else on the machine can slip in between.
  defp pair do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, port} = :inet.port(listener)
    {:ok, near} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false, nodelay: true])
    {:ok, far} = :gen_tcp.accept(listener, 2_000)
    :gen_tcp.close(listener)
    {:ok, {_, mine}} = :inet.sockname(near)
    {:ok, {_, theirs}} = :inet.peername(far)
    true = mine == theirs
    {near, far}
  end

  defp close({:tcp, socket}), do: :gen_tcp.close(socket)
  defp close({:ssl, socket}), do: :ssl.close(socket)
  defp close(socket), do: :gen_tcp.close(socket)
end
