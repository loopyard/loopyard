defmodule Relay.Client do
  @moduledoc """
  A server's end of the relay: it dials out, proves its key, holds the
  connection, and for each visitor the relay announces dials another and
  joins it to its own TLS listener.

  Dialling out is what makes it work from behind a home router: nothing has
  to reach in. What comes down each visitor's connection is the visitor's
  own TLS, still sealed, and it is handed to `target` (this server's TLS
  listener, on loopback) exactly as if the visitor had connected there. The
  server answers with its own certificate and key, so whoever is at the
  other end is talking to this server and to nothing in between.

  Options:

  - `:relay` — `{host, port}` of the relay's tunnel port
  - `:relay_pin` — the relay's key, when it has a certificate nobody signed
    (your own relay); without it the certificate is checked the ordinary way
  - `:name` — the name to be reached as
  - `:key`, `:cert` — this server's private key and DER certificate
  - `:target` — `{ip, port}` of this server's TLS listener
  - `:web_target` — `{ip, port}` of a listener for browsers whose TLS was
    ended in front of the relay, which the relay can therefore read; giving
    one is asking the relay to carry them (`Relay.Server`, the web port)
  - `:port_target` — a function from a port's number to the `{ip, port}`
    a browser asking for that forwarded port is carried to, or nil for a
    port this server does not offer. Without it no port is carried.
  - `:alpn_target` — a function from the protocols a sealed visitor's
    TLS hello asks for by name (ALPN, `Relay.Hello`) to the `{ip, port}`
    of another listener of this server's for it, or nil for `target`. The
    hello is read to know, and passed on as it came; the TLS is still
    between the visitor and whichever listener it goes to. For a listener
    proving this server's name to a certificate authority (ACME's
    `acme-tls/1`), or one that speaks something other than https on the
    same name. Without it nothing of a visitor is read.
  - `:notify` — a pid told `{:relay, status}` when the status changes

  The relay is trusted with nothing: not this server's key, not what
  visitors say. Holding it to a pin or a signed certificate only makes sure
  the name is being asked of the right relay.
  """
  use GenServer
  require Logger

  alias Relay.{Key, Protocol, Splice}

  @ping_ms 20_000
  @timeout 10_000
  @backoff_min 500
  @backoff_max 15_000
  # Nothing heard from the relay for this long: the link is taken for dead.
  @deaf_ms 50_000
  # Attached for this long: the link is taken for steady.
  @steady_ms 30_000
  # Visitors being handed on at once (dialling the relay back, reading a
  # hello, reaching the listener): one more is refused as a port nobody
  # serves is, so a flood of visitors costs a few processes, not one each.
  # Once handed on, a visitor counts against the listener it reached.
  @handing_max 32

  @doc false
  # Its state's shape, for a deploy taken as the program runs: raised when
  # the keys change (`Loopyard.StateVersion`).
  def __state_version__ do
    %{
      version: 1,
      keys:
        ~w(relay relay_pin name key cert target web_target port_target sealed_port_target alpn_target
           web_origin ports notify handing socket origin error backoff heard since)a
    }
  end

  def start_link(opts) do
    {name, opts} = Keyword.pop(opts, :process_name, __MODULE__)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  `%{up: boolean, origin: the address visitors use | nil, web_origin: the
  one browsers use, when the relay carries them | nil, error: why not | nil}`
  """
  def status(server \\ __MODULE__), do: GenServer.call(server, :status)

  @impl true
  def init(opts) do
    state = %{
      relay: Keyword.fetch!(opts, :relay),
      relay_pin: Keyword.get(opts, :relay_pin),
      name: Keyword.fetch!(opts, :name),
      key: Keyword.fetch!(opts, :key),
      cert: Keyword.fetch!(opts, :cert),
      target: Keyword.fetch!(opts, :target),
      web_target: Keyword.get(opts, :web_target),
      port_target: Keyword.get(opts, :port_target),
      sealed_port_target: Keyword.get(opts, :sealed_port_target),
      alpn_target: Keyword.get(opts, :alpn_target),
      web_origin: nil,
      ports: nil,
      notify: Keyword.get(opts, :notify),
      # The visitors being handed on now: their processes, each monitored.
      handing: %{},
      socket: nil,
      origin: nil,
      error: nil,
      backoff: @backoff_min,
      heard: 0,
      since: 0
    }

    send(self(), :connect)
    Process.send_after(self(), :ping, @ping_ms)
    {:ok, state}
  end

  @impl true
  def handle_call(:status, _from, state),
    do: {:reply, status_of(state), state}

  defp status_of(state) do
    %{
      up: state.socket != nil,
      origin: state.origin,
      web_origin: state.socket && state.web_origin,
      # The ports the relay carries this server's forwarded ports at: `[first, last]`.
      ports: state.socket && state.ports,
      error: state.error
    }
  end

  @impl true
  def handle_info(:connect, %{socket: nil} = state) do
    case attach(state) do
      {:ok, socket, origin, web_origin, ports} ->
        Logger.info("relay: reachable at #{origin}")
        :ssl.setopts(socket, active: :once)

        {:noreply,
         tell(%{
           state
           | socket: socket,
             origin: origin,
             web_origin: web_origin,
             ports: ports,
             error: nil,
             heard: now(),
             since: now()
         })}

      {:error, reason} ->
        if reason != state.error, do: Logger.warning("relay: not attached: #{reason}")
        Process.send_after(self(), :connect, state.backoff)

        {:noreply, tell(%{state | error: reason, backoff: min(state.backoff * 2, @backoff_max)})}
    end
  end

  def handle_info(:connect, state), do: {:noreply, state}

  def handle_info(:ping, state) do
    Process.send_after(self(), :ping, @ping_ms)

    cond do
      state.socket == nil ->
        {:noreply, state}

      # The relay answers every ping. Nothing heard for this long is a
      # link that died without saying: said so, and dialled again.
      now() - state.heard > @deaf_ms ->
        {:noreply, dropped(state, "the relay stopped answering")}

      true ->
        :ssl.send(state.socket, Jason.encode!(%{ping: true}))
        # Up long enough to be believed: the next drop starts from a short wait.
        backoff = if now() - state.since > @steady_ms, do: @backoff_min, else: state.backoff
        {:noreply, %{state | backoff: backoff}}
    end
  end

  def handle_info({:ssl, socket, frame}, %{socket: socket} = state) do
    state = %{state | heard: now()}

    with {:ok, %{"open" => id} = asked} when is_binary(id) <- Jason.decode(frame) do
      # A browser in the clear goes to the listener kept for that, and only
      # if this server has one: the relay's saying so is not enough.
      # A browser asking for a forwarded port goes where this server says
      # that port is, and nowhere if it does not offer it.
      target =
        case asked do
          %{"web" => true, "port" => port} when is_integer(port) ->
            state.web_target && state.port_target && state.port_target.(port)

          %{"web" => true} ->
            state.web_target

          # A sealed visitor who came to the relay at a forwarded port's
          # number: to where this server ends TLS for that port, or nowhere.
          %{"port" => port} when is_integer(port) ->
            state.sealed_port_target && state.sealed_port_target.(port)

          _ ->
            state.target
        end

      if target && map_size(state.handing) < @handing_max do
        # Only a sealed visitor to this server's own name is read: a
        # browser in the clear has no TLS hello here, and a forwarded port
        # is that port's.
        by_alpn = if target == state.target, do: state.alpn_target

        me = %{
          relay: state.relay,
          relay_pin: state.relay_pin,
          target: target,
          alpn_target: by_alpn,
          client: self()
        }

        {:ok, pid} = Task.start(fn -> stream(me, id) end)
        {:noreply, next(socket, put_in(state.handing[pid], Process.monitor(pid)))}
      else
        # Nothing there (a port not forwarded), or too many on their way
        # in: said, so the visitor is not kept waiting. A relay from
        # before this takes it for a ping.
        :ssl.send(socket, Jason.encode!(%{no: id}))
        {:noreply, next(socket, state)}
      end
    else
      _ -> {:noreply, next(socket, state)}
    end
  end

  # A visitor handed on, or that never was: no longer on its way in.
  def handle_info({:handed, pid}, state) do
    {ref, handing} = Map.pop(state.handing, pid)
    if ref, do: Process.demonitor(ref, [:flush])
    {:noreply, %{state | handing: handing}}
  end

  def handle_info({:DOWN, _ref, :process, pid, _reason}, state),
    do: {:noreply, %{state | handing: Map.delete(state.handing, pid)}}

  def handle_info({closed, socket}, %{socket: socket} = state) when closed in [:ssl_closed],
    do: {:noreply, dropped(state, "the relay closed the connection")}

  def handle_info({:ssl_error, socket, reason}, %{socket: socket} = state),
    do: {:noreply, dropped(state, inspect(reason))}

  def handle_info(_other, state), do: {:noreply, state}

  # A link that drops soon after it attached waits longer each time: a
  # relay that lets in and lets go is not dialled twice a second for ever.
  defp dropped(state, reason) do
    if state.socket, do: :ssl.close(state.socket)
    Process.send_after(self(), :connect, state.backoff)
    tell(%{state | socket: nil, error: reason, backoff: min(state.backoff * 2, @backoff_max)})
  end

  defp now, do: System.monotonic_time(:millisecond)

  @doc false
  # Why the relay said no, naming the name only when one was asked for.
  def refused(name, reason) when name in [nil, ""], do: "the relay refused this server: #{reason}"
  def refused(name, reason), do: "the relay refused the name #{name}: #{reason}"

  defp next(socket, state) do
    :ssl.setopts(socket, active: :once)
    state
  end

  defp tell(state) do
    if state.notify, do: send(state.notify, {:relay, status_of(state)})

    state
  end

  # Dial, check it is the relay, prove our key against its challenge, and be
  # given the name.
  defp attach(state) do
    with {:ok, socket} <- dial(state.relay, state.relay_pin),
         :ok <- :ssl.send(socket, Jason.encode!(%{t: "control"})),
         {:ok, frame} <- :ssl.recv(socket, 0, @timeout),
         {:ok, %{"nonce" => nonce}} <- Jason.decode(frame),
         {:ok, nonce} <- Base.decode64(nonce),
         signature = Key.sign(Protocol.claim(nonce, state.name), state.key),
         :ok <-
           :ssl.send(
             socket,
             Jason.encode!(%{
               name: state.name,
               web: state.web_target != nil,
               cert: Base.encode64(state.cert),
               sig: Base.encode64(signature)
             })
           ),
         {:ok, frame} <- :ssl.recv(socket, 0, @timeout),
         {:ok, answer} <- Jason.decode(frame) do
      case answer do
        %{"ok" => true, "origin" => origin} ->
          ports =
            case answer["ports"] do
              [first, last] when is_integer(first) and is_integer(last) -> [first, last]
              _ -> nil
            end

          {:ok, socket, origin, answer["web_origin"], ports}

        %{"error" => reason} ->
          :ssl.close(socket)
          {:error, refused(state.name, reason)}

        _ ->
          :ssl.close(socket)
          {:error, "the relay's answer was not understood"}
      end
    else
      {:error, reason} when is_binary(reason) -> {:error, reason}
      {:error, reason} -> {:error, "cannot reach the relay: #{inspect(reason)}"}
      _ -> {:error, "the relay's answer was not understood"}
    end
  end

  # One visitor: a fresh connection to the relay, named by the id it just
  # gave us, joined to the listener it is for.
  defp stream(%{relay: relay, relay_pin: pin, target: target} = state, id) do
    with {:ok, tunnel} <- dial(relay, pin),
         :ok <- :ssl.send(tunnel, Jason.encode!(%{t: "stream", id: id})),
         :ok <- :ssl.setopts(tunnel, packet: 0),
         {:ok, {ip, port}, first} <- aim(tunnel, target, state[:alpn_target]),
         {:ok, local} <-
           :gen_tcp.connect(ip, port, [:binary, active: false, nodelay: true], @timeout),
         :ok <- if(first == "", do: :ok, else: :gen_tcp.send(local, first)) do
      send(state.client, {:handed, self()})
      Splice.run({:ssl, tunnel}, {:tcp, local})
    end
  end

  # Where this visitor goes, and what was read of it to know: with an
  # `alpn_target`, its TLS hello, which is in the clear, and is passed on
  # as it came.
  defp aim(_tunnel, target, nil), do: {:ok, target, ""}

  defp aim(tunnel, target, by_alpn) do
    with {:ok, first} <- Relay.Hello.read(&:ssl.recv(tunnel, 0, &1), @timeout) do
      {:ok, by_alpn.(Relay.Hello.alpn(first)) || target, first}
    end
  end

  defp dial({host, port}, pin) do
    host = if is_binary(host), do: String.to_charlist(host), else: host
    # TLS 1.3 and nothing older: the relay is ours and offers nothing else.
    base = [:binary, active: false, packet: 4, nodelay: true, versions: [:"tlsv1.3"]]

    trust =
      if pin,
        do: [verify: :verify_none, log_level: :error],
        else: [
          verify: :verify_peer,
          cacerts: :public_key.cacerts_get(),
          customize_hostname_check: [
            match_fun: :public_key.pkix_verify_hostname_match_fun(:https)
          ]
        ]

    with {:ok, socket} <- :ssl.connect(host, port, base ++ trust, @timeout) do
      if pin == nil or match?({:ok, der} when is_binary(der), peer(socket, pin)) do
        {:ok, socket}
      else
        :ssl.close(socket)
        {:error, "what answered there is not the relay this server was given (#{pin})"}
      end
    end
  end

  defp peer(socket, pin) do
    with {:ok, der} <- :ssl.peercert(socket), true <- Key.pinned?(der, pin), do: {:ok, der}
  end
end
