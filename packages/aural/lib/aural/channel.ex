defmodule Aural.Channel do
  @moduledoc """
  The one sound, and who is listening to it.

  Idle until someone listens. Then every quarter second it makes a quarter
  second of sound and sends the same bytes to every listener as
  `{:aural, pcm}`. It goes by the clock, not by counting ticks, so a late
  tick is made up and the sound neither runs ahead nor falls behind. A new
  listener is handed the last ten seconds at once: Safari will not start on
  less, since sound that only ever arrives as fast as it plays looks to it
  like a connection that cannot keep up. When the last listener goes it
  stops.

  How busy things are comes from the host: `config :aural, level: {m, f, a}`,
  a function that answers 0.0 to 1.0, asked every two seconds. One that
  raises, or none at all, is 0.0.
  """
  use GenServer

  alias Aural.Synth

  @tick 250
  @samples div(Synth.rate() * @tick, 1000)
  @kept 40

  @doc false
  # Its state's shape, for new code taken as the host runs: raised when the
  # keys change.
  def __state_version__,
    do: %{version: 1, keys: [:listeners, :synth, :recent, :since, :made, :level]}

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Listen from the calling process. Returns the sound so far to start on."
  def listen, do: GenServer.call(__MODULE__, :listen)

  @doc "How many are listening now."
  def listeners, do: GenServer.call(__MODULE__, :listeners)

  @impl true
  def init(nil),
    do: {:ok, %{listeners: %{}, synth: Synth.new(), recent: [], since: nil, made: 0, level: 0.0}}

  @impl true
  def handle_call(:listen, {pid, _tag}, state) do
    state = if state.listeners == %{}, do: start(state), else: state
    state = put_in(state.listeners[pid], Process.monitor(pid))
    {:reply, IO.iodata_to_binary(Enum.reverse(state.recent)), state}
  end

  def handle_call(:listeners, _from, state), do: {:reply, map_size(state.listeners), state}

  @impl true
  def handle_info(:tick, %{listeners: listeners} = state) when listeners == %{},
    do: {:noreply, state}

  def handle_info(:tick, state) do
    Process.send_after(self(), :tick, @tick)
    due = div(now() - state.since, @tick) - state.made
    state = if rem(state.made, 8) == 0, do: %{state | level: level()}, else: state
    {:noreply, Enum.reduce(1..due//1, state, fn _, state -> make(state, true) end)}
  end

  def handle_info({:DOWN, _ref, :process, pid, _reason}, state),
    do: {:noreply, %{state | listeners: Map.delete(state.listeners, pid)}}

  def handle_info(_other, state), do: {:noreply, state}

  # From silence: ten seconds made at once for the first listener to start on.
  defp start(state) do
    Process.send_after(self(), :tick, @tick)
    state = %{state | recent: [], since: now(), made: 0, level: level()}
    Enum.reduce(1..@kept, state, fn _, state -> make(state, false) end) |> Map.put(:made, 0)
  end

  defp make(state, send?) do
    {pcm, synth} = Synth.chunk(state.synth, @samples, state.level)
    if send?, do: Enum.each(state.listeners, fn {pid, _ref} -> send(pid, {:aural, pcm}) end)
    %{state | synth: synth, recent: Enum.take([pcm | state.recent], @kept), made: state.made + 1}
  end

  defp level do
    case Application.get_env(:aural, :level) do
      {m, f, a} -> apply(m, f, a) * 1.0
      _ -> 0.0
    end
  rescue
    _ -> 0.0
  catch
    _, _ -> 0.0
  end

  defp now, do: System.monotonic_time(:millisecond)
end
