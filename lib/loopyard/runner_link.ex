defmodule Loopyard.RunnerLink do
  @moduledoc """
  Runners linked with Tether (`Loopyard.Wire.Shapes`): two listeners, one
  handler, and one way on from there (`Machines.attach/5`, `deliver/2`), so
  nothing above the link knows which one a runner came over.

    * **The socket file**, for the runner on this machine. It is in a folder
      of the home only its owner can open, so the operating system keeps
      other users out; the runner also proves it holds this machine's join
      token (Tether's `secret:`) without sending it. Nothing is encrypted:
      nothing leaves the machine.
    * **The machine link**, for runners on other machines: TLS 1.3 on the
      server's port plus two (`network_port/1`; the plain-http guide has plus one),
      at the address the server listens at (`--lan` or `--bind`). Each end
      is known by its key, as SSH hosts are. The server shows its own
      certificate (`Loopyard.ServerKey`); the runner checks the key in it
      against the pin it joined with before it says anything. The runner
      shows the certificate of its machine's own key, made on that machine
      when it joined (`LoopyardRunner.MachineKey`); TLS proves it holds the
      key, and `authenticate:` looks the key's pin up among the machines
      (`Machines.by_key/1`). Nothing secret crosses, and nothing secret is
      in a hello, so nothing Tether keeps or reports about a connection
      holds one.

  Why keys and not Tether's other ways: a `secret:` is one shared identity
  (any machine holding it could pass for another, or for the server), and
  `identity:` (`Tether.Authority`) would make a second root of trust beside
  the server's key, with server certificates to renew every 30 days, and
  takes `socket:` away, so the runner could not hold the server to the pin
  it was given. Both ends' checks are pins Tether cannot see, so both are
  started `anyone: true`, which says exactly that.

  A runner through the relay still dials the WebSocket
  (`LoopyardWeb.RunnerSocket`) until relayed machine links are built
  (phase 2).

  This module is the listeners' handler: a clause for each message a runner
  sends, its guards the shape of each field (`Loopyard.Wire.Shapes`); a
  message none matches is not understood, and dropped.
  """
  @behaviour Tether.Handler

  import Loopyard.Wire.Shapes
  require Logger

  alias Loopyard.{Agents, Machine, Machines, ServerKey, Wire}
  alias Loopyard.Wire.Shapes

  # The system caps a socket file's whole path at about a hundred bytes.
  @socket_path_limit 103

  @doc "Where the socket is."
  def path, do: Loopyard.path(["link", "runner.sock"])

  @doc """
  The machine link's port for a server on `web_port`: two above it, as the
  guide is one above (`Loopyard.Application`). Derived rather than another
  setting, so a server is one number to remember and to open on a firewall
  with its neighbours; the join line carries it to the runner.
  """
  def network_port(web_port), do: web_port + 2

  @doc "Where the machine link is listening on this server: its port, or nil."
  def link_port, do: Application.get_env(:loopyard, :link_port)

  @doc """
  `{Loopyard.RunnerLink, {:network, ip, port}}` is the machine link;
  `Loopyard.RunnerLink` alone is the socket file.
  """
  def child_spec({:network, ip, port}),
    do: %{
      id: __MODULE__.Network,
      start: {__MODULE__, :start_network, [ip, port]},
      type: :supervisor
    }

  def child_spec(_local),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, []}, type: :supervisor}

  def start_link do
    if byte_size(path()) > @socket_path_limit do
      # The WebSocket still reaches this server, and the local runner is
      # started without a socket to dial (`listening?/0`).
      Logger.warning(
        "runner link: #{path()} is too long for a socket file; the local runner uses the WebSocket"
      )

      :ignore
    else
      listen()
    end
  end

  defp listen do
    machine = Machines.local()
    dir = Path.dirname(path())
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)

    Tether.Listener.start_link(
      [
        transport: :local,
        path: path(),
        secret: Machines.local_token(),
        authenticate: fn hello -> let_in(hello, machine.id, :local) end,
        max_peers: 4
      ] ++ shared()
    )
    |> tap(fn
      {:ok, pid} -> Process.register(pid, __MODULE__.Listener)
      _ -> :ok
    end)
  end

  @doc "The machine link: Tether over TLS at `ip` and `port`, for runners on other machines."
  def start_network(ip, port) do
    :ok = ServerKey.ensure!()

    Tether.Listener.start_link(
      [
        transport: :tls,
        ip: ip,
        port: port,
        socket: [
          certfile: ServerKey.certfile(),
          keyfile: ServerKey.keyfile(),
          # Every runner shows a certificate, or is refused in the TLS
          # handshake. TLS takes any (`any_key/3`) and proves the runner
          # holds its key; `authenticate:` says whose it is. `:ssl` asks for
          # a list of authorities to ask for a certificate at all; this one
          # trusts none.
          verify: :verify_peer,
          fail_if_no_peer_cert: true,
          cacerts: [],
          verify_fun: {&__MODULE__.any_key/3, nil}
        ],
        # The pins are checked where Tether cannot see them: see the moduledoc.
        anyone: true,
        authenticate: fn hello, identity -> by_key(hello, identity) end,
        max_peers_per_address: 16
      ] ++ shared()
    )
    |> tap(fn
      {:ok, pid} -> Process.register(pid, __MODULE__.Network)
      _ -> :ok
    end)
  end

  defp shared do
    [
      protocol: Shapes.protocol(),
      versions: Shapes.versions(),
      handler: __MODULE__,
      max_frame_bytes: Shapes.max_frame_bytes(),
      max_casts: 50_000
    ]
  end

  @doc false
  # The TLS check of a runner's certificate: taken whoever signed it, since
  # nobody did. The handshake still proves the runner holds the key in it,
  # and `by_key/2` decides whether that key is a machine's.
  def any_key(_certificate, _event, state), do: {:valid, state}

  # A runner on the machine link is the machine whose key it proved it holds.
  defp by_key(hello, %{certificate: certificate}) when is_binary(certificate) do
    case Machines.by_key(Loopyard.Pin.of_cert(certificate)) do
      %Machine{id: id, local: false} -> let_in(hello, id, :direct)
      _ -> {:error, :unknown_machine}
    end
  rescue
    _ -> {:error, :unknown_machine}
  end

  defp by_key(_hello, _identity), do: {:error, :unknown_machine}

  # Who may take the seat. A run (one start of a runner, `run:` in its
  # hello) turned away as outdated is not let in again: it would be told
  # the same, and each time the local runner would be replaced. A runner
  # coming back after another took its place (`rejoin:`) is let in only to
  # an empty seat, or to one its own run holds (its own stale connection).
  # The hello is the client's word, so it is checked first: a machine, and
  # perhaps a run and `rejoin`, nothing else (`Loopyard.Wire.Shapes.hello?/1`).
  defp let_in(hello, id, via) do
    run = hello[:run]

    cond do
      not Shapes.hello?(hello) -> {:error, :bad_hello}
      turned_away?(run) -> {:error, :turned_away}
      hello[:rejoin] == true and taken?(id) and run != seated(id) -> {:error, :taken}
      true -> {:ok, id, %{machine: id, run: run, via: via}}
    end
  end

  # Who holds the seat, recorded once a run is in and attached (its hello
  # taken), not when it authenticates: Tether can still refuse it after
  # that (a run it already replaced), and then it holds nothing.
  defp seat(id, run), do: :persistent_term.put({__MODULE__, :seat, id}, run)

  defp seated(id), do: :persistent_term.get({__MODULE__, :seat, id}, nil)

  # Kept for as long as this server runs: a run is one process, which is
  # not updated in place. A runner from before runs (`run: nil`) counts as
  # one.
  defp turned_away?(run), do: run in :persistent_term.get({__MODULE__, :turned_away}, [])

  defp turn_away(run) do
    runs = :persistent_term.get({__MODULE__, :turned_away}, [])

    unless run in runs,
      do: :persistent_term.put({__MODULE__, :turned_away}, Enum.take([run | runs], 64))
  end

  @doc false
  # For tests: forget which runs were turned away.
  def forget_turned_away, do: :persistent_term.erase({__MODULE__, :turned_away})

  defp taken?(id) do
    Enum.any?([listener(), network()], fn
      nil -> false
      listener -> Tether.Listener.whereis(listener, id) != nil
    end)
  catch
    :exit, _ -> false
  end

  @doc "Whether the local runner can reach this server through the socket."
  def listening?, do: listener() != nil

  @doc "The socket file's listener, for `Tether.peers/1` and `Tether.info/1`."
  def listener, do: Process.whereis(__MODULE__.Listener)

  @doc "The machine link's listener, or nil when it is not listening."
  def network, do: Process.whereis(__MODULE__.Network)

  # --- what a runner sends (`Tether.Handler`) ---

  @impl true
  def handle_cast({:hello, machine, wire, procs, facts} = m, peer)
      when machine(machine) and int(wire) and list(procs, 10_000) and is_map(facts),
      do: take(m, peer, utf8?([machine]) and proc_rows?(procs) and plain?(facts))

  def handle_cast({:started, proc, os_pid} = m, peer) when proc(proc) and int(os_pid),
    do: take(m, peer, utf8?([proc]))

  def handle_cast({:start_failed, proc, reason} = m, peer) when proc(proc) and text(reason),
    do: take(m, peer, utf8?([proc, reason]))

  def handle_cast({:output, proc, seq, line} = m, peer)
      when proc(proc) and int(seq) and line(line),
      do: take(m, peer, utf8?([proc]))

  def handle_cast({:taken, proc, n} = m, peer) when proc(proc) and int(n, 0),
    do: take(m, peer, utf8?([proc]))

  def handle_cast({:exited, proc, seq, status, tail} = m, peer)
      when proc(proc) and int(seq) and int(status) and text(tail),
      do: take(m, peer, utf8?([proc, tail]))

  def handle_cast({:gone, proc} = m, peer) when proc(proc), do: take(m, peer, utf8?([proc]))

  def handle_cast({:peeked, proc, ref, nil} = m, peer) when proc(proc) and ref(ref),
    do: take(m, peer, utf8?([proc, ref]))

  def handle_cast({:peeked, proc, ref, tail} = m, peer)
      when proc(proc) and ref(ref) and bytes(tail, 1_048_576),
      do: take(m, peer, utf8?([proc, ref, tail]))

  def handle_cast({:vitals, report} = m, peer), do: take(m, peer, plain?(report))

  def handle_cast({:ports, rows} = m, peer) when list(rows, 10_000),
    do: take(m, peer, port_rows?(rows))

  def handle_cast({:port_opened, proc, port, info} = m, peer) when proc(proc) and port(port),
    do: take(m, peer, utf8?([proc]) and plain?(info))

  def handle_cast({:port_closed, proc, port} = m, peer) when proc(proc) and port(port),
    do: take(m, peer, utf8?([proc]))

  def handle_cast({:propose, proc, ref, request} = m, peer) when proc(proc) and ref(ref),
    do: take(m, peer, utf8?([proc, ref]) and plain?(request))

  def handle_cast({:tcp_data, conn, bytes} = m, peer) when conn(conn) and bytes(bytes, 1_048_576),
    do: take(m, peer, true)

  def handle_cast({:tcp_ack, conn} = m, peer) when conn(conn), do: take(m, peer, true)
  def handle_cast({:tcp_close, conn} = m, peer) when conn(conn), do: take(m, peer, true)

  # A message whose guards held but whose strings or items did not is
  # dropped here, as one no clause matched is by Tether.
  defp take(message, peer, true), do: arrived(message, peer)
  defp take(_message, _peer, false), do: :dropped

  # Casts from one connection arrive one at a time in one process, made
  # for that connection, so whether it said hello is kept there.
  defp arrived({:hello, _name, wire, procs, facts}, peer) do
    machine = peer.assigns.machine

    if wire == Wire.version() do
      Process.put(:loopyard_attached, true)
      seat(machine, peer.assigns[:run])
      # The machine sends to its runner through a process of its own, which
      # goes when the connection does: then the machine is detached.
      Machines.attach(machine, bridge(peer.pid), facts, procs, peer.assigns.via)
    else
      # A runner from another version: the one this server started is
      # replaced at once, one elsewhere fetches this server's build
      # (`LoopyardRunner.Update`), and the Machines page says why.
      # A runner whose messages changed shape without the Wire version
      # moving speaks another `Loopyard.Wire.Shapes.versions/0`, and
      # Tether refuses it before it gets here.
      turn_away(peer.assigns[:run])
      Loopyard.LocalRunner.outdated(machine)
      Machines.turned_away(machine, wire)
      _ = Tether.cast(peer.pid, {:unwelcome, Wire.version()})
      close(peer.pid)
    end
  end

  # Nothing is acted on from a runner that has not said hello.
  defp arrived(term, peer) do
    if Process.get(:loopyard_attached), do: deliver(peer.assigns.machine, term)
    :ok
  end

  # After the `unwelcome` has gone: a cast is sent in order, and stopping
  # the peer lets it finish writing first.
  defp close(peer) do
    spawn(fn ->
      try do
        GenServer.stop(peer, :normal, 5_000)
      catch
        :exit, _ -> :ok
      end
    end)

    :ok
  end

  @doc """
  Where a runner's message goes, whichever link it came over. `hello` is
  for the link to handle; this is everything after it.
  """
  def deliver(machine, port) when elem(port, 0) in [:ports, :port_opened, :port_closed],
    do: Loopyard.Ports.from_runner(machine, port)

  def deliver(machine, tunnel) when elem(tunnel, 0) in [:tcp_data, :tcp_ack, :tcp_close],
    do: Loopyard.Ports.tunnel(machine, tunnel)

  def deliver(machine, {:vitals, report}), do: Machines.vitals(machine, report)
  def deliver(machine, message), do: Agents.from_runner(machine, message)

  # `Machines` sends `{:send, term}` and `:close` to whatever a runner is
  # attached through.
  defp bridge(peer) do
    spawn(fn ->
      ref = Process.monitor(peer)
      relay(peer, ref)
    end)
  end

  defp relay(peer, ref) do
    receive do
      {:send, term} ->
        with {:error, reason} <- Tether.cast(peer, term),
             do:
               Logger.warning("runner link: could not send #{elem(term, 0)}: #{inspect(reason)}")

        relay(peer, ref)

      :close ->
        try do
          GenServer.stop(peer, :normal)
        catch
          :exit, _ -> :ok
        end

      {:DOWN, ^ref, _, _, _} ->
        :ok
    end
  end
end
