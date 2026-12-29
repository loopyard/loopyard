defmodule Loopyard.Moves.Turns do
  @moduledoc """
  Whose turn it is: at most two moves at once (`:move_turns`) on any one
  machine, sending or receiving. The rest wait in the order they asked.

  They wait before their agent is stopped, so an agent goes on working for
  as long as others are carried, and the links keep room for everything
  else that goes over them (each move has a stream open on both).

  A turn belongs to the process that asked and ends with it. Nothing is
  kept: after a restart a move that was being carried has its turn back at
  once (`hold/1`), and one that waited asks again.
  """
  use GenServer
  use Loopyard.StateVersion, version: 1, keys: [:turns]

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  Ask for a turn on `machines`: `:go`, or `:wait` until `:move_turn` is
  sent to this process, which then has it. Asked again, it keeps its place.
  """
  def ask(machines), do: GenServer.call(__MODULE__, {:ask, machines})

  @doc """
  The same for one that has asked before and waits: `:wait` too when nobody
  is there to ask just now. Asked every `again_ms/0`.
  """
  def asked(machines) do
    ask(machines)
  catch
    :exit, _ -> :wait
  end

  @doc "How often one that waits asks again, in ms."
  def again_ms, do: Application.get_env(:loopyard, :move_turn_again_ms, 60_000)

  @doc "Have a turn whatever others have: this move is on its way already."
  def hold(machines), do: GenServer.cast(__MODULE__, {:hold, self(), machines})

  @doc "The turn is over, or not wanted any more."
  def done, do: GenServer.cast(__MODULE__, {:done, self()})

  @impl true
  def init(nil), do: {:ok, %{turns: []}}

  @impl true
  def handle_call({:ask, machines}, {pid, _}, state) do
    known? = Enum.any?(state.turns, &(&1.pid == pid))
    state = if known?, do: state, else: add(state, pid, machines, false)
    state = granted(state, pid)
    has? = Enum.any?(state.turns, &(&1.pid == pid and &1.has?))
    {:reply, if(has?, do: :go, else: :wait), state}
  end

  @impl true
  def handle_cast({:hold, pid, machines}, state),
    do: {:noreply, state |> without(pid) |> add(pid, machines, true)}

  def handle_cast({:done, pid}, state), do: {:noreply, state |> without(pid) |> granted()}

  @impl true
  def handle_info({:DOWN, _ref, :process, pid, _why}, state),
    do: {:noreply, state |> without(pid) |> granted()}

  def handle_info(_other, state), do: {:noreply, state}

  defp add(state, pid, machines, has?) do
    turn = %{pid: pid, ref: Process.monitor(pid), machines: machines, has?: has?}
    %{state | turns: state.turns ++ [turn]}
  end

  defp without(state, pid) do
    {gone, turns} = Enum.split_with(state.turns, &(&1.pid == pid))
    for turn <- gone, do: Process.demonitor(turn.ref, [:flush])
    %{state | turns: turns}
  end

  # In the order they asked. Where one waits for a machine, nobody after it
  # is given that machine, so none waits for ever. `asks` hears by its answer.
  defp granted(state, asks \\ nil) do
    busy = for %{has?: true} = turn <- state.turns, machine <- turn.machines, do: machine
    most = Application.get_env(:loopyard, :move_turns, 2)

    {turns, _} =
      Enum.map_reduce(state.turns, Enum.frequencies(busy), fn
        %{has?: true} = turn, busy ->
          {turn, busy}

        turn, busy ->
          if Enum.all?(turn.machines, &(Map.get(busy, &1, 0) < most)) do
            if turn.pid != asks, do: send(turn.pid, :move_turn)

            {%{turn | has?: true},
             Enum.reduce(turn.machines, busy, &Map.update(&2, &1, 1, fn n -> n + 1 end))}
          else
            {turn, Enum.reduce(turn.machines, busy, &Map.put(&2, &1, most))}
          end
      end)

    %{state | turns: turns}
  end
end
