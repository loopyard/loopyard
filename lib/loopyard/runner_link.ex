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

  alias Loopyard.{Agents, Machines}

  @max_frame 67_108_864

  Loopyard.Wire.Contract.routes(:server, &Loopyard.RunnerLink.arrived/2)

  @doc "Where the socket is."
  def path, do: Loopyard.path(["link", "runner.sock"])

  def child_spec(_opts),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, []}, type: :supervisor}

  def start_link do
    machine = Machines.local()
    dir = Path.dirname(path())
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)

    Hermetic.Listener.start_link(
      transport: :local,
      path: path(),
      contracts: [Loopyard.Wire.Contract],
      router: __MODULE__,
      secret: File.read!(Machines.local_token_file()),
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

  @doc "The listener, for `Hermetic.peers/1` and `Hermetic.info/1`."
  def listener, do: Process.whereis(__MODULE__.Listener)

  @doc false
  def arrived({:hello, _name, _wire, procs, facts}, peer) do
    # The machine sends to its runner through a process of its own, which
    # goes when the connection does: then the machine is detached.
    Machines.attach(peer.assigns.machine, bridge(peer.pid), facts, procs)
  end

  def arrived(term, peer), do: deliver(peer.assigns.machine, term)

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
