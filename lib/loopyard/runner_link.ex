defmodule Loopyard.RunnerLink do
  @moduledoc """
  Runners linked with Tether (`Loopyard.Wire.Shapes`): three listeners, one
  handler, and one way on from there (`Machines.attach/5`, `deliver/2`), so
  nothing above the link knows which one a runner came over.

    * **The socket file**, for the runner on this machine. It is in a folder
      only its owner can open, so the operating system keeps other users
      out; the runner also proves it holds this machine's join token
      (Tether's `secret:`) without sending it. Nothing is encrypted: nothing
      leaves the machine.
    * **The machine link**, for runners on other machines: TLS 1.3 on the
      server's port plus two (`network_port/1`; the plain-http guide has plus one),
      at the address the server listens at (`--lan` or `--bind`). Each end
      is known by its key, as SSH hosts are. The server shows its own
      certificate (`Loopyard.ServerKey`); the runner checks the key in it
      against the pin it joined with inside the TLS handshake, before it
      shows its own certificate (`LoopyardRunner.Link.pinned/3`). The runner
      shows the certificate of its machine's own key, made on that machine
      when it joined (`LoopyardRunner.MachineKey`); TLS proves it holds the
      key, and `authenticate:` looks the key's pin up among the machines
      (`Machines.by_key/1`). Nothing secret crosses, and nothing secret is
      in a hello, so nothing Tether keeps or reports about a connection
      holds one.
    * **The machine link through the relay** (`start_relayed/1`), for a
      machine that cannot reach the other: the same listener on loopback,
      started with remote access (`Loopyard.Remote`). The runner dials this
      server's address at the relay and names `Loopyard.Wire.Shapes.protocol/0`
      in its TLS hello (ALPN); the relay carries the connection sealed, as it
      carries every visitor, and this server's end of it hands a hello that
      names the protocol here instead of to the web (`Relay.Hello`). TLS runs
      between the runner and this listener, so each end proves its key
      exactly as on the machine link, and the relay can read none of it. A
      machine is let in this way only while remote access is paid for
      (`Loopyard.Remote.Shop.covered?/0`): asked at its hello, it is told
      `{:refused, :needs_remote_access}` and let go, which its runner says,
      and the Machines page shows. (A refusal in `authenticate:` would reach
      the runner only as Tether's `:not_allowed`.) Direct links are never
      gated.

  Why keys and not Tether's other ways: a `secret:` is one shared identity
  (any machine holding it could pass for another, or for the server), and
  `identity:` (`Tether.Authority`) would make a second root of trust beside
  the server's key, with server certificates to renew every 30 days, and
  takes `socket:` away, so the runner could not hold the server to the pin
  it was given. Both ends' checks are pins Tether cannot see, so both are
  started `anyone: true`, which says exactly that.

  This module is the listeners' handler: a clause for each message a runner
  sends, its guards the shape of each field (`Loopyard.Wire.Shapes`); a
  message none matches is not understood, and dropped. It has no
  `handle_stream/2`: the server opens streams (a forwarded port's
  connections, `Loopyard.Ports`), and Tether refuses every stream a runner
  would open, `:not_understood`.
  """
  @behaviour Tether.Handler
  use Loopyard.StateVersion, version: 1, keys: [:machine, :run, :via], handler: true

  import Bitwise
  import Loopyard.Wire.Shapes
  require Logger

  alias Loopyard.{Agents, Machine, Machines, ServerKey, Wire}
  alias Loopyard.Wire.Shapes

  # The system caps a socket file's whole path at about a hundred bytes.
  @socket_path_limit 103

  # How long a connection to a machine link has to be through TLS, its
  # hello and `authenticate:`: a runner on a slow network takes well under
  # a second, and one that says nothing holds a slot no longer than this.
  @handshake_ms 5_000

  # Machines linked through the relay at once: more than any one server
  # has, and few enough that a flood through the relay is bounded here too.
  @relayed_peers 64

  @doc """
  Where the socket is: in the home, or, for a home whose path is too long
  for a socket file, in a folder of this user's own under `/tmp`, named
  for the home (`start_link/0` makes it, and will not use one anyone else made).
  """
  def path do
    in_home = Loopyard.path(["link", "runner.sock"])

    if byte_size(in_home) <= @socket_path_limit do
      in_home
    else
      home = Loopyard.home()
      name = :sha256 |> :crypto.hash(home) |> Base.url_encode64(padding: false)
      Path.join(["/tmp", "loopyard-#{File.stat!(home).uid}", binary_part(name, 0, 16) <> ".sock"])
    end
  end

  @doc """
  The machine link's port for a server on `web_port`: two above it, as the
  guide is one above (`Loopyard.Application`). Derived rather than another
  setting, so a server is one number to remember and to open on a firewall
  with its neighbours; the command carries it to the runner.
  """
  def network_port(web_port), do: web_port + 2

  @doc "Where the machine link is listening on this server: its port, or nil."
  def link_port, do: Application.get_env(:loopyard, :link_port)

  # The most addresses said to a runner (`{:link_at, _}`): its bound.
  @most_addresses 8

  @doc """
  Every address another machine can reach the machine link at now, as
  `"host:port"`, best first (Wi-Fi or a cable, then Tailscale, then the
  rest, as `Loopyard.Connect` orders them): said to each runner elsewhere
  (`{:link_at, _}`), which keeps them and dials each in turn
  (`LoopyardRunner.LinkAt`). Only where it listens: every address of this
  machine but loopback when it listens on all of them (`--lan`), the one
  address it was bound to (`--bind`), and none when it listens on this
  machine only or the link is not listening.
  """
  def addresses do
    addresses(
      Application.get_env(:loopyard, :link_ip),
      link_port(),
      Application.get_env(:loopyard, :interfaces, &:inet.getifaddrs/0)
    )
  end

  @doc false
  # `interfaces` answers as `:inet.getifaddrs/0` does.
  def addresses(ip, port, interfaces) when is_tuple(ip) and is_integer(port) do
    hosts =
      cond do
        not Loopyard.CLI.exposed?(ip) -> []
        ip in [{0, 0, 0, 0}, {0, 0, 0, 0, 0, 0, 0, 0}] -> every_address(interfaces)
        true -> [ip]
      end

    hosts
    |> Enum.map(&(&1 |> :inet.ntoa() |> to_string()))
    |> Enum.uniq()
    |> Enum.sort_by(&kind_order/1)
    |> Enum.take(@most_addresses)
    |> Enum.map(&LoopyardRunner.RelayAt.text({&1, port}))
  end

  def addresses(_ip, _port, _interfaces), do: []

  # Listening on every address takes IPv4 ones (an IPv6 any-address takes
  # them too, as the join command's address is one): those not on
  # loopback, of interfaces that are up.
  defp every_address(interfaces) do
    case interfaces.() do
      {:ok, list} ->
        for {_name, facts} <- list,
            :up in List.flatten(Keyword.get_values(facts, :flags)),
            {:addr, {a, _, _, _} = ip} <- facts,
            a != 127,
            do: ip

      _ ->
        []
    end
  rescue
    # What the system says of its interfaces is read, never trusted to
    # keep `Loopyard.Machines` up.
    _ -> []
  end

  defp kind_order(host),
    do:
      Enum.find_index(
        ["Wi-Fi or LAN", "Tailscale", "VPN or other"],
        &(&1 == Loopyard.Connect.kind(host))
      )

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
    Machines.local()
    dir = Path.dirname(path())
    File.mkdir_p!(dir)

    case File.lstat!(dir) do
      %File.Stat{type: :directory, uid: uid, mode: mode} ->
        if uid == File.stat!(Loopyard.home()).uid do
          if (mode &&& 0o777) != 0o700, do: File.chmod!(dir, 0o700)
          listen()
        else
          not_ours(dir)
        end

      _ ->
        not_ours(dir)
    end
  end

  defp not_ours(dir) do
    Logger.error(
      "runner link: #{dir} is not a folder of this user's own; the local runner is not started"
    )

    :ignore
  end

  defp listen do
    Tether.Listener.start_link(
      [
        transport: :local,
        path: path(),
        secret: Machines.local_token(),
        authenticate: &__MODULE__.on_this_machine/1,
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
        socket: keys(ServerKey.certfile()),
        # The pins are checked where Tether cannot see them: see the moduledoc.
        anyone: true,
        authenticate: &__MODULE__.direct/2,
        max_peers_per_address: 16,
        handshake_timeout: @handshake_ms
      ] ++ shared()
    )
    |> tap(fn
      {:ok, pid} -> Process.register(pid, __MODULE__.Network)
      _ -> :ok
    end)
  end

  @doc """
  The machine link through the relay: the same as the machine link, on
  loopback at a port of the system's choosing, for `Loopyard.Remote` to
  hand relayed runners to (`Tether.address/1`). `certfile` is the
  certificate for this server's key that says nothing of this machine
  (`Loopyard.ServerKey.remote_cert!/0`), never one an authority signed:
  a runner takes only certificates for that key, and a signed one comes
  with its authority's.
  Linked to the caller, which stops it with the relay.
  """
  def start_relayed(certfile) do
    Tether.Listener.start_link(
      [
        transport: :tls,
        ip: {127, 0, 0, 1},
        port: 0,
        socket: keys(certfile) ++ [alpn_preferred_protocols: [Shapes.protocol()]],
        anyone: true,
        authenticate: &__MODULE__.relayed/2,
        # Every peer here comes from loopback, through the relay client,
        # so a cap per address would be a cap on everyone: Tether's is
        # left at `max_peers:` (its default), the one bound here.
        max_peers: @relayed_peers,
        handshake_timeout: @handshake_ms
      ] ++ shared()
    )
    |> tap(fn
      {:ok, pid} -> Process.register(pid, __MODULE__.Relayed)
      _ -> :ok
    end)
  end

  defp keys(certfile) do
    [
      certfile: certfile,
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
    ]
  end

  defp shared do
    [
      protocol: Shapes.protocol(),
      versions: Shapes.versions(),
      handler: __MODULE__,
      max_frame_bytes: Shapes.max_frame_bytes(),
      max_casts: 50_000,
      max_streams: Shapes.max_streams(),
      stream_window_bytes: Shapes.stream_window_bytes(),
      max_streams_bytes: Shapes.max_streams_bytes()
    ]
  end

  @doc false
  # The TLS check of a runner's certificate: taken whoever signed it, since
  # nobody did. The handshake still proves the runner holds the key in it,
  # and `by_key/2` decides whether that key is a machine's.
  def any_key(_certificate, _event, state), do: {:valid, state}

  # Tether keeps these for as long as it listens, so they are named: a
  # function made in place would be this code's for ever, and never the
  # code a deploy brings (`Loopyard.Deploy`).
  @doc false
  def on_this_machine(hello), do: let_in(hello, Machines.local().id, :local)
  @doc false
  def direct(hello, identity), do: by_key(hello, identity, :direct)
  @doc false
  def relayed(hello, identity), do: by_key(hello, identity, :relayed)

  # A runner on the machine link is the machine whose key it proved it holds.
  defp by_key(hello, %{certificate: certificate}, via) when is_binary(certificate) do
    case Machines.by_key(Loopyard.Pin.of_cert(certificate)) do
      %Machine{id: id, local: false} -> let_in(hello, id, via)
      _ -> {:error, :unknown_machine}
    end
  rescue
    _ -> {:error, :unknown_machine}
  end

  defp by_key(_hello, _identity, _via), do: {:error, :unknown_machine}

  # Who may take the seat. A run (one start of a runner, `run:` in its
  # hello) of a machine already turned away as outdated is let in beside
  # the seat, never to it: it is told `unwelcome` again at its hello (so
  # it can still bring itself up to date) without taking the place of the
  # runner there, or replacing the local runner once more. A runner coming
  # back after another took its place (`rejoin:`) is let in only to an
  # empty seat, or to one its own run holds (its own stale connection).
  # The hello is the client's word, so it is checked first: a machine, and
  # perhaps a run and `rejoin`, nothing else (`Loopyard.Wire.Shapes.hello?/1`).
  defp let_in(hello, id, via) do
    run = hello[:run]
    assigns = %{machine: id, run: run, via: via}

    cond do
      not Shapes.hello?(hello) -> {:error, :bad_hello}
      turned_away?(id, run) -> {:ok, {:turned_away, id, run}, assigns}
      hello[:rejoin] == true and taken?(id) and run != seated(id) -> {:error, :taken}
      true -> {:ok, id, assigns}
    end
  end

  # Who holds the seat, recorded once a run is in and attached (its hello
  # taken), not when it authenticates: Tether can still refuse it after
  # that (a run it already replaced), and then it holds nothing.
  defp seat(id, run), do: :persistent_term.put({__MODULE__, :seat, id}, run)

  defp seated(id), do: :persistent_term.get({__MODULE__, :seat, id}, nil)

  # Kept for as long as this server runs, by machine and run: a run is one
  # process, which is not updated in place. A runner from before runs
  # (`run: nil`) counts as one run of its machine, and holds back no other
  # machine's.
  defp turned_away?(id, run),
    do: {id, run} in :persistent_term.get({__MODULE__, :turned_away}, [])

  # Whether this is the first time this run is turned away.
  defp turn_away(id, run) do
    runs = :persistent_term.get({__MODULE__, :turned_away}, [])

    if {id, run} in runs do
      false
    else
      :persistent_term.put({__MODULE__, :turned_away}, Enum.take([{id, run} | runs], 64))
      true
    end
  end

  @doc false
  # For tests: forget which runs were turned away.
  def forget_turned_away, do: :persistent_term.erase({__MODULE__, :turned_away})

  defp taken?(id) do
    Enum.any?([listener(), network(), relayed()], fn
      nil -> false
      listener -> Tether.whereis(listener, id) != nil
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

  @doc "The relayed machine link's listener, or nil while no relay is used."
  def relayed, do: Process.whereis(__MODULE__.Relayed)

  # --- what a runner sends (`Tether.Handler`) ---

  @impl true
  def handle_cast({:hello, machine, wire, procs, facts} = m, peer)
      when machine(machine) and int(wire) and list(procs, 10_000) and is_map(facts),
      do: take(m, peer, utf8?([machine]) and proc_rows?(procs) and plain?(facts))

  def handle_cast({:started, proc, os_pid} = m, peer) when proc(proc) and int(os_pid),
    do: take(m, peer, utf8?([proc]))

  def handle_cast({:start_failed, proc, reason} = m, peer) when proc(proc) and text(reason),
    do: take(m, peer, utf8?([proc, reason]))

  def handle_cast({:installing, proc, line} = m, peer) when proc(proc) and text(line),
    do: take(m, peer, utf8?([proc, line]))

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

  def handle_cast({:packed, ref, answer} = m, peer) when ref(ref) and is_map(answer),
    do: take(m, peer, utf8?([ref]) and plain?(answer))

  def handle_cast({:login, report} = m, peer) when is_map(report),
    do: take(m, peer, plain?(report))

  def handle_cast({:update, report} = m, peer) when is_map(report),
    do: take(m, peer, plain?(report))

  def handle_cast({:tools, report} = m, peer) when is_map(report),
    do: take(m, peer, plain?(report))

  # A sign-in this machine renewed itself, newer than the server's.
  def handle_cast({:sign_in, kind, account, auth} = m, peer)
      when bytes(kind, 32) and bytes(account, 64) and bytes(auth, 65_536),
      do: take(m, peer, utf8?([kind, account, auth]))

  def handle_cast({:ports, rows} = m, peer) when list(rows, 10_000),
    do: take(m, peer, port_rows?(rows))

  def handle_cast({:port_opened, proc, port, info} = m, peer) when proc(proc) and port(port),
    do: take(m, peer, utf8?([proc]) and plain?(info))

  def handle_cast({:port_closed, proc, port} = m, peer) when proc(proc) and port(port),
    do: take(m, peer, utf8?([proc]))

  def handle_cast({:propose, proc, ref, request} = m, peer) when proc(proc) and ref(ref),
    do: take(m, peer, utf8?([proc, ref]) and plain?(request))

  # A part of this server's program for a machine, by its hash
  # (`Loopyard.Builds`), for a runner taking it (`LoopyardRunner.Upgrade`).
  # Only to a machine let in by its key on the machine link, directly or
  # through the relay: the program goes nowhere else this way, and never
  # to a run turned away (whose id is not the machine's).
  @impl true
  def handle_call({:build_part, sha, n}, peer) when bytes(sha, 64) and int(n, 0) do
    if peer.assigns[:via] in [:direct, :relayed] and peer.id == peer.assigns[:machine],
      do: Loopyard.Builds.part(sha, n),
      else: {:error, :unknown_build}
  end

  # A message whose guards held but whose strings or items did not is
  # dropped here, as one no clause matched is by Tether.
  defp take(message, peer, true), do: arrived(message, peer)
  defp take(_message, _peer, false), do: :dropped

  # Casts from one connection arrive one at a time in one process, made
  # for that connection, so whether it said hello is kept there.
  defp arrived({:hello, _name, wire, procs, facts}, peer) do
    machine = peer.assigns.machine

    cond do
      # Through the relay while remote access is not paid for: told why,
      # as plainly as a runner of another version is, and let go. Asked at
      # each hello, so paying lets the next one in.
      peer.assigns.via == :relayed and not Loopyard.Remote.Shop.covered?() ->
        Machines.refused(machine, :needs_remote_access)
        _ = Tether.cast(peer.pid, {:refused, :needs_remote_access})
        close(peer.pid)

      wire == Wire.version() and peer.id == machine ->
        welcome(machine, peer, procs, facts)

      true ->
        unwelcome(machine, peer, wire)
    end
  end

  # Nothing is acted on from a runner that has not said hello.
  defp arrived(term, peer) do
    if Process.get(:loopyard_attached), do: deliver(peer.assigns.machine, term)
    :ok
  end

  defp welcome(machine, peer, procs, facts) do
    Process.put(:loopyard_attached, true)
    seat(machine, peer.assigns[:run])
    # A runner on this machine left over from a build without streams (its
    # Tether speaks revision 5) cannot carry its agents' ports, and is not
    # offered builds as one elsewhere is: it is replaced, as one of another
    # vocabulary is. One elsewhere is let in and takes this server's build
    # (`Machines`); until then its ports say it needs its update.
    streams? = streams?(peer.pid)
    if peer.assigns.via == :local and not streams?, do: Loopyard.LocalRunner.outdated(machine)

    # The machine sends to its runner through a process of its own, which
    # goes when the connection does: then the machine is detached. Whether
    # it carries ports is this side's word, never the runner's.
    facts = facts |> Map.put("streams", streams?) |> seen_at(peer)
    Machines.attach(machine, bridge(peer.pid), facts, procs, peer.assigns.via)
    # The wire's record of this link: up from now, down when this connection ends.
    Loopyard.WireWatch.up(machine, :machine, peer.pid, peer.assigns.via)
  end

  # Where a machine linked directly is, as this side saw its connection
  # (never what it says of itself): "seen_at", the address a page's
  # request is matched against to tell which machine a person sits at
  # (`Loopyard.Screens.at/2`). Through the relay or the socket file it
  # would say nothing true, so it is not kept.
  defp seen_at(facts, %{assigns: %{via: :direct}, pid: pid}) do
    case Tether.info(pid) do
      {:ok, %{address: {ip, _port}}} ->
        Map.put(facts, "seen_at", ip |> :inet.ntoa() |> to_string())

      _ ->
        Map.delete(facts, "seen_at")
    end
  catch
    :exit, _ -> Map.delete(facts, "seen_at")
  end

  defp seen_at(facts, _peer), do: Map.delete(facts, "seen_at")

  defp unwelcome(machine, peer, wire) do
    # A runner from another version: the one this server started is
    # replaced at once, one elsewhere fetches this server's build
    # (`LoopyardRunner.Update`), and the Machines page says why. The
    # first time for a run; after that (`let_in/3`), it is only told again.
    # A runner whose messages changed shape without the Wire version
    # moving speaks another `Loopyard.Wire.Shapes.versions/0`, and
    # Tether refuses it before it gets here.
    if turn_away(machine, peer.assigns[:run]) do
      Loopyard.LocalRunner.outdated(machine)
      Machines.turned_away(machine, wire)
    end

    _ = Tether.cast(peer.pid, {:unwelcome, Wire.version()})
    close(peer.pid)
  end

  @doc "Whether the connection `peer` can carry streams (Tether revision 6 or later)."
  def streams?(peer) do
    match?(
      {:ok, %{revision: revision}} when is_integer(revision) and revision >= 6,
      Tether.info(peer)
    )
  catch
    :exit, _ -> false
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

  def deliver(machine, {:packed, ref, answer}), do: Loopyard.Moves.answered(machine, ref, answer)
  def deliver(machine, {:vitals, report}), do: Machines.vitals(machine, report)
  def deliver(machine, {:login, report}), do: Machines.login(machine, report)
  def deliver(machine, {:update, report}), do: Machines.update(machine, report)
  def deliver(machine, {:tools, report}), do: Machines.tools(machine, report)

  def deliver(machine, {:sign_in, kind, account, auth}),
    do: Loopyard.SignIns.offered(machine, kind, account, auth)

  def deliver(machine, message), do: Agents.from_runner(machine, message)

  @doc """
  The Tether connection behind `runner` (what `Machines.runner/1` gives),
  for opening a stream on it; nil when it is gone.
  """
  def peer(runner) when is_pid(runner) do
    ref = Process.monitor(runner)
    send(runner, {:peer, self(), ref})

    receive do
      {^ref, peer} ->
        Process.demonitor(ref, [:flush])
        peer

      {:DOWN, ^ref, _, _, _} ->
        nil
    after
      5_000 ->
        Process.demonitor(ref, [:flush])
        nil
    end
  end

  def peer(_runner), do: nil

  # `Machines` sends `{:send, term}` and `:close` to whatever a runner is
  # attached through; `peer/1` asks it which connection that is.
  defp bridge(peer) do
    spawn(fn ->
      Loopyard.Deploy.Loop.mark()
      relay(peer, Process.monitor(peer))
    end)
  end

  @doc false
  # One for each machine, for as long as its link is up.
  def relay(peer, ref) do
    receive do
      :new_code ->
        __MODULE__.relay(peer, ref)

      # Telling a runner it was removed is the last word to one that may
      # already be gone: nothing to say if it does not arrive.
      {:send, {:removed, _} = term} ->
        _ = Tether.cast(peer, term)
        relay(peer, ref)

      {:send, term} ->
        with {:error, reason} <- Tether.cast(peer, term),
             do:
               Logger.warning("runner link: could not send #{elem(term, 0)}: #{inspect(reason)}")

        relay(peer, ref)

      {:peer, from, asked} ->
        send(from, {asked, peer})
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
