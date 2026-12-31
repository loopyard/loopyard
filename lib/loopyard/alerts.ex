defmodule Loopyard.Alerts do
  @moduledoc """
  Telling a person who is elsewhere that an agent has stopped and that they
  can get it going again. Four parts that know nothing of each other's work:

    * a **rule** for each kind (`rules/0`) says what is so now
    * the **policy** (`Loopyard.Alerts.Policy`) says who is told and when;
      every switch is there
    * the **ledger** (`Loopyard.Alerts.Ledger`) has each problem told once,
      and withdrawn when it is over
    * a **delivery** (`Loopyard.Alerts.Delivery`) carries it

  This process looks (`Loopyard.Alerts.World`) as things change, a second
  at most between two looks, and every ten seconds for what only time
  changes. What is open is kept in `alerts.json`, so a restart tells nothing
  twice and still takes back what was answered meanwhile.
  """
  use GenServer
  require Logger

  use Loopyard.StateVersion,
    version: 1,
    keys: [:ledger, :runs, :seen, :soon, :from, :sending, :saved]

  alias Loopyard.{Accounts, Agents, Machines}
  alias Loopyard.Alerts.{Ledger, Policy, Rules, World}

  @rules [
    Rules.NeedsAnswer,
    Rules.SignedOut,
    Rules.Stuck,
    Rules.LimitElsewhere,
    Rules.MachineOffline,
    Rules.DiskFull,
    Rules.Finished
  ]

  @look_ms 1_000
  @every_ms 10_000
  # A server that just started has not heard from its machines yet.
  @settle_ms 60_000

  @doc "Every kind there is, in the order they are listed to a person."
  def rules, do: @rules

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  `person` is using `agent`'s page now, the process that calls: they need no
  telling, until it ends or they are away from it (`left/0`).
  """
  def seen(person, agent) when is_binary(person) and is_binary(agent),
    do: GenServer.cast(__MODULE__, {:seen, self(), person, agent})

  @doc "The page that calls is out of sight: a phone locked, another tab in front."
  def left, do: GenServer.cast(__MODULE__, {:left, self()})

  @doc "The ids of what `person` has been told and is not over: what a phone may go on showing."
  def told(person), do: GenServer.call(__MODULE__, {:told, person})

  @impl true
  def init(opts) do
    Agents.subscribe()
    Accounts.subscribe()
    Machines.subscribe()

    settle =
      Keyword.get(opts, :settle_ms, Application.get_env(:loopyard, :alerts_settle_ms, @settle_ms))

    Process.send_after(self(), :look, settle)

    {:ok,
     %{
       ledger: load(),
       runs: %{},
       # Pages in use: page => {{person, agent}, when last, its monitor}.
       seen: %{},
       # A look is on its way: what changes meanwhile is in it.
       soon: true,
       from: Loopyard.now() + settle,
       # Deliveries going on: task ref => the ids in it.
       sending: %{},
       saved: nil
     }}
  end

  @impl true
  def handle_call({:told, person}, _from, state) do
    ids = for {_key, %{told: at, to: to, id: id}} <- state.ledger.open, at, person in to, do: id
    {:reply, ids, state}
  end

  @impl true
  def handle_cast({:seen, page, person, agent}, state) do
    ref =
      case state.seen do
        %{^page => {_, _, ref}} -> ref
        _ -> Process.monitor(page)
      end

    {:noreply, put_in(state.seen[page], {{person, agent}, Loopyard.now(), ref})}
  end

  def handle_cast({:left, page}, state), do: {:noreply, left(state, page)}

  @impl true
  def handle_info(:look, state) do
    Process.send_after(self(), :tick, @every_ms)
    {:noreply, look(%{state | soon: false})}
  end

  def handle_info(:tick, state), do: {:noreply, soon(state, 0)}

  # Sent, or not taken: then it is told again at a later look, if it still
  # stands by then.
  def handle_info({ref, result}, state) when is_map_key(state.sending, ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, sent(state, ref, result)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _why}, state) when is_map_key(state.sending, ref),
    do: {:noreply, sent(state, ref, :later)}

  # A page closed.
  def handle_info({:DOWN, _ref, :process, page, _why}, state) when is_map_key(state.seen, page),
    do: {:noreply, left(state, page)}

  def handle_info({:again, ids}, state) do
    {:noreply, save(%{state | ledger: Enum.reduce(ids, state.ledger, &Ledger.untold(&2, &1))})}
  end

  def handle_info(_changed, state), do: {:noreply, soon(state, @look_ms)}

  defp left(state, page) do
    {was, seen} = Map.pop(state.seen, page)
    with {_, _, ref} <- was, do: Process.demonitor(ref, [:flush])
    soon(%{state | seen: seen}, @look_ms)
  end

  defp soon(%{soon: true} = state, _ms), do: state

  defp soon(state, ms) do
    Process.send_after(self(), :look, ms)
    %{state | soon: true}
  end

  defp look(state) do
    world = World.now(state.runs)
    {alerts, failed} = ask(world)
    known = for agent <- world.agents, do: {agent.agent.id, World.known?(agent)}, into: %{}
    # An agent that is gone (archived) is known to need nothing.
    known? = &Map.get(known, &1, true)

    over? = fn entry ->
      entry.kind not in failed and (entry.agents == [] or Enum.any?(entry.agents, known?))
    end

    seen =
      for {_page, {who, at, _}} <- state.seen, reduce: %{} do
        seen -> Map.update(seen, who, at, &max(&1, at))
      end

    decide = &Policy.decide(&1, &2, &3, world.now, seen)

    {ledger, out} = Ledger.step(state.ledger, alerts, world.now, decide, over?)

    save(deliver(%{state | ledger: ledger, runs: world.runs}, out))
  rescue
    # Alerts are the least of what this server does: a mistake here is a
    # line in the log and another look later, never the end of the server.
    error ->
      Logger.error("alerts: " <> Exception.format(:error, error, __STACKTRACE__))
      state
  end

  # Every rule on its own: one that fails says nothing, takes nothing of its
  # own back, and leaves the others be.
  defp ask(world) do
    Enum.reduce(@rules, {[], []}, fn rule, {alerts, failed} ->
      try do
        {alerts ++ Enum.map(rule.open(world), &{rule, &1}), failed}
      rescue
        error ->
          Logger.error("alerts: #{rule.kind()}: " <> Exception.message(error))
          {alerts, [rule.kind() | failed]}
      end
    end)
  end

  defp deliver(state, []), do: state

  defp deliver(state, out) do
    delivery = Application.get_env(:loopyard, :alerts_delivery, Loopyard.Alerts.Push)
    ids = for {:send, id, _alert, _people} <- out, do: id
    task = Task.Supervisor.async_nolink(Loopyard.Alerts.Tasks, fn -> delivery.deliver(out) end)
    put_in(state.sending[task.ref], ids)
  end

  @again_ms 60_000

  defp sent(state, ref, result) do
    {ids, sending} = Map.pop(state.sending, ref)
    if result == :later and ids != [], do: Process.send_after(self(), {:again, ids}, @again_ms)
    %{state | sending: sending}
  end

  # --- on disk ---

  defp file, do: Loopyard.path("alerts.json")

  defp save(%{ledger: ledger, saved: ledger} = state), do: state

  defp save(state) do
    Loopyard.write_private!(file(), Jason.encode_to_iodata!(Ledger.dump(state.ledger)))
    %{state | saved: state.ledger}
  rescue
    # A full disk is one of the things to tell of: it must not end this.
    error in File.Error ->
      Logger.warning("alerts: not kept (#{Exception.message(error)})")
      state
  end

  defp load do
    with {:ok, text} <- File.read(file()), {:ok, map} <- Jason.decode(text) do
      Ledger.load(map)
    else
      _ -> Ledger.new()
    end
  end
end
