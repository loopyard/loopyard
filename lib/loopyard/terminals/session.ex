defmodule Loopyard.Terminals.Session do
  @moduledoc """
  One open terminal (`Loopyard.Terminals`): the stream to the machine's
  shell, and the one viewer it is shown to. It owns the stream; a reader
  takes what the shell writes and hands it here, held until the viewer
  has room; a writer types what the viewer sends, in order, so a shell
  that is not reading makes only the writer wait.
  """
  use GenServer, restart: :temporary
  require Logger

  alias Loopyard.{Machines, People, Terminals}
  alias Tether.Stream

  # Bytes shown to the viewer and not yet said to be taken, at most.
  @window 1_048_576
  # How long a viewer may be gone before the terminal ends.
  @away_ms Application.compile_env(:loopyard, :terminal_away_ms, 30_000)
  # How long the machine has to start the shell.
  @open_ms 15_000

  def start_link(args), do: GenServer.start_link(__MODULE__, args)

  @doc false
  def row(pid) do
    GenServer.call(pid, :row, 2_000)
  catch
    :exit, _ -> nil
  end

  @impl true
  def init(%{id: id, machine: machine, viewer: viewer, size: size, pid: viewer_pid}) do
    Process.flag(:trap_exit, true)
    {:ok, _} = Registry.register(Loopyard.Terminals.Registry, id, machine)

    state = %{
      id: id,
      machine: machine,
      viewer: viewer,
      viewer_pid: viewer_pid,
      watch: Process.monitor(viewer_pid),
      size: size,
      stream: nil,
      peer: nil,
      reader: nil,
      writer: nil,
      unshown: 0,
      held: nil,
      away: nil,
      opened_at: nil
    }

    {:ok, state, {:continue, :open}}
  end

  @impl true
  def handle_continue(:open, state) do
    Machines.subscribe()
    People.subscribe()

    with {:viewer, {:person, _, device}} <- {:viewer, state.viewer},
         do: Phoenix.PubSub.subscribe(Loopyard.PubSub, People.socket_id(device))

    case connect(state) do
      {:ok, peer, stream} ->
        session = self()
        reader = spawn_link(fn -> read(stream, session) end)
        writer = spawn_link(fn -> write(stream) end)
        send(state.viewer_pid, {:terminal, state.id, :opened})

        Logger.info(
          "terminal #{state.id} opened on #{Terminals.machine_words(state.machine)} " <>
            "by #{Terminals.who_words(state.viewer)}"
        )

        {:noreply,
         %{
           state
           | peer: peer,
             stream: stream,
             reader: reader,
             writer: writer,
             opened_at: System.monotonic_time(:millisecond)
         }}

      {:error, reason} ->
        Logger.info(
          "terminal refused on #{Terminals.machine_words(state.machine)} for " <>
            "#{Terminals.who_words(state.viewer)}: #{inspect(reason)}"
        )

        send(state.viewer_pid, {:terminal, state.id, {:refused, reason}})
        {:stop, :normal, state}
    end
  end

  # The machine's own link, and a shell on it.
  defp connect(state) do
    open = {:service, "shell", state.id, state.size}

    with peer when is_pid(peer) <-
           Loopyard.RunnerLink.peer(Machines.runner(state.machine)) || {:error, :offline} do
      case Stream.open(peer, open, @open_ms) do
        {:ok, stream} -> {:ok, peer, stream}
        {:error, :unsupported} -> {:error, :needs_update}
        {:error, {:refused, :not_understood}} -> {:error, :needs_update}
        {:error, {:refused, :refused}} -> {:error, :refused_here}
        {:error, {:refused, :unsupported}} -> {:error, :unsupported}
        {:error, {:refused, :busy}} -> {:error, :busy}
        {:error, :busy} -> {:error, :busy}
        {:error, :timeout} -> {:error, :timeout}
        {:error, _} -> {:error, :failed}
      end
    end
  end

  defp read(stream, session) do
    case Stream.recv(stream, :infinity) do
      {:ok, bytes} ->
        :ok = GenServer.call(session, {:out, bytes}, :infinity)
        read(stream, session)

      {:error, {:reset, {:exited, status}}} when is_integer(status) ->
        GenServer.cast(session, {:exited, status})

      :eof ->
        GenServer.cast(session, {:exited, nil})

      {:error, _} ->
        GenServer.cast(session, {:ended, :link})
    end
  end

  defp write(stream) do
    receive do
      {:in, bytes} ->
        case Stream.send(stream, bytes, :infinity) do
          :ok -> write(stream)
          {:error, _} -> :ok
        end
    end
  end

  @impl true
  def handle_call({:out, bytes}, from, state) do
    if state.away == nil and state.unshown < @window do
      send(state.viewer_pid, {:terminal, state.id, {:out, bytes}})
      {:reply, :ok, %{state | unshown: state.unshown + byte_size(bytes)}}
    else
      {:noreply, %{state | held: {from, bytes}}}
    end
  end

  def handle_call({:attach, viewer, pid}, _from, %{viewer: viewer} = state)
      when state.away != nil do
    Process.cancel_timer(state.away)

    state = %{
      state
      | viewer_pid: pid,
        watch: Process.monitor(pid),
        away: nil,
        unshown: 0
    }

    {:reply, {:ok, state.size}, release(state)}
  end

  def handle_call({:attach, _viewer, _pid}, _from, state), do: {:reply, {:error, :gone}, state}

  def handle_call(:row, _from, state) do
    {:reply,
     %{
       id: state.id,
       machine: state.machine,
       viewer: state.viewer,
       open: state.stream != nil,
       away: state.away != nil
     }, state}
  end

  @impl true
  def handle_cast({:in, pid, bytes}, %{viewer_pid: pid, writer: writer} = state)
      when is_pid(writer) do
    send(writer, {:in, bytes})
    {:noreply, state}
  end

  def handle_cast({:resize, pid, rows, cols}, %{viewer_pid: pid, peer: peer} = state)
      when is_pid(peer) do
    _ = Tether.cast(peer, {:resize, state.id, rows, cols})
    {:noreply, %{state | size: %{rows: rows, cols: cols}}}
  end

  def handle_cast({:taken, pid, n}, %{viewer_pid: pid} = state),
    do: {:noreply, release(%{state | unshown: max(state.unshown - n, 0)})}

  def handle_cast({:close, pid}, %{viewer_pid: pid} = state), do: finish(state, :closed)

  def handle_cast({:exited, status}, state) do
    send(state.viewer_pid, {:terminal, state.id, {:exited, status}})
    finish(state, {:exited, status}, false)
  end

  def handle_cast({:ended, reason}, state), do: finish(state, reason)
  def handle_cast(_other, state), do: {:noreply, state}

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{watch: ref} = state) do
    {:noreply, %{state | away: Process.send_after(self(), :away, @away_ms), watch: nil}}
  end

  def handle_info(:away, %{away: timer} = state) when timer != nil, do: finish(state, :away)

  # The gate, asked again whenever a person, a device or a machine changes.
  def handle_info({:machines, _}, state), do: recheck(state)
  def handle_info({:people, _}, state), do: recheck(state)

  def handle_info(%Phoenix.Socket.Broadcast{event: "disconnect"}, state),
    do: finish(state, :signed_out)

  def handle_info({:EXIT, pid, _reason}, state) when pid in [state.reader, state.writer],
    do: finish(state, :link)

  def handle_info(_other, state), do: {:noreply, state}

  defp recheck(state) do
    case Terminals.gate(state.machine, state.viewer) do
      :ok -> {:noreply, state}
      {:error, :unknown_machine} -> finish(state, :removed)
      {:error, reason} -> finish(state, reason)
    end
  end

  # The output held for a viewer with no room, given once there is.
  defp release(%{held: {from, bytes}} = state)
       when state.away == nil and state.unshown < @window do
    send(state.viewer_pid, {:terminal, state.id, {:out, bytes}})
    GenServer.reply(from, :ok)
    %{state | held: nil, unshown: state.unshown + byte_size(bytes)}
  end

  defp release(state), do: state

  defp finish(state, reason, tell? \\ true) do
    if tell? and state.away == nil,
      do: send(state.viewer_pid, {:terminal, state.id, {:ended, reason}})

    {:stop, {:shutdown, reason}, state}
  end

  @impl true
  def terminate(reason, state) do
    if state.stream do
      Stream.reset(state.stream, :closed)

      why =
        case reason do
          {:shutdown, {:exited, status}} -> "the shell exited (#{inspect(status)})"
          {:shutdown, why} -> to_string(why)
          other -> inspect(other)
        end

      seconds = div(System.monotonic_time(:millisecond) - state.opened_at, 1000)

      Logger.info(
        "terminal #{state.id} on #{Terminals.machine_words(state.machine)} for " <>
          "#{Terminals.who_words(state.viewer)} ended after #{seconds}s: #{why}"
      )
    end

    :ok
  end
end
