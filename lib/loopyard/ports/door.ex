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
  2. **Something that lets it in.** The session of a signed-in device
     (`Loopyard.People`) or the app's pass; or, for a browser that is not
     signed in to Loopyard, a grant to this one port, given for a ticket
     a signed-in person was handed (`Loopyard.Ports.Grants`, taken at
     `/.loopyard/open` and never forwarded); or the port being open to
     anyone for now. Otherwise the port is dead: a bare 404, nothing
     forwarded, nothing that says Loopyard is here, and the address
     counted towards being shut out for a while.
  3. **Loopyard's cookies are taken off.** The session, the pass and every
     port's grant are removed from the request before it is passed on, so
     the dev server never sees them.

  It reads one request's head and then carries bytes, so it asks for the
  connection to close after each answer (`Connection: close`): the next
  request comes on a new connection and is checked and stripped again. An
  upgrade (a WebSocket) is checked once and then carried as it is.
  """

  alias Loopyard.{People, ServerKey}
  alias Loopyard.Ports.Grants

  @head_limit 64_000
  @beneath {__MODULE__, :beneath}
  @timeout 10_000
  # How long a dev server has to begin its answer before the visitor is
  # told it is not answering, rather than left waiting on a blank page.
  # Marks a page the door wrote itself, so a probe knows it from the dev
  # server's own answer (`Loopyard.Ports.health/2`).
  @said "X-Loopyard-Door"
  def said, do: @said

  defp answer_ms, do: Application.get_env(:loopyard, :port_answer_ms, 15_000)

  @doc """
  Take a visitor's connection through the door to the port at `listen`.
  `forward` is given a socket to send the request on to (it becomes the
  stream's end, `Loopyard.Ports`), and answers `:ok` once it is carried,
  or `{:say, status, title, words}`, a page for the visitor instead; this
  process then carries bytes until either side closes.
  Runs in, and ends with, the calling process, which must own `client`.
  """
  def run(client, forward, listen \\ nil) when is_function(forward, 1) do
    with {:ok, address} <- address(client),
         false <- Grants.blocked?(address),
         {:ok, visitor} <- secure(client, address) do
      through(visitor, forward, %{listen: listen, address: address})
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
  def run_sealed(client, forward, listen \\ nil) when is_function(forward, 1) do
    with {:ok, {:ssl, tls} = visitor} <- handshake(client, Loopyard.Remote.certfile()),
         {:ok, [sni_hostname: name]} when is_list(name) <-
           :ssl.connection_information(tls, [:sni_hostname]),
         true <- Loopyard.Remote.relayed?(to_string(name)) do
      through(visitor, forward, %{listen: listen, address: nil, relayed: true})
    else
      {:ok, {:ssl, tls}} -> :ssl.close(tls)
      false -> :ok
      _ -> close(client)
    end
  end

  defp through(visitor, forward, here) do
    with {:ok, head, rest} <- read_head(visitor, ""),
         {:ok, request} <- parse(head) do
      # A ticket brought to the port is taken here, never forwarded.
      ticket? = target_path(request) == Grants.path()
      who = if not ticket?, do: who(request, here.listen)

      cond do
        ticket? ->
          take_ticket(visitor, request, here)

        who == nil ->
          dead(visitor, here)

        # Through the relay, a person whose remote access is not paid for
        # is let in nowhere (`LoopyardWeb.RemoteGate`).
        not admit?(who, here) ->
          uncovered(visitor)

        # An upgrade (a WebSocket) is checked once: what follows on the
        # connection is not requests, and carries no cookies.
        header(request, "upgrade") != nil ->
          count(who, here)

          carried(visitor, forward, [rewrite(request), rest], fn near ->
            # Checked once, so it ends when what let it in ends.
            until_let_out(who, here.listen)

            # The answer to the upgrade is a head like any other: a cookie
            # of Loopyard's own is taken out of it before the rest is carried.
            once(visitor)
            once({:tcp, near})
            Loopyard.Deploy.Loop.mark()
            upgraded(visitor, {:tcp, near}, "")
          end)

        true ->
          case body_length(request) do
            {:ok, length} ->
              body = binary_part(rest, 0, min(length, byte_size(rest)))
              count(who, here)

              carried(visitor, forward, [rewrite(request), body], fn near ->
                one(visitor, {:tcp, near}, length - byte_size(body))
              end)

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

  # Loopyard asking whether the port answers is nobody using it.
  defp count(:probe, _here), do: :ok
  defp count(_who, here), do: Loopyard.Ports.visited(here.listen)

  # The request goes on once `forward` has carried the far end to the
  # port; when it could not, the visitor is told why instead.
  defp carried(visitor, forward, request, then) do
    {near, far} = pair()

    with :ok <- forward.(far),
         :ok <- :gen_tcp.send(near, request) do
      then.(near)
    else
      {:say, status, title, words} -> say(visitor, {:tcp, near}, status, title, words)
      {:error, _closed} -> say(visitor, {:tcp, near}, nothing_answered())
    end
  end

  @doc "What the door says when nothing answered on the port: `{:say, status, title, words}`."
  def nothing_answered,
    do:
      {:say, "502 Bad Gateway", "Nothing answered on this port",
       "The dev server that was here isn't running. Ask the agent to start it again."}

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
    Loopyard.Deploy.Loop.mark()
    one(visitor, near, owed, "")
  end

  @doc false
  def one({_, v} = visitor, {_, n} = near, owed, head) do
    receive do
      :new_code ->
        __MODULE__.one(visitor, near, owed, head)

      {kind, ^v, data} when kind in [:tcp, :ssl] and byte_size(data) <= owed ->
        given(give(near, data), visitor, visitor, near, owed - byte_size(data), head)

      # More than the request said it was: the start of another request,
      # which the door has not read. What is owed goes on; the rest is
      # dropped here, and so is anything after it. The answer under way
      # still comes back, and tells the visitor to close.
      {kind, ^v, data} when kind in [:tcp, :ssl] ->
        given(give(near, binary_part(data, 0, owed)), visitor, visitor, near, 0, head)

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
        given(give(visitor, data), near, visitor, near, owed, head)

      # The dev server's side went before a byte of an answer: nothing is
      # listening there, or it fell over. Said so, not left blank.
      {closed, ^n} when closed in [:tcp_closed, :ssl_closed] and head == "" ->
        say(visitor, near, nothing_answered())

      {:tcp_error, ^n, _reason} when head == "" ->
        say(visitor, near, nothing_answered())

      {closed, socket} when closed in [:tcp_closed, :ssl_closed] and socket in [v, n] ->
        Relay.Splice.close(visitor, near)

      # A side broke (the machine's link went, the stream was reset): so
      # does the visitor's connection, or a download cut short would pass
      # for a whole one.
      {error, socket, _reason} when error in [:tcp_error, :ssl_error] and socket in [v, n] ->
        cut(visitor, near)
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

  # Written to one side; once it is through, `from` is read again. A side
  # may be as slow as it likes (a paused download).
  @doc false
  def given(request, from, visitor, near, owed, head) do
    case Loopyard.Deploy.Loop.answer(request) do
      :waiting ->
        __MODULE__.given(request, from, visitor, near, owed, head)

      {:ok, :ok} ->
        once(from)
        one(visitor, near, owed, head)

      _ ->
        Relay.Splice.close(visitor, near)
    end
  end

  defp give({:tcp, socket}, data), do: Loopyard.Deploy.Loop.ask(:gen_tcp, :send, [socket, data])
  defp give({:ssl, socket}, data), do: Loopyard.Deploy.Loop.ask(:ssl, :send, [socket, data])

  # Waiting on the answer's first bytes is bounded; once it is coming it
  # takes as long as it takes.
  defp wait(""), do: answer_ms()
  defp wait(_head), do: :infinity

  # A short page of Loopyard's own, in place of an answer that never came.
  defp say(visitor, near, {:say, status, title, words}),
    do: say(visitor, near, status, title, words)

  defp say(visitor, near, status, title, words) do
    page(visitor, status, title, words)
    Relay.Splice.close(visitor, near)
  end

  @doc """
  Whether what let a request in (`who/2`) may go on to the port: through
  the relay (`here.relayed`), a signed-in device needs this Loopyard covered
  (`Loopyard.Remote.Shop.covered?/0`). A grant or the port being open to
  anyone was given by a person who was let in to give it.
  """
  def admit?(who, here), do: here[:relayed] != true or covered?(who)

  defp covered?({:device, _device}), do: Loopyard.Remote.Shop.covered?()

  defp covered?(_grant_or_probe), do: true

  # Said where the port would be, with the way to the page that sells it.
  defp uncovered(visitor) do
    name =
      Phoenix.HTML.html_escape(Loopyard.name()) |> Phoenix.HTML.safe_to_string()

    host = Loopyard.Remote.host()

    to =
      if host,
        do: ~s( <a href="https://#{host}/remote/subscription">See remote access</a>.),
        else: ""

    page(
      visitor,
      "402 Payment Required",
      "You are away from #{name}'s network",
      "Reaching #{name} from anywhere needs Loopyard Pro. One subscription, in the Loopyard app, covers everyone who uses it." <>
        to
    )

    close(visitor)
  end

  defp page(visitor, status, title, words) do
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

              # A dev server that has the browser forget everything for
              # this host would have it forget Loopyard's sign-in too.
              name in ["connection", "keep-alive", "clear-site-data"] or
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
  @doc false
  def upgraded({_, v} = visitor, {_, n} = near, head) do
    receive do
      :new_code ->
        __MODULE__.upgraded(visitor, near, head)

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
                    name = String.downcase(String.trim(name))

                    name == "clear-site-data" or
                      (name == "set-cookie" and ours?(String.trim_leading(value)))

                  _ ->
                    false
                end
              end)

            out = [Enum.intersperse([line | kept], "\r\n"), "\r\n\r\n", rest]
            with :ok <- Relay.Splice.write(visitor, out), do: splice(visitor, near)

          _ ->
            with :ok <- Relay.Splice.write(visitor, so_far), do: splice(visitor, near)
        end

      {closed, socket} when closed in [:tcp_closed, :ssl_closed] and socket in [v, n] ->
        Relay.Splice.close(visitor, near)

      {error, socket, _} when error in [:tcp_error, :ssl_error] and socket in [v, n] ->
        cut(visitor, near)
    end
  end

  defp splice(visitor, near), do: Relay.Splice.run(visitor, near, nil, &__MODULE__.cut_one/1)

  # Both ends cut rather than closed, so the visitor sees a connection that
  # broke (`LoopyardRunner.Forward.cut/1`): a TCP reset, which for a TLS
  # visitor comes from beneath the TLS (the socket `handshake/2` kept), with
  # no close_notify. Only a reset reads as broken to every client: curl over
  # LibreSSL takes a plain end without close_notify for a whole answer when
  # no length says otherwise.
  defp cut(visitor, near) do
    cut(visitor)
    cut(near)
  end

  @doc false
  def cut_one(socket), do: cut(socket)

  defp cut({:tcp, socket}), do: LoopyardRunner.Forward.cut(socket)

  defp cut({:ssl, tls}) do
    case Process.get(@beneath) do
      socket when is_port(socket) -> LoopyardRunner.Forward.cut(socket)
      _ -> :ssl.close(tls)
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

  defp address(client) do
    case :inet.peername(client) do
      {:ok, {address, _port}} -> {:ok, address}
      _ -> :error
    end
  end

  # TLS for anyone who is not on this machine.
  defp secure(client, address) do
    if loopback?(address), do: {:ok, {:tcp, client}}, else: handshake(client)
  end

  defp handshake(client, certfile \\ nil) do
    :ok = ServerKey.ensure!()

    options = [
      certfile: String.to_charlist(certfile || ServerKey.certfile()),
      keyfile: String.to_charlist(ServerKey.keyfile()),
      versions: [:"tlsv1.3"],
      alpn_preferred_protocols: ["http/1.1"]
    ]

    # The TCP socket beneath is kept, to cut it (`cut/1`).
    Process.put(@beneath, client)
    with {:ok, tls} <- :ssl.handshake(client, options, @timeout), do: {:ok, {:ssl, tls}}
  end

  defp loopback?({127, _, _, _}), do: true
  defp loopback?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp loopback?({0, 0, 0, 0, 0, 0xFFFF, 0x7F00, _}), do: true
  defp loopback?(_), do: false

  # All of it within one time: a visitor that sends a byte now and then,
  # before saying who it is, must not hold one of the port's few places.
  defp read_head(visitor, so_far),
    do: read_head(visitor, so_far, System.monotonic_time(:millisecond) + @timeout)

  defp read_head(_visitor, so_far, _until) when byte_size(so_far) > @head_limit, do: :error

  defp read_head(visitor, so_far, until) do
    case :binary.split(so_far, "\r\n\r\n") do
      [head, rest] ->
        {:ok, head, rest}

      [_] ->
        case recv(visitor, max(until - System.monotonic_time(:millisecond), 0)) do
          {:ok, more} -> read_head(visitor, so_far <> more, until)
          _ -> :error
        end
    end
  end

  defp recv({:tcp, socket}, wait), do: :gen_tcp.recv(socket, 0, wait)
  defp recv({:ssl, socket}, wait), do: :ssl.recv(socket, 0, wait)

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

  @doc """
  What lets a request in to the port at `listen`, or nil: Loopyard's own
  look (`:probe`), a grant to this port (`{:grant, expires_at}`), the port
  being open to anyone (`{:anyone, until}`), or a signed-in device
  (`{:device, device}`), by its session or the app's pass. The cheap,
  stateless checks come first, so a request with nothing is turned away
  having cost an HMAC or two.
  """
  def who(request, listen) do
    jar = jar(request)

    case header(request, @probe) do
      nil ->
        with nil <- listen && grant(jar, listen),
             nil <- listen && anyone(listen),
             nil <- session_device(jar),
             nil <- LoopyardWeb.Pass.holder(jar) do
          nil
        else
          %Loopyard.Device{} = device -> {:device, device}
          other -> other
        end

      given ->
        if Plug.Crypto.secure_compare(given, probe()), do: :probe
    end
  end

  defp grant(jar, listen) do
    with exp when is_integer(exp) <- Grants.grant(jar, listen), do: {:grant, exp}
  end

  defp anyone(listen) do
    with until when is_integer(until) <- Grants.public_until(listen), do: {:anyone, until}
  end

  defp jar(request) do
    with cookies when is_binary(cookies) <- header(request, "cookie"),
         %{} = jar <- Plug.Conn.Cookies.decode(cookies) do
      jar
    else
      _ -> %{}
    end
  end

  defp session_device(jar) do
    case Enum.find_value(LoopyardWeb.Session.names(), &signed_in(jar[&1])) do
      {_person, device} -> device
      _ -> nil
    end
  end

  # A connection that goes on past its one check (a WebSocket) is closed
  # when its device is signed out, as that device's pages are
  # (`People.remove_device/2` says so on the device's own topic). Watched
  # from beside it: this process is busy carrying, and its sockets close
  # with it.
  defp until_let_out({:device, device}, _listen), do: until_signed_out(device)

  # Let in by a grant or as anyone: until that ends, the port's sharing is
  # stopped, or the port closes (which ends this process anyway).
  defp until_let_out({kind, until}, listen) when kind in [:grant, :anyone] do
    carrying = self()

    spawn(fn ->
      Loopyard.Deploy.Loop.mark()
      Phoenix.PubSub.subscribe(Loopyard.PubSub, Grants.topic(listen))
      until_revoked(kind, until, carrying, Process.monitor(carrying))
    end)

    :ok
  end

  defp until_let_out(_probe, _listen), do: :ok

  defp until_signed_out(%{id: id}) do
    carrying = self()

    spawn(fn ->
      Loopyard.Deploy.Loop.mark()
      LoopyardWeb.Endpoint.subscribe(People.socket_id(id))
      # Signed out between the check and here: said to nobody listening.
      if People.device(id) == nil, do: Process.exit(carrying, :kill)
      until_disconnect(carrying, Process.monitor(carrying))
    end)

    :ok
  end

  # The probe, which is no device.
  defp until_signed_out(_), do: :ok

  @doc false
  def until_revoked(kind, until, carrying, ref) do
    left = max(until - System.os_time(:second), 0) * 1_000

    receive do
      :new_code ->
        __MODULE__.until_revoked(kind, until, carrying, ref)

      {:revoked, what} ->
        if what == :all or (what == :anyone and kind == :anyone),
          do: Process.exit(carrying, :kill),
          else: until_revoked(kind, until, carrying, ref)

      {:DOWN, ^ref, :process, _, _} ->
        :ok
    after
      left -> Process.exit(carrying, :kill)
    end
  end

  @doc false
  def until_disconnect(carrying, ref) do
    receive do
      :new_code -> __MODULE__.until_disconnect(carrying, ref)
      %Phoenix.Socket.Broadcast{event: "disconnect"} -> Process.exit(carrying, :kill)
      {:DOWN, ^ref, :process, _, _} -> :ok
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

  # Nothing that lets it in: a dead port. Not a word about Loopyard, no
  # way to sign in; the same few bytes whatever was or was not brought.
  defp dead(visitor, here) do
    Grants.failed(here.address)

    Relay.Splice.write(visitor, [
      "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    ])

    close(visitor)
  end

  # `/.loopyard/open?ticket=…`: a ticket from a person signed in to
  # Loopyard, taken once, for a grant to this port in a cookie of its own.
  defp take_ticket(visitor, request, here) do
    ticket = request |> target_query() |> Map.get("ticket")

    case here.listen && is_binary(ticket) && Grants.redeem(ticket, here.listen) do
      {:ok, grant, to, expires_at} ->
        max_age = max(expires_at - System.os_time(:second), 0)
        secure = if match?({:ssl, _}, visitor), do: "; Secure", else: ""

        cookie =
          "#{Grants.cookie_name(here.listen)}=#{grant}; Path=/; Max-Age=#{max_age}; " <>
            "HttpOnly; SameSite=Lax" <> secure

        Relay.Splice.write(visitor, [
          "HTTP/1.1 303 See Other\r\n",
          "Location: #{to}\r\n",
          "Set-Cookie: #{cookie}\r\n",
          "Cache-Control: no-store\r\n",
          "Referrer-Policy: no-referrer\r\n",
          "Content-Length: 0\r\n",
          "Connection: close\r\n\r\n"
        ])

        close(visitor)

      # A ticket this server signed, but spent, too old, or for another
      # port: whoever has it was given it, so they are told what to do.
      # Already let in some other way, they are simply let in.
      {:error, why} when why in [:used, :expired, :elsewhere] ->
        if who(request, here.listen) != nil do
          Relay.Splice.write(visitor, [
            "HTTP/1.1 303 See Other\r\nLocation: /\r\nCache-Control: no-store\r\n",
            "Content-Length: 0\r\nConnection: close\r\n\r\n"
          ])

          close(visitor)
        else
          Grants.failed(here.address)
          spent(visitor)
        end

      _ ->
        dead(visitor, here)
    end
  end

  defp spent(visitor) do
    page = """
    <!doctype html><html><head><meta charset="utf-8">\
    <meta name="viewport" content="width=device-width, initial-scale=1">\
    <meta name="color-scheme" content="light dark"><title>This link has been used</title>\
    <style>body{font:17px/1.5 -apple-system,system-ui,sans-serif;max-width:32rem;\
    margin:20vh auto 0;padding:0 1.5rem}h1{font-size:1.3rem;margin:0 0 .5rem}\
    p{margin:0;opacity:.7}</style></head><body><h1>This link has been used</h1>\
    <p>A link to open this page works once, for a few minutes. Open it again from \
    where you found it.</p></body></html>
    """

    Relay.Splice.write(visitor, [
      "HTTP/1.1 410 Gone\r\nContent-Type: text/html; charset=utf-8\r\n",
      "Content-Length: #{byte_size(page)}\r\nCache-Control: no-store\r\n",
      "Referrer-Policy: no-referrer\r\nConnection: close\r\n\r\n",
      page
    ])

    close(visitor)
  end

  defp target(%{line: line}), do: line |> String.split(" ") |> Enum.at(1, "")

  defp target_path(request), do: request |> target() |> String.split("?", parts: 2) |> hd()

  defp target_query(request) do
    case request |> target() |> String.split("?", parts: 2) do
      [_, query] when byte_size(query) <= 2_048 -> URI.decode_query(query)
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  # Two ends of one connection on loopback: one for the stream, one this
  # process writes the request to. The far end is checked to be the one this
  # process dialled, so nothing else on the machine can slip in between.
  defp pair do
    # The far end, the stream's, is half closed when the dev server is done
    # sending, so it is still written to after its own end is shut.
    {:ok, listener} =
      :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, exit_on_close: false])

    {:ok, port} = :inet.port(listener)
    # A reset of the far end (a stream that broke) is told apart from a close.
    {:ok, near} =
      :gen_tcp.connect({127, 0, 0, 1}, port, [
        :binary,
        active: false,
        nodelay: true,
        show_econnreset: true
      ])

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
