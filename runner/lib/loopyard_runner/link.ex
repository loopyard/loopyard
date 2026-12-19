defmodule LoopyardRunner.Link do
  @moduledoc """
  The runner's one connection to its mothership.

  The runner dials out (so it works from behind NAT, and the mothership never
  needs a way in), and then both sides exchange `Loopyard.Wire` terms. It
  dials one of three ways, and everything after the dial is the same:

    * `link:` `{host, port}`, the server's machine link: Tether over TLS 1.3
      (`Loopyard.Wire.Shapes`). Each end is known by its key. The server
      shows its own certificate, and the runner checks the key in it
      against the pin it joined with (`Loopyard.Pin`) before it says
      anything (`pinned/2`). The runner shows the certificate of this
      machine's key (`key:`, `LoopyardRunner.MachineKey`), and the server
      looks that key up among its machines. Nothing secret crosses.
    * `socket:`, a mothership on the same machine: Tether through a Unix
      socket in a folder only this user can open, the join token proven as
      the shared secret without being sent.
    * neither: a WebSocket at `url:` with the join token in a header, inside
      TLS held to the server's key. This is how a runner reaches a server
      through the relay, until relayed machine links are built (phase 2);
      then it goes.

  Over Tether, what arrives is checked by `LoopyardRunner.Link.Handler`
  against `Loopyard.Wire.Shapes`, and Tether keeps the link up (heartbeats,
  reconnects); this module only acts on what arrives.

  While the link is down nothing is queued here: every process keeps its own
  unacknowledged output, and the mothership asks each one to resume once the
  link is back. The mothership does the same for input, which it numbers and
  sends again until told it was written. So this module holds no state worth
  saving, and losing it loses nothing.
  """
  use GenServer
  require Logger

  alias Loopyard.Wire
  alias Loopyard.Wire.Shapes
  alias LoopyardRunner.Link.Handler
  alias LoopyardRunner.{Files, OS, Peek, Ports, Proc, Procs}

  @ping_ms 15_000
  # Nothing heard for this long (pongs included) means the link is dead even
  # if the socket has not noticed, as after a laptop sleeps.
  @silence_ms 50_000
  @backoff_min 500
  @backoff_max 10_000
  # A link that has held this long is taken to be a good one.
  @steady_ms 10_000

  def start_link(opts) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc "Send a term to the mothership if the link is up; otherwise drop it."
  def push(term), do: GenServer.cast(__MODULE__, {:push, term})

  @doc "Whether the link is up."
  def up?(server \\ __MODULE__), do: GenServer.call(server, :up?)

  # --- server ---

  @impl true
  def init(opts) do
    state = %{
      uri: URI.parse(Keyword.fetch!(opts, :url)),
      token: Keyword.get(opts, :token),
      key: Keyword.get(opts, :key),
      pin: Keyword.get(opts, :pin),
      machine: Keyword.fetch!(opts, :machine),
      socket: Keyword.get(opts, :socket),
      link: Keyword.get(opts, :link),
      # Which of the three ways it dials (see the moduledoc).
      over:
        cond do
          Keyword.get(opts, :link) -> :tls
          Keyword.get(opts, :socket) -> :local
          true -> :websocket
        end,
      # Whether it has started bringing itself up to the server's version.
      updating: false,
      # This start of the runner, as the server tells runs apart.
      run: 12 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false),
      peer: nil,
      # The `Tether.watch/1` of `peer`: its messages carry this.
      watch: nil,
      up: false,
      facts: facts(Keyword.get(opts, :link)),
      conn: nil,
      ref: nil,
      ws: nil,
      status: nil,
      headers: [],
      heard_at: now(),
      up_at: nil,
      # The last reason given for not reaching the mothership, so that an
      # outage is one line in the log, not one every few seconds.
      said: nil,
      backoff: @backoff_min
    }

    send(self(), :connect)
    Process.send_after(self(), :ping, @ping_ms)
    {:ok, state}
  end

  @impl true
  def handle_call(:up?, _from, state), do: {:reply, state.ws != nil or state.up, state}

  @doc false
  # What arrived over Tether, from `LoopyardRunner.Link.Handler`.
  def arrived(term, _peer), do: GenServer.cast(__MODULE__, {:arrived, term})

  @impl true
  def handle_cast({:push, term}, state), do: {:noreply, send_term(state, term)}
  def handle_cast({:arrived, term}, state), do: {:noreply, act(term, state)}

  @impl true
  def handle_info(:connect, %{over: over, peer: nil} = state) when over in [:tls, :local],
    do: {:noreply, dial(state)}

  def handle_info(:connect, %{over: over} = state) when over in [:tls, :local],
    do: {:noreply, state}

  def handle_info({:tether, ref, :up}, %{watch: ref} = state),
    do: {:noreply, attached(%{state | up: true}, where(state))}

  def handle_info({:tether, ref, :down}, %{watch: ref, up: true} = state) do
    Logger.warning("runner: link down (the connection closed); processes keep running")
    Ports.link_down()
    {:noreply, %{state | up: false}}
  end

  # Another client came in as this machine, and Tether gave it this
  # runner's place; that connection is over and is not made again. This one
  # stays away for a while, then dials afresh: when the other has gone, it
  # is back.
  def handle_info({:tether, ref, :replaced}, %{watch: ref, peer: peer} = state) do
    Logger.warning(
      "runner: another runner attached as #{state.machine}; trying again in #{div(@backoff_max, 1000)} s"
    )

    if state.up, do: Ports.link_down()
    Process.send_after(self(), {:redial, peer}, @backoff_max)
    {:noreply, %{state | up: false}}
  end

  def handle_info({:tether, _ref, _status}, state), do: {:noreply, state}

  # The replaced connection is kept until now, so what it says of itself
  # (`Tether.info/1`) is true while this waits.
  def handle_info({:redial, peer}, %{peer: peer} = state) do
    Tether.unwatch(state.watch)
    Process.unlink(peer)
    Process.exit(peer, :shutdown)
    {:noreply, dial(%{state | peer: nil, watch: nil}, rejoin: true)}
  end

  def handle_info({:redial, _peer}, state), do: {:noreply, state}

  # What answered at the machine link did not show the server's key
  # (`pinned/2`); said once, not at every dial.
  def handle_info({:not_the_server, where}, state) do
    why =
      "what answered at #{where} did not prove it holds the key this runner joined " <>
        "(#{state.pin}); nothing was sent to it"

    if why != state.said, do: Logger.warning("runner: cannot reach the mothership: #{why}")
    {:noreply, %{state | said: why}}
  end

  # The server's build is in place of this one's: stop, for it to start.
  def handle_info({:updated, :ok}, state) do
    Logger.warning(
      "runner: this machine now has the server's build of Loopyard; stopping so it starts " <>
        "(launchd starts it again where `runner install` keeps it going; otherwise run the " <>
        "same command again)"
    )

    System.stop(0)
    {:noreply, state}
  end

  def handle_info({:updated, {:error, text}}, state) do
    Logger.warning(
      "runner: could not bring this machine up to the server's version: #{text}. " <>
        "Put the server's loopyard file on this machine and start the runner again"
    )

    {:noreply, %{state | updating: :failed}}
  end

  def handle_info(:connect, %{conn: nil} = state), do: {:noreply, connect(state)}
  def handle_info(:connect, state), do: {:noreply, state}

  def handle_info(:ping, state) do
    Process.send_after(self(), :ping, @ping_ms)

    cond do
      state.ws == nil -> {:noreply, state}
      now() - state.heard_at > @silence_ms -> {:noreply, drop(state, "the mothership went quiet")}
      true -> {:noreply, send_frame(state, :ping)}
    end
  end

  def handle_info(_message, %{conn: nil} = state), do: {:noreply, state}

  def handle_info(message, state) do
    case Mint.WebSocket.stream(state.conn, message) do
      {:ok, conn, responses} ->
        {:noreply, Enum.reduce(responses, %{state | conn: conn}, &response/2)}

      {:error, conn, reason, _responses} ->
        {:noreply, drop(%{state | conn: conn}, Exception.message(reason))}

      :unknown ->
        {:noreply, state}
    end
  end

  # --- connecting ---

  # Tether dials, and dials again whenever the link drops; this hears
  # about it through `watch`.
  # `rejoin:` after this runner was replaced: the server lets it in only
  # once the other has gone, and Tether keeps asking until then.
  defp dial(state, opts \\ []) do
    hello = %{machine: state.machine, run: state.run}
    hello = if opts[:rejoin], do: Map.put(hello, :rejoin, true), else: hello

    {:ok, peer} =
      Tether.connect(
        transport(state) ++
          [
            protocol: Shapes.protocol(),
            versions: Shapes.versions(),
            handler: Handler,
            hello: hello,
            max_frame_bytes: Shapes.max_frame_bytes(),
            max_casts: 50_000,
            backoff_ms: {@backoff_min, @backoff_max}
          ]
      )

    %{state | peer: peer, watch: Tether.watch(peer)}
  end

  defp transport(%{over: :local} = state),
    do: [transport: :local, path: state.socket, secret: state.token]

  # TLS 1.3, Tether's default link. Neither end is known by who signed its
  # certificate, so Tether is told `anyone: true`: the checks it cannot see
  # are this runner's of the server's key (`pinned/2`, before its hello
  # goes) and the server's of this machine's (`Loopyard.RunnerLink`).
  defp transport(%{over: :tls, link: {host, port}} = state) do
    [
      transport: :tls,
      host: host,
      port: port,
      anyone: true,
      socket: [certs_keys: LoopyardRunner.MachineKey.certs_keys(state.key)],
      authenticate: pinned(state.pin, {self(), "#{host}:#{port}"})
    ]
  end

  @doc false
  # The server proved in the TLS handshake that it holds the key of the
  # certificate it showed; this checks that key is the one this runner
  # joined. Tether runs it before this side's hello goes, so a server that
  # fails it is told nothing.
  def pinned(pin, {link, where}) do
    fn _server_hello, identity ->
      if is_binary(identity[:certificate]) and Loopyard.Pin.matches?(identity.certificate, pin) do
        :ok
      else
        send(link, {:not_the_server, where})
        {:error, :not_the_server}
      end
    end
  end

  defp where(%{over: :tls, link: {host, port}}), do: "#{host}:#{port}"
  defp where(%{socket: socket}), do: socket

  defp connect(state) do
    %URI{host: host, port: port, scheme: scheme, path: path} = state.uri
    {http, ws} = if scheme in ["https", "wss"], do: {:https, :wss}, else: {:http, :ws}
    path = String.trim_trailing(path || "", "/") <> "/runner/websocket"
    headers = [{"x-loopyard-token", state.token}, {"x-loopyard-machine", state.machine}]

    with {:ok, conn} <-
           Mint.HTTP.connect(http, host, port,
             protocols: [:http1],
             transport_opts: transport(http, state.pin)
           ),
         :ok <- proven(conn, http, state.pin),
         {:ok, conn, ref} <- Mint.WebSocket.upgrade(ws, conn, path, headers) do
      %{state | conn: conn, ref: ref, ws: nil, status: nil, headers: [], heard_at: now()}
    else
      {:error, reason} -> retry(state, reason)
      {:error, conn, reason} -> retry(%{state | conn: conn}, reason)
    end
  end

  # A server held to a pin has a certificate nobody signed, so the ordinary
  # check (who signed it, for which name) is off and the key is checked
  # instead, in `proven/3`. Without a pin, https is checked the ordinary way:
  # a proxy in front with a certificate from a public authority.
  defp transport(:https, pin) when is_binary(pin),
    do: [timeout: 10_000, verify: :verify_none, log_level: :error]

  defp transport(_scheme, _pin), do: [timeout: 10_000]

  # The handshake proved the server holds the key of the certificate it
  # showed; this checks that key is the one this runner joined. Before any
  # request, so the token is not sent to anything else.
  defp proven(conn, :https, pin) when is_binary(pin) do
    with {:ok, der} <- conn |> Mint.HTTP.get_socket() |> :ssl.peercert(),
         true <- Loopyard.Pin.matches?(der, pin) do
      :ok
    else
      _ ->
        {:error, conn,
         "the server there did not prove it holds the key this runner joined (#{pin}); " <>
           "nothing was sent to it"}
    end
  end

  defp proven(_conn, _scheme, _pin), do: :ok

  defp response(_response, %{conn: nil} = state), do: state
  defp response({:status, ref, status}, %{ref: ref} = state), do: %{state | status: status}
  defp response({:headers, ref, headers}, %{ref: ref} = state), do: %{state | headers: headers}

  defp response({:done, ref}, %{ref: ref, ws: nil} = state) do
    case Mint.WebSocket.new(state.conn, ref, state.status, state.headers) do
      {:ok, conn, ws} ->
        attached(%{state | conn: conn, ws: ws}, "#{state.uri.host}:#{state.uri.port}")

      {:error, conn, _reason} ->
        retry(%{state | conn: conn}, refused(state.status))
    end
  end

  defp response({:data, ref, data}, %{ref: ref, ws: ws} = state) when ws != nil do
    case Mint.WebSocket.decode(ws, data) do
      {:ok, ws, frames} -> Enum.reduce(frames, %{state | ws: ws, heard_at: now()}, &frame/2)
      {:error, ws, reason} -> drop(%{state | ws: ws}, inspect(reason))
    end
  end

  defp response(_other, state), do: state

  defp attached(state, where) do
    Logger.info(
      "runner: attached to #{where} as #{state.machine}" <>
        if(roots = LoopyardRunner.roots(),
          do: "; agents may be started in #{Enum.join(roots, ", ")}",
          else: ""
        )
    )

    %{state | heard_at: now(), up_at: now(), said: nil}
    |> send_term({:hello, state.machine, Wire.version(), Procs.rows(), state.facts})
    # The ports open now, for a mothership that has just started or that
    # missed what was said while the link was down.
    |> send_term({:ports, Ports.rows()})
    # Proposals still waiting for the person, for a mothership that has
    # just started (it keeps none) or missed one while the link was down.
    |> then(&Enum.reduce(Ports.proposals(), &1, fn p, st -> send_term(st, p) end))
  end

  defp refused(401), do: "the mothership refused this runner's join token"
  defp refused(403), do: "the mothership refused this runner's join token"
  defp refused(status), do: "the mothership answered #{inspect(status)} instead of a WebSocket"

  # --- frames in ---

  defp frame(_frame, %{ws: nil} = state), do: state

  defp frame({:binary, bin}, state) do
    case Wire.decode_from_mothership(bin) do
      {:ok, term} -> act(term, state)
      :error -> state
    end
  end

  defp frame({:ping, data}, state), do: send_frame(state, {:pong, data})
  defp frame({:close, _code, _reason}, state), do: drop(state, "the mothership closed the link")
  defp frame(_other, state), do: state

  defp act({:start, id, spec}, state), do: send_term(state, Procs.start(id, spec))
  defp act({:input, id, n, data}, state), do: gone(Proc.input(id, n, data), id, state)
  defp act({:stop, id}, state), do: gone(Proc.stop(id), id, state)
  defp act({:resume, id, seq}, state), do: gone(Proc.resume(id, seq), id, state)

  defp act({:ack, id, seq}, state) do
    Proc.ack(id, seq)
    state
  end

  # Only for a process this runner is running: a file is never read for a
  # name it does not know.
  defp act({:peek, id, ref, path}, state) do
    if Proc.here?(id),
      do: send_term(state, {:peeked, id, ref, Peek.tail(path)}),
      else: send_term(state, {:gone, id})
  end

  # Files a person attached, kept for what runs here to open. Nothing is
  # said back: the mothership sends a file again with any message that
  # speaks of it, until that message is taken.
  defp act({:files, owner}, state), do: filed(Files.home(owner), "make a folder", state)

  defp act({:file, owner, name, bytes}, state),
    do: filed(Files.put(owner, name, bytes), "keep an attached file", state)

  defp act({:unfile, owner, name}, state),
    do: filed(Files.drop(owner, name), "remove an attached file", state)

  # This runner and the mothership are from different versions of Loopyard.
  # One on another machine takes the server's build and starts again
  # (`LoopyardRunner.Update`), once; the server replaces the one on its own
  # machine itself.
  defp act({:unwelcome, wire}, %{over: over, updating: false} = state) when over != :local do
    Logger.warning(
      "runner: turned away: this runner speaks version #{Wire.version()} and the mothership " <>
        "speaks #{wire}; fetching the server's build"
    )

    link = self()
    url = URI.to_string(state.uri)
    exe = System.get_env("LOOPYARD_EXE")

    Task.start(fn ->
      send(link, {:updated, LoopyardRunner.Update.replace(exe, url, state.pin)})
    end)

    %{state | updating: true, said: nil, backoff: @backoff_max, up_at: nil}
  end

  # Otherwise it keeps asking, slowly: the mothership may be the one that
  # changes.
  defp act({:unwelcome, wire}, state) do
    why =
      "this runner speaks version #{Wire.version()} and the mothership speaks #{wire}. " <>
        "Put the mothership's loopyard file on this machine and start the runner again"

    if why != state.said, do: Logger.warning("runner: turned away: #{why}")
    %{state | said: why, backoff: @backoff_max, up_at: nil}
  end

  defp act({:port_ready, id, port, urls}, state) do
    Ports.ready(id, port, urls)
    state
  end

  defp act({:proposed, id, ref, reply}, state) do
    Ports.proposed(id, ref, reply)
    state
  end

  defp act({:port_refused, id, port, why}, state) do
    Ports.refused(id, port, why)
    state
  end

  defp act({:tcp_open, conn, id, port}, state) do
    case Ports.tcp_open(conn, id, port) do
      :absent -> send_term(state, {:tcp_close, conn})
      _answered -> state
    end
  end

  defp act(tunnel, state) when elem(tunnel, 0) in [:tcp_data, :tcp_ack, :tcp_close] do
    case Ports.tunnel(tunnel) do
      :ok -> state
      :closed -> send_term(state, {:tcp_close, elem(tunnel, 1)})
    end
  end

  defp filed(:ok, _what, state), do: state

  defp filed(other, what, state) do
    Logger.warning("runner: could not #{what}: #{inspect(other)}")
    state
  end

  defp gone(:gone, id, state), do: send_term(state, {:gone, id})
  defp gone(_ok, _id, state), do: state

  # --- frames out ---

  # Over Tether while it is up; dropped while it is down, as below.
  defp send_term(%{peer: peer, up: up} = state, term) when peer != nil do
    with true <- up, {:error, reason} <- Tether.cast(peer, term) do
      Logger.warning("runner: could not send #{elem(term, 0)}: #{inspect(reason)}")
      instead(state, term)
    end

    state
  end

  defp send_term(state, term), do: send_frame(state, {:binary, Wire.encode(term)})

  # A line the link would not take is replaced by the marker a process uses
  # for one too long to keep, so the gap is said, not silent.
  defp instead(state, {:output, id, seq, _line}) do
    with {:error, reason} <- Tether.cast(state.peer, {:output, id, seq, Proc.too_long()}),
         do: Logger.warning("runner: could not send output: #{inspect(reason)}")
  end

  defp instead(_state, _term), do: :ok

  defp send_frame(%{ws: nil} = state, _frame), do: state

  defp send_frame(state, frame) do
    with {:ok, ws, data} <- Mint.WebSocket.encode(state.ws, frame),
         {:ok, conn} <- Mint.WebSocket.stream_request_body(state.conn, state.ref, data) do
      %{state | ws: ws, conn: conn}
    else
      {:error, %Mint.WebSocket{} = ws, reason} -> drop(%{state | ws: ws}, inspect(reason))
      {:error, conn, reason} -> drop(%{state | conn: conn}, inspect(reason))
    end
  end

  # --- going down ---

  # A link that held for a while is made again at once. One that keeps being
  # closed as soon as it is made (something else is attached as this machine)
  # is tried less and less often.
  defp drop(state, why) do
    Logger.warning("runner: link down (#{why}); processes keep running")
    Ports.link_down()
    steady? = state.up_at != nil and now() - state.up_at > @steady_ms
    retry(%{state | up_at: nil, backoff: if(steady?, do: @backoff_min, else: state.backoff)}, nil)
  end

  defp retry(state, reason) do
    why = reason && describe(reason)

    if why && why != state.said,
      do: Logger.warning("runner: cannot reach the mothership: #{why}; trying until it answers")

    if state.conn, do: Mint.HTTP.close(state.conn)
    Process.send_after(self(), :connect, state.backoff)

    %{
      state
      | conn: nil,
        ref: nil,
        ws: nil,
        said: why || state.said,
        backoff: min(state.backoff * 2, @backoff_max)
    }
  end

  defp describe(reason) when is_binary(reason), do: reason
  defp describe(reason) when is_exception(reason), do: Exception.message(reason)
  defp describe(reason), do: inspect(reason)

  # What the runner says about itself in `hello`. The folders it may start
  # processes in ride along as "roots", so the vocabulary is unchanged and an
  # older mothership simply does not read them.
  #
  # How to start this runner's Loopyard tools for a process rides along the
  # same way, as "mcp": the program and its arguments, to which the
  # mothership adds `--agent <proc>`. A runner that cannot offer them
  # (one used as a library) leaves it out, and its processes get none.
  #
  # "files" is the folder it keeps attached files in (`LoopyardRunner.Files`).
  #
  # "link" is the address of the server's machine link it dials, and
  # "address" this machine's own on the network it dials over, for the
  # server's page to say how the machine is linked.
  defp facts(link) do
    OS.facts()
    |> put_fact("link", with({host, port} <- link, do: "#{host}:#{port}"))
    |> put_fact("address", with({host, _port} <- link, do: OS.address_towards(host)))
    |> put_fact("roots", LoopyardRunner.roots())
    |> put_fact("mcp", LoopyardRunner.mcp())
    |> put_fact("acp", LoopyardRunner.acp())
    |> put_fact("files", Files.dir())
  end

  defp put_fact(facts, _key, nil), do: facts
  defp put_fact(facts, key, value), do: Map.put(facts, key, value)

  defp now, do: System.monotonic_time(:millisecond)
end
