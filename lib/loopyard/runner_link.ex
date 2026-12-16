defmodule Loopyard.RunnerLink do
  @moduledoc """
  The runner on this machine, linked through a Unix socket with Hermetic
  (`Loopyard.Wire.Shapes`), instead of the WebSocket remote runners use.

  The socket file is in a folder of the home only its owner can open, so
  the operating system is what keeps other users out; the runner also
  proves it holds this machine's join token (Hermetic's `secret:`) without
  sending it. Nothing is encrypted: nothing leaves the machine.

  What arrives is the same `Loopyard.Wire` term the WebSocket carries, and
  goes to the same place (`deliver/2`). This module is the listener's
  handler: a clause for each message a runner sends, its guards the shape
  of each field (`Loopyard.Wire.Shapes`); a message none matches is not
  understood, and dropped. Only the local machine is reached
  this way; a runner elsewhere still dials `/runner/websocket`.
  """
  @behaviour Hermetic.Handler

  import Loopyard.Wire.Shapes
  require Logger

  alias Loopyard.{Agents, Machines, Wire}
  alias Loopyard.Wire.Shapes

  # The system caps a socket file's whole path at about a hundred bytes.
  @socket_path_limit 103

  @doc "Where the socket is."
  def path, do: Loopyard.path(["link", "runner.sock"])

  def child_spec(_opts),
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

    Hermetic.Listener.start_link(
      transport: :local,
      path: path(),
      protocol: Shapes.protocol(),
      versions: Shapes.versions(),
      handler: __MODULE__,
      secret: Machines.local_token(),
      authenticate: fn hello -> let_in(hello, machine.id) end,
      max_frame_bytes: Shapes.max_frame_bytes(),
      max_casts: 50_000,
      max_peers: 4
    )
    |> tap(fn
      {:ok, pid} -> Process.register(pid, __MODULE__.Listener)
      _ -> :ok
    end)
  end

  # Who may take the seat. A run (one start of a runner, `run:` in its
  # hello) turned away as outdated is not let in again: it would be told
  # the same, and each time the local runner would be replaced. A runner
  # coming back after another took its place (`rejoin:`) is let in only to
  # an empty seat, or to one its own run holds (its own stale connection).
  # The hello is the client's word, so it is checked first: a machine, and
  # perhaps a run and `rejoin`, nothing else (`Loopyard.Wire.Shapes.hello?/1`).
  defp let_in(hello, id) do
    run = hello[:run]

    cond do
      not Shapes.hello?(hello) -> {:error, :bad_hello}
      turned_away?(run) -> {:error, :turned_away}
      hello[:rejoin] == true and taken?(id) and run != seated(id) -> {:error, :taken}
      true -> {:ok, id, %{machine: id, run: run}}
    end
  end

  # Who holds the seat, recorded once a run is in and attached (its hello
  # taken), not when it authenticates: Hermetic can still refuse it after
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
    case listener() do
      nil -> false
      listener -> Hermetic.Listener.whereis(listener, id) != nil
    end
  catch
    :exit, _ -> false
  end

  @doc "Whether the local runner can reach this server through the socket."
  def listening?, do: listener() != nil

  @doc "The listener, for `Hermetic.peers/1` and `Hermetic.info/1`."
  def listener, do: Process.whereis(__MODULE__.Listener)

  # --- what a runner sends (`Hermetic.Handler`) ---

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
  # dropped here, as one no clause matched is by Hermetic.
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
      Machines.attach(machine, bridge(peer.pid), facts, procs)
    else
      # A runner from another version, as over the WebSocket: the one this
      # server started is replaced at once, and the Machines page says why.
      # A runner whose messages changed shape without the Wire version
      # moving speaks another `Loopyard.Wire.Shapes.versions/0`, and
      # Hermetic refuses it before it gets here.
      turn_away(peer.assigns[:run])
      Loopyard.LocalRunner.outdated(machine)
      Machines.turned_away(machine, wire)
      _ = Hermetic.cast(peer.pid, {:unwelcome, Wire.version()})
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
        with {:error, reason} <- Hermetic.cast(peer, term),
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
