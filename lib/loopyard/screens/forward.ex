defmodule Loopyard.Screens.Forward do
  @moduledoc """
  A machine's screen in the system's own viewer (on a Mac, Apple's Screen
  Sharing) on the machine the person sits at: port forwarding of a sort,
  over the links that are already there.

      Screen Sharing on the person's machine
        -> 127.0.0.1:PORT there (one connection, a minute)
        -> that machine's runner link (TLS, or the socket file here)
        -> this process, which splices
        -> the other machine's "screen" stream
        -> its loopback 5900

  Nothing in the clear leaves a machine, and it works through the relay
  as everything else on those links does. Loopyard draws no login: the
  viewer asks for the other machine's own, inside RFB.

  `start/4` asks the gate (`Loopyard.Screens.gate/2`: an owner, the
  machine's Screen switch, what it offers, the count) and whether the
  person's machine `at` can show a screen (`Loopyard.Screens.viewer/1`),
  then opens `{:service, "screen-viewer", id, %{}}` there
  (`LoopyardRunner.ScreenViewer`), which listens, opens the viewer and
  accepts once it connected. Only then is the screen itself opened, as
  the in-page viewer's is (`Loopyard.Screens.open/2`, with this process as
  its viewer: the same gate again, the same cap, the same log and the
  same ends), and the two streams are carried into each other.

  The asker hears `{:screen_forward, id, said}`: `:waiting` (the viewer is
  being opened), `:open`, `{:refused, reason}` or `{:ended, reason}`
  (`Loopyard.Screens.words/2`). The screen ends when either side closes,
  when the gate closes, or when a link drops.
  """
  use GenServer, restart: :temporary

  use Loopyard.StateVersion,
    version: 1,
    keys: [
      :id,
      :machine,
      :at,
      :tell,
      :viewer,
      :viewer_stream,
      :screen,
      :reader,
      :writer,
      :opened_at
    ]

  require Logger

  alias Loopyard.Deploy.Loop
  alias Loopyard.{Screens, Terminals}
  alias Tether.Stream

  @doc """
  Open machine `machine`'s screen for `viewer` in the viewer of machine
  `at`, telling `tell` how it goes. `{:ok, id}` once it is under way, or
  `{:error, reason}` at once when the gate or `at` says no.
  """
  def start(machine, viewer, at, tell \\ self()) do
    with :ok <- Screens.gate(machine, viewer),
         :ok <- Screens.viewer(at),
         true <- Screens.count(machine) < Screens.max_per_machine() || {:error, :busy} do
      id = Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)
      args = %{id: id, machine: machine, viewer: viewer, at: at, tell: tell}

      case DynamicSupervisor.start_child(Loopyard.Screens.Supervisor, {__MODULE__, args}) do
        {:ok, _pid} -> {:ok, id}
        _ -> {:error, :failed}
      end
    else
      {:error, reason} = refused ->
        Logger.info(
          "screen sharing refused on #{Terminals.machine_words(machine)} for " <>
            "#{Terminals.who_words(viewer)} at #{Terminals.machine_words(at)}: #{reason}"
        )

        refused
    end
  end

  @doc false
  def start_link(args), do: GenServer.start_link(__MODULE__, args)

  @impl true
  def init(args) do
    Process.flag(:trap_exit, true)

    {:ok,
     Map.merge(args, %{
       viewer_stream: nil,
       screen: nil,
       reader: nil,
       writer: nil,
       opened_at: nil
     }), {:continue, :wait}}
  end

  # The person's machine opens its viewer and waits for it: the stream is
  # accepted only once the viewer connected there, within the wait.
  @impl true
  def handle_continue(:wait, state) do
    say(state, :waiting)
    wait = LoopyardRunner.ScreenViewer.wait_ms() + 5_000

    case Loopyard.Ports.stream(state.at, {:service, "screen-viewer", state.id, %{}}, wait) do
      {:ok, stream} -> opened_there(%{state | viewer_stream: stream})
      {:error, reason} -> refuse(state, viewer_reason(reason))
    end
  end

  defp opened_there(state) do
    case Screens.open(state.machine, state.viewer) do
      {:ok, screen} ->
        me = self()
        stream = state.viewer_stream
        reader = spawn_link(fn -> read(stream, me) end)

        writer =
          spawn_link(fn ->
            Loop.mark()
            write(stream, me)
          end)

        say(state, :open)

        Logger.info(
          "screen sharing #{state.id} (screen #{screen}) for #{Terminals.who_words(state.viewer)} " <>
            "at #{Terminals.machine_words(state.at)}"
        )

        {:noreply,
         %{
           state
           | screen: screen,
             reader: reader,
             writer: writer,
             opened_at: System.monotonic_time(:millisecond)
         }}

      {:error, reason} ->
        Stream.reset(state.viewer_stream, :refused)
        refuse(%{state | viewer_stream: nil}, reason)
    end
  end

  # What the viewer sends, to the screen; what the screen sends, to the
  # viewer, said taken once the viewer's machine has room for it, so a
  # slow viewer holds the screen back rather than memory here.
  @doc false
  # Goes round by the module's name, so it runs the code there is now
  # after a deploy (`Loopyard.Deploy.Loop`).
  def read(stream, forward) do
    case Stream.recv(stream, Loop.wait_ms()) do
      {:error, :timeout} ->
        __MODULE__.read(stream, forward)

      {:ok, bytes} ->
        send(forward, {:up, bytes})
        __MODULE__.read(stream, forward)

      :eof ->
        send(forward, {:up_end, :closed_there})

      {:error, _} ->
        send(forward, {:up_end, :link})
    end
  end

  @doc false
  def write(stream, forward) do
    receive do
      :new_code ->
        __MODULE__.write(stream, forward)

      {:down, bytes} ->
        size = byte_size(bytes)
        sent(Loop.ask(Stream, :send, [stream, bytes, :infinity]), size, stream, forward)
    end
  end

  @doc false
  def sent(request, size, stream, forward) do
    case Loop.answer(request) do
      :waiting ->
        __MODULE__.sent(request, size, stream, forward)

      {:ok, :ok} ->
        send(forward, {:sent, size})
        write(stream, forward)

      {:ok, {:error, _}} ->
        send(forward, {:up_end, :link})
    end
  end

  @impl true
  def handle_info({:screen, id, {:data, bytes}}, %{screen: id} = state) do
    send(state.writer, {:down, bytes})
    {:noreply, state}
  end

  def handle_info({:screen, id, {:ended, reason}}, %{screen: id} = state),
    do: finish(%{state | screen: nil}, reason)

  def handle_info({:sent, n}, %{screen: id} = state) when is_binary(id) do
    Screens.taken(id, n)
    {:noreply, state}
  end

  def handle_info({:up, bytes}, %{screen: id} = state) when is_binary(id) do
    Screens.input(id, bytes)
    {:noreply, state}
  end

  def handle_info({:up_end, reason}, state), do: finish(state, reason)

  def handle_info({:EXIT, pid, _reason}, state) when pid in [state.reader, state.writer],
    do: finish(state, :link)

  def handle_info(_other, state), do: {:noreply, state}

  defp finish(state, reason) do
    say(state, {:ended, reason})
    {:stop, {:shutdown, reason}, state}
  end

  defp refuse(state, reason) do
    Logger.info(
      "screen sharing #{state.id} on #{Terminals.machine_words(state.machine)} for " <>
        "#{Terminals.who_words(state.viewer)} at #{Terminals.machine_words(state.at)} " <>
        "refused: #{inspect(reason)}"
    )

    say(state, {:refused, reason})
    {:stop, :normal, state}
  end

  @impl true
  def terminate(reason, state) do
    if state.screen, do: Screens.close(state.screen)
    if state.viewer_stream, do: Stream.reset(state.viewer_stream, :closed)

    if state.opened_at do
      why =
        case reason do
          {:shutdown, why} -> to_string(why)
          other -> inspect(other)
        end

      seconds = div(System.monotonic_time(:millisecond) - state.opened_at, 1000)

      Logger.info(
        "screen sharing #{state.id} at #{Terminals.machine_words(state.at)} ended after " <>
          "#{seconds}s: #{why}"
      )
    end

    :ok
  end

  defp say(state, said), do: send(state.tell, {:screen_forward, state.id, said})

  # Why the person's machine did not show it, in `Screens.words/2`'s.
  defp viewer_reason({:refused, :expired}), do: :viewer_expired
  defp viewer_reason({:refused, :not_opened}), do: :viewer_not_opened
  defp viewer_reason({:refused, :busy}), do: :viewer_busy
  defp viewer_reason({:refused, :not_understood}), do: :viewer_needs_update
  defp viewer_reason({:refused, _}), do: :viewer_unsupported
  defp viewer_reason(:unsupported), do: :viewer_needs_update
  defp viewer_reason(:disconnected), do: :viewer_offline
  defp viewer_reason(:timeout), do: :viewer_expired
  defp viewer_reason(_), do: :failed
end
