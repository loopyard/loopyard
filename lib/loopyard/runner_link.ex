defmodule Loopyard.RunnerLink do
  @moduledoc """
  The runner on this machine, linked through a Unix socket with Hermetic
  (`Loopyard.Wire.Contract`), instead of the WebSocket remote runners use.

  The socket file is in a folder of the home only its owner can open, so
  the operating system is what keeps other users out; the runner also
  proves it holds this machine's join token (Hermetic's `secret:`) without
  sending it. Nothing is encrypted: nothing leaves the machine.

  What arrives is the same `Loopyard.Wire` term the WebSocket carries, and
  goes to the same place (`deliver/2`). Only the local machine is reached
  this way; a runner elsewhere still dials `/runner/websocket`.
  """
  use Hermetic.Router, contract: Loopyard.Wire.Contract, role: :server
  require Loopyard.Wire.Contract
  require Logger

  alias Loopyard.{Agents, Machines, Wire}

  # Room for the largest line (`Loopyard.Wire.Contract`) and its envelope.
  @max_frame 100_663_296
  # The system caps a socket file's whole path at about a hundred bytes.
  @socket_path_limit 103

  Loopyard.Wire.Contract.routes(:server, &Loopyard.RunnerLink.arrived/2)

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
      contract: Loopyard.Wire.Contract,
      router: __MODULE__,
      secret: Machines.local_token(),
      authenticate: fn %{machine: _name} -> {:ok, machine.id, %{machine: machine.id}} end,
      max_frame: @max_frame,
      max_casts: 50_000,
      max_peers: 4
    )
    |> tap(fn
      {:ok, pid} -> Process.register(pid, __MODULE__.Listener)
      _ -> :ok
    end)
  end

  @doc "Whether the local runner can reach this server through the socket."
  def listening?, do: listener() != nil

  @doc "The listener, for `Hermetic.peers/1` and `Hermetic.info/1`."
  def listener, do: Process.whereis(__MODULE__.Listener)

  # What a runner must be able to send for its agents to work. A runner
  # built from another Loopyard can share the hello and not these (Hermetic
  # shares only messages both sides describe alike): it would show online
  # and never be heard.
  @needed ~w(started start_failed output taken exited gone)

  @doc false
  # Casts from one connection arrive one at a time in one process, made
  # for that connection, so whether it said hello is kept there.
  def arrived({:hello, _name, wire, procs, facts}, peer) do
    machine = peer.assigns.machine

    if wire == Wire.version() and speaks?(peer.pid) do
      Process.put(:loopyard_attached, true)
      # The machine sends to its runner through a process of its own, which
      # goes when the connection does: then the machine is detached.
      Machines.attach(machine, bridge(peer.pid), facts, procs)
    else
      # A runner from another version, as over the WebSocket: the one this
      # server started is replaced at once, and the Machines page says why.
      Loopyard.LocalRunner.outdated(machine)
      Machines.turned_away(machine, wire)
      _ = Hermetic.cast(peer.pid, {:unwelcome, Wire.version()})
      close(peer.pid)
    end
  end

  # Nothing is acted on from a runner that has not said hello.
  def arrived(term, peer) do
    if Process.get(:loopyard_attached), do: deliver(peer.assigns.machine, term)
    :ok
  end

  defp speaks?(peer) do
    case Hermetic.info(peer) do
      %{shared: :all} -> true
      %{shared: shared} when is_list(shared) -> Enum.all?(@needed, &(&1 in names(shared)))
      _ -> false
    end
  catch
    :exit, _ -> false
  end

  defp names(shared), do: Enum.map(shared, &to_string/1)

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
