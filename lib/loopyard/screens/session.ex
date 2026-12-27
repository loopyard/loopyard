defmodule Loopyard.Screens.Session do
  @moduledoc """
  One open screen (`Loopyard.Screens`): the stream to the machine's screen
  sharing service, and the one viewer it is passed to. It owns the stream;
  a reader takes what the machine sends and hands it here, held until the
  viewer has room; a writer sends what the viewer sends, in order.
  """
  use GenServer, restart: :temporary

  use Loopyard.StateVersion,
    version: 1,
    keys: [
      :id,
      :machine,
      :viewer,
      :viewer_pid,
      :watch,
      :stream,
      :reader,
      :writer,
      :unpassed,
      :held,
      :opened_at
    ]

  require Logger

  alias Loopyard.Deploy.Loop
  alias Loopyard.{Machines, People, Screens, Terminals}
  alias LoopyardRunner.WireMeter
  alias Tether.Stream

  # Bytes passed to the viewer and not yet said to be taken, at most.
  @window 1_048_576

  def start_link(args), do: GenServer.start_link(__MODULE__, args)

  @doc false
  def row(pid) do
    GenServer.call(pid, :row, 2_000)
  catch
    :exit, _ -> nil
  end

  @impl true
  def init(%{id: id, machine: machine, viewer: viewer, pid: viewer_pid}) do
    Process.flag(:trap_exit, true)
    {:ok, _} = Registry.register(Loopyard.Screens.Registry, id, machine)

    state = %{
      id: id,
      machine: machine,
      viewer: viewer,
      viewer_pid: viewer_pid,
      watch: Process.monitor(viewer_pid),
      stream: nil,
      reader: nil,
      writer: nil,
      unpassed: 0,
      held: nil,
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
      {:ok, stream} ->
        # On the machine's Wire as "Screen", its bytes counted as they pass.
        WireMeter.track(stream, {:screen})
        session = self()
        reader = spawn_link(fn -> read(stream, session) end)

        writer =
          spawn_link(fn ->
            Loop.mark()
            write(stream)
          end)

        said(state.machine, "available")
        send(state.viewer_pid, {:screen, state.id, :opened})

        Logger.info(
          "screen #{state.id} opened on #{Terminals.machine_words(state.machine)} " <>
            "by #{Terminals.who_words(state.viewer)}"
        )

        {:noreply,
         %{
           state
           | stream: stream,
             reader: reader,
             writer: writer,
             opened_at: System.monotonic_time(:millisecond)
         }}

      {:error, reason} ->
        if reason == :screen_off, do: said(state.machine, "off")

        Logger.info(
          "screen refused on #{Terminals.machine_words(state.machine)} for " <>
            "#{Terminals.who_words(state.viewer)}: #{inspect(reason)}"
        )

        send(state.viewer_pid, {:screen, state.id, {:refused, reason}})
        {:stop, :normal, state}
    end
  end

  # What the machine just showed about its service, said on its page now
  # rather than at its next report.
  defp said(machine, word) do
    if Screens.service(machine) not in [word, "refused", "unsupported", nil],
      do:
        Machines.learned(machine, fn facts ->
          Map.update(facts, "services", %{"screen" => word}, &Map.put(&1, "screen", word))
        end)
  end

  # The machine's own link, and its screen on it, opened as any forwarded
  # port's stream is (`Loopyard.Ports.stream/2`). The stream names no
  # port: the machine alone knows where its service listens.
  defp connect(state) do
    case Loopyard.Ports.stream(state.machine, {:service, "screen", state.id, %{}}) do
      {:ok, stream} -> {:ok, stream}
      {:error, :disconnected} -> {:error, :offline}
      {:error, :unsupported} -> {:error, :needs_update}
      {:error, {:refused, :not_understood}} -> {:error, :needs_update}
      {:error, {:refused, :refused}} -> {:error, :refused_here}
      {:error, {:refused, :unsupported}} -> {:error, :unsupported}
      {:error, {:refused, :off}} -> {:error, :screen_off}
      {:error, {:refused, :busy}} -> {:error, :busy}
      {:error, :busy} -> {:error, :busy}
      {:error, :timeout} -> {:error, :timeout}
      {:error, _} -> {:error, :failed}
    end
  end

  @doc false
  # Goes round by the module's name, so it runs the code there is now
  # after a deploy (`Loopyard.Deploy.Loop`).
  def read(stream, session) do
    case Stream.recv(stream, Loop.wait_ms()) do
      {:error, :timeout} ->
        __MODULE__.read(stream, session)

      {:ok, bytes} ->
        WireMeter.counted(stream, :in, byte_size(bytes))
        handed(Loop.hand(session, {:out, bytes}), stream, session)

      :eof ->
        GenServer.cast(session, {:ended, :ended_there})

      {:error, _} ->
        GenServer.cast(session, {:ended, :link})
    end
  end

  @doc false
  # Held until the viewer has room.
  def handed(request, stream, session) do
    case Loop.answer(request) do
      {:ok, :ok} -> __MODULE__.read(stream, session)
      :waiting -> __MODULE__.handed(request, stream, session)
      :gone -> :ok
    end
  end

  @doc false
  def write(stream) do
    receive do
      :new_code ->
        __MODULE__.write(stream)

      {:in, bytes} ->
        WireMeter.sending(stream, true)
        size = byte_size(bytes)
        sent(Loop.ask(Stream, :send, [stream, bytes, :infinity]), size, stream)
    end
  end

  @doc false
  def sent(request, size, stream) do
    case Loop.answer(request) do
      :waiting ->
        __MODULE__.sent(request, size, stream)

      {:ok, :ok} ->
        WireMeter.sending(stream, false)
        WireMeter.counted(stream, :out, size)
        write(stream)

      {:ok, {:error, _}} ->
        WireMeter.sending(stream, false)
        :ok
    end
  end

  @impl true
  def handle_call({:out, bytes}, from, state) do
    if state.unpassed < @window do
      send(state.viewer_pid, {:screen, state.id, {:data, bytes}})
      {:reply, :ok, %{state | unpassed: state.unpassed + byte_size(bytes)}}
    else
      {:noreply, %{state | held: {from, bytes}}}
    end
  end

  def handle_call(:row, _from, state) do
    {:reply,
     %{id: state.id, machine: state.machine, viewer: state.viewer, open: state.stream != nil},
     state}
  end

  @impl true
  def handle_cast({:in, pid, bytes}, %{viewer_pid: pid, writer: writer} = state)
      when is_pid(writer) do
    send(writer, {:in, bytes})
    {:noreply, state}
  end

  def handle_cast({:taken, pid, n}, %{viewer_pid: pid} = state),
    do: {:noreply, release(%{state | unpassed: max(state.unpassed - n, 0)})}

  def handle_cast({:close, pid}, %{viewer_pid: pid} = state), do: finish(state, :closed, false)
  def handle_cast({:ended, reason}, state), do: finish(state, reason)
  def handle_cast(_other, state), do: {:noreply, state}

  @impl true
  # The viewer gone is the screen sharing session gone: no grace.
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{watch: ref} = state),
    do: finish(state, :closed, false)

  # The gate, asked again whenever a person, a device or a machine changes.
  def handle_info({:machines, _}, state), do: recheck(state)
  def handle_info({:people, _}, state), do: recheck(state)

  def handle_info(%Phoenix.Socket.Broadcast{event: "disconnect"}, state),
    do: finish(state, :signed_out)

  def handle_info({:EXIT, pid, _reason}, state) when pid in [state.reader, state.writer],
    do: finish(state, :link)

  def handle_info(_other, state), do: {:noreply, state}

  defp recheck(state) do
    case Screens.gate(state.machine, state.viewer) do
      :ok -> {:noreply, state}
      {:error, :unknown_machine} -> finish(state, :removed)
      {:error, reason} -> finish(state, reason)
    end
  end

  defp release(%{held: {from, bytes}} = state) when state.unpassed < @window do
    send(state.viewer_pid, {:screen, state.id, {:data, bytes}})
    GenServer.reply(from, :ok)
    %{state | held: nil, unpassed: state.unpassed + byte_size(bytes)}
  end

  defp release(state), do: state

  defp finish(state, reason, tell? \\ true) do
    if tell?, do: send(state.viewer_pid, {:screen, state.id, {:ended, reason}})
    {:stop, {:shutdown, reason}, state}
  end

  @impl true
  def terminate(reason, state) do
    if state.stream do
      WireMeter.untrack(state.stream)
      Stream.reset(state.stream, :closed)

      why =
        case reason do
          {:shutdown, why} -> to_string(why)
          other -> inspect(other)
        end

      seconds = div(System.monotonic_time(:millisecond) - state.opened_at, 1000)

      Logger.info(
        "screen #{state.id} on #{Terminals.machine_words(state.machine)} for " <>
          "#{Terminals.who_words(state.viewer)} ended after #{seconds}s: #{why}"
      )
    end

    :ok
  end
end
