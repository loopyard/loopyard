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
  # How long a dev server has to begin its answer before the visitor is
  # told it is not answering, rather than left waiting on a blank page.
  # Marks a page the door wrote itself, so a probe knows it from the dev
  # server's own answer (`Loopyard.Ports.health/2`).
  @said "X-Loopyard-Door"
  def said, do: @said

  defp answer_ms, do: Application.get_env(:loopyard, :port_answer_ms, 15_000)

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
  machine but is not on it: always TLS, shown the certificate Loopyard's
  own pages show there (`Loopyard.Remote.certfile/0`), and only when the
  name asked for is this server's at the relay.
  """
  def run_sealed(client, forward) when is_function(forward, 1) do
    with {:ok, {:ssl, tls} = visitor} <- handshake(client, Loopyard.Remote.certfile()),
         {:ok, [sni_hostname: name]} when is_list(name) <-
           :ssl.connection_information(tls, [:sni_hostname]),
         true <- Loopyard.Remote.relayed?(to_string(name)) do
      through(visitor, forward)
    else
      {:ok, {:ssl, tls}} -> :ssl.close(tls)
      false -> :ok
      _ -> close(client)
    end
  end

  defp through(visitor, forward) do
    with {:ok, head, rest} <- read_head(visitor, ""),
         {:ok, request} <- parse(head) do
      cond do
        not signed_in?(request) ->
          turn_away(visitor, request)

        # An upgrade (a WebSocket) is checked once: what follows on the
        # connection is not requests, and carries no cookies.
        header(request, "upgrade") != nil ->
          {near, far} = pair()
          forward.(far)
          :ok = :gen_tcp.send(near, [rewrite(request), rest])
          # Checked once, so it ends when its device is signed out.
          until_signed_out(device(request))

          # The answer to the upgrade is a head like any other: a cookie
          # of Loopyard's own is taken out of it before the rest is carried.
          once(visitor)
          once({:tcp, near})
          upgraded(visitor, {:tcp, near}, "")

        true ->
          case body_length(request) do
            {:ok, length} ->
              {near, far} = pair()
              forward.(far)
              body = binary_part(rest, 0, min(length, byte_size(rest)))
              :ok = :gen_tcp.send(near, [rewrite(request), body])
              one(visitor, {:tcp, near}, length - byte_size(body))

            # A body whose end the door cannot see without reading all of
            # it: not carried, since what came after it would not be checked.
            :error ->
              refuse(visitor, "411 Length Required")
          end
      end
    else
      _ -> close(visitor)
    end
  end

  defp body_length(request) do
    case {header(request, "transfer-encoding"), header(request, "content-length")} do
      {nil, nil} ->
        {:ok, 0}

      {nil, text} ->
        case Integer.parse(text) do
          {length, ""} when length >= 0 -> {:ok, length}
          _ -> :error
        end

      _ ->
        :error
    end
  end

  # One request and its answer, and nothing more on this connection. The
  # door read and stripped this request only, so it must be the only one:
  # the body is carried to its stated length, anything the visitor sends
  # after it is dropped unsent, and the answer is told to close
  # (`answer_head/1`), whatever the dev server would rather. A dev server
  # that kept the connection open would otherwise be sent the next request
  # as it came, Loopyard's cookies and all.
  defp one(visitor, near, owed) do
    once(visitor)
    once(near)
    one(visitor, near, owed, "")
  end

  defp one({_, v} = visitor, {_, n} = near, owed, head) do
    receive do
      {kind, ^v, data} when kind in [:tcp, :ssl] and byte_size(data) <= owed ->
        with :ok <- Relay.Splice.write(near, data) do
          once(visitor)
          one(visitor, near, owed - byte_size(data), head)
        else
          _ -> Relay.Splice.close(visitor, near)
        end

      # More than the request said it was: the start of another request,
      # which the door has not read. What is owed goes on; the rest is
      # dropped here, and so is anything after it. The answer under way
      # still comes back, and tells the visitor to close.
      {kind, ^v, data} when kind in [:tcp, :ssl] ->
        with :ok <- Relay.Splice.write(near, binary_part(data, 0, owed)) do
          once(visitor)
          one(visitor, near, 0, head)
        else
          _ -> Relay.Splice.close(visitor, near)
        end

      # The answer's head is read and rewritten; the rest goes as it comes.
      {:tcp, ^n, data} when is_binary(head) ->
        case :binary.split(head <> data, "\r\n\r\n") do
          [text, rest] ->
            {out, more?} = answer_head(text)

            with :ok <- Relay.Splice.write(visitor, [out, if(more?, do: "", else: rest)]) do
              once(near)
              # After "100 Continue" and its like comes the answer itself.
              if more?,
                do:
                  (
                    send(self(), {:tcp, n, rest})
                    one(visitor, near, owed, "")
                  ),
                else: one(visitor, near, owed, :sent)
            else
              _ -> Relay.Splice.close(visitor, near)
            end

          [so_far] when byte_size(so_far) <= @head_limit ->
            once(near)
            one(visitor, near, owed, so_far)

          _ ->
            Relay.Splice.close(visitor, near)
        end

      {:tcp, ^n, data} ->
        with :ok <- Relay.Splice.write(visitor, data) do
          once(near)
          one(visitor, near, owed, head)
        else
          _ -> Relay.Splice.close(visitor, near)
        end

      # The dev server's side went before a byte of an answer: nothing is
      # listening there, or it fell over. Said so, not left blank.
      {closed, ^n} when closed in [:tcp_closed, :ssl_closed] and head == "" ->
        say(
          visitor,
          near,
          "502 Bad Gateway",
          "Nothing answered on this port",
          "The dev server that was here isn't running. Ask the agent to start it again."
        )

      {closed, socket} when closed in [:tcp_closed, :ssl_closed] and socket in [v, n] ->
        Relay.Splice.close(visitor, near)

      {error, socket, _reason} when error in [:tcp_error, :ssl_error] and socket in [v, n] ->
        Relay.Splice.close(visitor, near)
    after
      wait(head) ->
        say(
          visitor,
          near,
          "504 Gateway Timeout",
          "This port isn't answering",
          "The dev server here took more than #{div(answer_ms(), 1000)} seconds to answer. " <>
            "It may be stuck, or still starting. Try again in a moment, or ask the agent to check it."
        )
    end
  end

  # Waiting on the answer's first bytes is bounded; once it is coming it
  # takes as long as it takes.
  defp wait(""), do: answer_ms()
  defp wait(_head), do: :infinity

  # A short page of Loopyard's own, in place of an answer that never came.
  defp say(visitor, near, status, title, words) do
    page = """
    <!doctype html><html><head><meta charset="utf-8">\
    <meta name="viewport" content="width=device-width, initial-scale=1">\
    <meta name="color-scheme" content="light dark"><title>#{title}</title>\
    <style>body{font:17px/1.5 -apple-system,system-ui,sans-serif;max-width:32rem;\
    margin:20vh auto 0;padding:0 1.5rem}h1{font-size:1.3rem;margin:0 0 .5rem}\
    p{margin:0;opacity:.7}</style></head><body><h1>#{title}</h1><p>#{words}</p></body></html>
    """

    Relay.Splice.write(visitor, [
      "HTTP/1.1 #{status}\r\nContent-Type: text/html; charset=utf-8\r\n#{@said}: #{status}\r\n",
      "Content-Length: #{byte_size(page)}\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n",
      page
    ])

    Relay.Splice.close(visitor, near)
  end

  defp once({:tcp, socket}), do: :inet.setopts(socket, active: :once)
  defp once({:ssl, socket}), do: :ssl.setopts(socket, active: :once)

  @doc """
  An answer's head as the visitor is to see it, and whether another head
  follows it (an interim answer, such as "100 Continue"). The connection
  is to close after the answer, and the dev server may not set or clear a
  cookie of Loopyard's own: a browser keeps cookies by host, not by port,
  so it could otherwise sign the visitor out of Loopyard, or in as
  someone else.
  """
  def answer_head(text) do
    [line | lines] = String.split(text, "\r\n")

    interim? =
      match?([_, "1" <> _ | _], String.split(line, " ")) and
        not match?([_, "101" | _], String.split(line, " "))

    if interim? do
      {[text, "\r\n\r\n"], true}
    else
      kept =
        Enum.reject(lines, fn text ->
          case String.split(text, ":", parts: 2) do
            [name, value] ->
              name = String.downcase(String.trim(name))

              name in ["connection", "keep-alive"] or
                (name == "set-cookie" and ours?(String.trim_leading(value)))

            _ ->
              false
          end
        end)

      {[Enum.intersperse([line | kept] ++ ["Connection: close"], "\r\n"), "\r\n\r\n"], false}
    end
  end

  # An upgraded connection until the dev server's answer has gone to the
  # visitor: what the visitor says is carried on as it comes, and the
  # answer's head is held until it is whole, then sent with Loopyard's own
  # cookies taken out. After that the two are one pipe. What does not
  # begin as an HTTP answer is carried as it came.
  defp upgraded({_, v} = visitor, {_, n} = near, head) do
    receive do
      {kind, ^v, data} when kind in [:tcp, :ssl] ->
        with :ok <- Relay.Splice.write(near, data) do
          once(visitor)
          upgraded(visitor, near, head)
        else
          _ -> Relay.Splice.close(visitor, near)
        end

      {:tcp, ^n, data} ->
        so_far = head <> data
        http? = String.starts_with?("HTTP/", binary_part(so_far, 0, min(5, byte_size(so_far))))

        case http? && :binary.split(so_far, "\r\n\r\n") do
          [_one] when byte_size(so_far) <= 65_536 ->
            once(near)
            upgraded(visitor, near, so_far)

          [text, rest] ->
            [line | lines] = String.split(text, "\r\n")

            kept =
              Enum.reject(lines, fn text ->
                case String.split(text, ":", parts: 2) do
                  [name, value] ->
                    String.downcase(String.trim(name)) == "set-cookie" and
                      ours?(String.trim_leading(value))

                  _ ->
                    false
                end
              end)

            out = [Enum.intersperse([line | kept], "\r\n"), "\r\n\r\n", rest]
            with :ok <- Relay.Splice.write(visitor, out), do: Relay.Splice.run(visitor, near)

          _ ->
            with :ok <- Relay.Splice.write(visitor, so_far), do: Relay.Splice.run(visitor, near)
        end

      {closed, socket} when closed in [:tcp_closed, :ssl_closed] and socket in [v, n] ->
        Relay.Splice.close(visitor, near)

      {error, socket, _} when error in [:tcp_error, :ssl_error] and socket in [v, n] ->
        Relay.Splice.close(visitor, near)
    end
  end

  defp ours?(cookie),
    do: String.starts_with?(cookie, "_loopyard") or String.starts_with?(cookie, "__Host-loopyard")

  defp refuse(visitor, status) do
    Relay.Splice.write(visitor, [
      "HTTP/1.1 #{status}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    ])

    close(visitor)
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

  defp handshake(client, certfile \\ nil) do
    :ok = ServerKey.ensure!()

    options = [
      certfile: String.to_charlist(certfile || ServerKey.certfile()),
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

  defp session?(request), do: session_device(request) != nil

  defp session_device(request) do
    with cookies when is_binary(cookies) <- header(request, "cookie"),
         %{} = jar <- Plug.Conn.Cookies.decode(cookies),
         {_person, device} <- Enum.find_value(LoopyardWeb.Session.names(), &signed_in(jar[&1])) do
      device
    else
      _ -> nil
    end
  end

  # The device a request is signed in as, by its session or its pass.
  defp device(request) do
    session_device(request) ||
      with cookies when is_binary(cookies) <- header(request, "cookie"),
           %{} = jar <- Plug.Conn.Cookies.decode(cookies) do
        LoopyardWeb.Pass.holder(jar)
      else
        _ -> nil
      end
  end

  # A connection that goes on past its one check (a WebSocket) is closed
  # when its device is signed out, as that device's pages are
  # (`People.remove_device/2` says so on the device's own topic). Watched
  # from beside it: this process is busy carrying, and its sockets close
  # with it.
  defp until_signed_out(%{id: id}) do
    carrying = self()

    spawn(fn ->
      ref = Process.monitor(carrying)
      LoopyardWeb.Endpoint.subscribe(People.socket_id(id))
      # Signed out between the check and here: said to nobody listening.
      if People.device(id) == nil, do: Process.exit(carrying, :kill)

      receive do
        %Phoenix.Socket.Broadcast{event: "disconnect"} -> Process.exit(carrying, :kill)
        {:DOWN, ^ref, :process, _, _} -> :ok
      end
    end)

    :ok
  end

  # The probe, which is no device.
  defp until_signed_out(_), do: :ok

  # The app's pass (`LoopyardWeb.Pass`): what signs it in at an address
  # where it has no session yet.
  defp pass?(request) do
    with cookies when is_binary(cookies) <- header(request, "cookie"),
         %{} = jar <- Plug.Conn.Cookies.decode(cookies) do
      LoopyardWeb.Pass.held?(jar)
    else
      _ -> false
    end
  end

  # Who a session cookie signs in, under either of its names (the door is
  # TLS for everyone but this machine, `LoopyardWeb.Session`).
  defp signed_in(cookie) when is_binary(cookie) do
    with %{"device" => secret} <- session(cookie), do: People.authenticate(secret)
  end

  defp signed_in(_), do: nil

  # The session as Loopyard's own pages read it: the same store, the same
  # secret, so a cookie it would not take is not taken here either.
  defp session(cookie) do
    options = LoopyardWeb.Session.options(:https)
    store = Plug.Session.COOKIE.init(Keyword.drop(options, [:store, :key, :secure]))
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
                &(&1 == "" or String.starts_with?(&1, "_loopyard") or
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

    # At the relay Loopyard is at the server's name, at no port.
    to =
      if Loopyard.Remote.relayed?(host),
        do: "https://#{host}/welcome",
        else: "#{scheme}://#{host}:#{port}/welcome"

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
