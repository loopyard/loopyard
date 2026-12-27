defmodule Loopyard.Updates do
  @moduledoc """
  Brings every machine up to date in an orderly way while work goes on:
  one pass over the machines (`Loopyard.Pass`), one machine at a time,
  each taken through three steps (`Loopyard.Updates.Machine`): its agents
  come to a stopping place (drain), it takes what waits for it and shows
  it works (switch), its agents carry on (pick up).

  Only an agent whose own process has to start again is drained
  (`Loopyard.Updates.Machine.plan/1`): its coding agent has a newer
  version, or no keeper would carry it through the switch. The rest of the
  machine's agents go on, whatever began the pass.

    * **By hand**: Update all machines (`update_all/2`), or one
      (`update/3`). The page says first whom it stops, and what they have
      running; those working are asked for a note and stopped.
    * **By itself**: a machine that has been behind for longer than
      `:update_after_ms` (a day), or was away when a person updated all
      machines, is taken at the next moment none of the agents it would
      stop is mid-turn, and not while one has a sub-agent or a background
      command going, for up to `:update_work_ms` (half an hour). Never
      mid-turn without the hand.
    * **After a deploy** (the roll): this server's runner code (a bundle,
      or a program) goes out in the same order, by itself, with nobody
      drained: each machine takes it when nothing there would be cut
      (its keepers hold every process), and must show it works (attached
      on it, every agent picked up again) before the next is offered it.
      A machine is offered this server's runner code only once its turn
      has come (`may_take?/1`, asked by `Loopyard.KernelLink`,
      `Loopyard.Machines` and `Loopyard.LocalRunner`), so a bad bundle
      meets one machine, not all of them.

  This server's own machine goes first, then the others as they joined.
  A machine that is not linked is passed over and catches up when it
  links. One that goes back, or does not show the new software works,
  stops the pass: those already moved stay, the rest are not drained at
  all, and the Machines page says where it stopped and why
  (`LoopyardWeb.UpdateLine`). Whatever happens to a machine, its agents
  are picked up again: none is left held.

  Coding agent versions are still taken by each machine by itself when
  nothing would be cut (`Loopyard.Harnesses`); the hand pass is for what
  that leaves behind.

  The pass, and since when each machine has been behind, are kept on disk
  (`updates.json`), so a server started again mid-pass goes on with the
  same machine at the same step: what it had asked of that machine is
  asked once more (each step is safe to ask twice). What every pass did is
  kept beside it (`Loopyard.Updates.History`, `updates-history.json`), and
  each step is a line in the server's log.
  """
  use GenServer

  use Loopyard.StateVersion,
    version: 1,
    keys: [
      :steps,
      :file,
      :topic,
      :tick_ms,
      :pass,
      :since,
      :stopped_at,
      :looks,
      :again,
      :grace,
      :key,
      :cleared,
      :roll_stopped,
      :live,
      :started,
      :name,
      :roll?,
      :timer,
      :told,
      :history_file,
      :history,
      :owed,
      :held_off,
      :long,
      :unheard
    ]

  require Logger

  alias Loopyard.Pass
  alias Loopyard.Updates.History

  @topic "updates"

  def start_link(opts \\ []),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  def subscribe, do: Loopyard.subscribe(@topic)

  @doc """
  Bring every machine up to date, one at a time: `:ok`, or `:going` when a
  pass already is. `who`: the name of the person who pressed it.
  """
  def update_all(server \\ __MODULE__, who \\ nil),
    do: GenServer.call(server, {:start, :all, who})

  @doc "Bring machine `id` up to date: `:ok`, or `:going` when a pass already is."
  def update(id), do: update(__MODULE__, id)
  def update(server, id, who \\ nil), do: GenServer.call(server, {:start, [id], who})

  @doc "The last `n` passes that did something on machine `id`, newest first (`Loopyard.Updates.History.of/3`)."
  def history(server \\ __MODULE__, id, n) do
    GenServer.call(server, {:history, id, n})
  catch
    :exit, _ -> []
  end

  @doc "How long a machine may be behind before it is taken by itself, and its owner told, in seconds."
  def day_s, do: div(env(:update_after_ms, 86_400_000), 1000)

  @gate {__MODULE__, :cleared}

  @doc """
  Whether machine `id` may be offered this server's runner code now: its
  turn in a pass has come (or passed) since this server last changed what
  it offers. Asked wherever a bundle or a program is offered. Where the
  roll is off (`config :loopyard, update_roll: false`, as tests that are
  not about it have it), always.
  """
  def may_take?(server \\ __MODULE__, id) do
    if server != __MODULE__ or Application.get_env(:loopyard, :update_roll, true) do
      case :persistent_term.get({@gate, server}, nil) do
        {_key, %MapSet{} = cleared} -> MapSet.member?(cleared, id)
        _ -> false
      end
    else
      true
    end
  end

  @doc """
  Stop now: the machine being drained does not wait for its agents' turns
  to finish by themselves any longer. They are interrupted, asked for
  their notes and stopped, as when their time runs out.
  """
  def stop_now(server \\ __MODULE__), do: GenServer.call(server, :stop_now)

  @doc """
  Where things stand: `%{pass:, machines:}`. `pass` is the `Loopyard.Pass`
  going on or last finished (or nil); `machines` is, by id, `%{look:,
  since:, draining:, finishing:, plan:, waits:}`: how it stands
  (`Loopyard.Updates.Machine.look/1`), since when it has been behind (unix
  seconds, or nil), how many of its agents are coming to a stopping place,
  how many of those are still being let finish their turn, and, of one
  that is behind, whom an update would stop
  (`Loopyard.Updates.Machine.plan/1`) and what it waits on: nil, `{:after,
  name}` (its turn, after that machine), `{:stopped, name}` (the update
  stopped there), or as `Loopyard.Updates.Machine.waits_on/1` says.
  """
  def view(server \\ __MODULE__) do
    GenServer.call(server, :view)
  catch
    :exit, _ -> %{pass: nil, machines: %{}}
  end

  @doc "Look at everything again now (tests)."
  def look(server \\ __MODULE__), do: GenServer.call(server, :look, 30_000)

  # --- server ---

  @impl true
  def init(opts) do
    Loopyard.Machines.subscribe()
    Loopyard.AgentVersions.subscribe()

    state = %{
      steps: Keyword.get(opts, :steps, Loopyard.Updates.Machine),
      file: Keyword.get(opts, :file, Loopyard.path("updates.json")),
      topic: Keyword.get(opts, :topic, @topic),
      # What every pass did (`History`), newest first, in a file of its own.
      history_file:
        Keyword.get_lazy(opts, :history_file, fn ->
          Path.rootname(Keyword.get(opts, :file, Loopyard.path("updates.json"))) <>
            "-history.json"
        end),
      history: [],
      # Machines that were away when a person updated all of them: taken by
      # themselves once linked, without waiting a day.
      owed: MapSet.new(),
      # Since when an update by itself has waited for work that goes on in
      # the background: machine => unix seconds.
      held_off: %{},
      # The machines said to have been behind for a day: machine => since.
      long: %{},
      # The machine being drained has not been asked yet: it has not said
      # what it runs.
      unheard: false,
      tick_ms: Keyword.get(opts, :tick_ms, env(:update_tick_ms, 15_000)),
      pass: nil,
      # Since when each machine has been behind: id => unix seconds.
      since: %{},
      # When a pass that began by itself last stopped: none begins by
      # itself again for a while after.
      stopped_at: nil,
      looks: %{},
      # What was asked of the machine being moved is asked once more after
      # a start: this server may have stopped before it was done.
      again: true,
      # After Try again, what the machine says of having gone back is from
      # before, until it has tried: not taken as a failure until then
      # (unix seconds).
      grace: nil,
      # What this server offers its machines' runners (`steps.offer_key/0`),
      # and the machines whose turn to take it has come. Kept on disk: a
      # server started again on the same build holds nobody back twice.
      key: nil,
      cleared: MapSet.new(),
      # Where the roll of this offer stopped (a machine's id), or nil: it
      # does not begin again by itself while that machine is still behind.
      roll_stopped: nil,
      # The agents running on the machine whose runner stops for the
      # switch, as it was told to: looked for again after.
      live: %{},
      started: now(),
      name: Keyword.get(opts, :name, __MODULE__),
      # Whether this server's runner code is rolled out in turns at all.
      # (nil: as `config :loopyard, update_roll:` says now.)
      roll?: Keyword.get(opts, :roll?),
      timer: nil,
      told: nil
    }

    state = state |> read() |> offered()
    # Agents held by a pass that is no more carry on.
    state.steps.release(state.pass && Pass.going?(state.pass) && state.pass.at)
    {:ok, schedule(state, Keyword.get(opts, :first_ms, 1_000))}
  end

  @impl true
  def handle_call({:history, id, n}, _from, state),
    do: {:reply, History.of(state.history, id, n), state}

  def handle_call({:start, which, who}, _from, state) do
    # As things are now: a pass whose machine is gone is over.
    state = advance(state)

    cond do
      state.pass && Pass.going?(state.pass) ->
        {:reply, :going, state}

      true ->
        order = if which == :all, do: state.steps.order(), else: which
        {:reply, :ok, advance(begin(state, order, :hand, who))}
    end
  end

  # As things are now, not as of the last look: a page asks as it loads.
  def handle_call(:view, _from, state) do
    state = looked(state)
    {:reply, shown(state), state}
  end

  def handle_call(:look, _from, state), do: {:reply, :ok, advance(state)}

  def handle_call(
        :stop_now,
        _from,
        %{pass: %Pass{state: :going, at: id, step: :draining}} = state
      )
      when is_binary(id) do
    state.steps.hurry(id)
    {:reply, :ok, soon(state)}
  end

  def handle_call(:stop_now, _from, state), do: {:reply, :ok, state}

  @impl true
  def handle_info(:tick, state), do: {:noreply, advance(%{state | timer: nil})}

  # Every few seconds from every machine: the tick is enough.
  def handle_info({:machines, :vitals}, state), do: {:noreply, state}
  def handle_info({:machines, _}, state), do: {:noreply, soon(state)}
  def handle_info({:fleet, _kind}, state), do: {:noreply, soon(state)}
  def handle_info(_other, state), do: {:noreply, state}

  # Looked at again in a moment: changes that arrive together are read once.
  defp soon(state), do: schedule(state, 200)

  defp schedule(state, ms) do
    if state.timer, do: Process.cancel_timer(state.timer)
    %{state | timer: Process.send_after(self(), :tick, ms)}
  end

  # --- one look ---

  defp advance(state) do
    before = state.pass
    said = state.history

    # A step that fails is said and tried at the next look: the pass is
    # never lost to it, and nothing else is started again for it.
    state =
      try do
        state |> looked() |> long_behind() |> catch_up() |> step() |> by_itself()
      rescue
        error ->
          Logger.error(
            "updates: a look failed: " <> Exception.format(:error, error, __STACKTRACE__)
          )

          state
      catch
        kind, reason ->
          Logger.error("updates: a look failed: #{inspect({kind, reason})}")
          state
      end

    if state.pass != before, do: write(state)
    if state.history != said, do: write_history(state)
    state = tell(state)

    schedule(
      %{state | again: false},
      cond do
        state.pass && Pass.going?(state.pass) -> min(state.tick_ms, 1_000)
        roll_pending?(state) -> min(state.tick_ms, 2_000)
        true -> state.tick_ms
      end
    )
  end

  # What this server offers now: another offer than the one the machines
  # were cleared for (a deploy) holds every machine back again, until its
  # turn.
  defp offered(state) do
    key = state.steps.offer_key()

    state =
      if key == state.key,
        do: state,
        else: write(%{state | key: key, cleared: MapSet.new(), roll_stopped: nil})

    gate(state)
  end

  defp gate(state) do
    if :persistent_term.get({@gate, state.name}, nil) != {state.key, state.cleared},
      do: :persistent_term.put({@gate, state.name}, {state.key, state.cleared})

    state
  end

  # Its turn has come: from now on it is offered what this server has.
  defp clear(state, id) do
    if MapSet.member?(state.cleared, id),
      do: state,
      else: gate(write(%{state | cleared: MapSet.put(state.cleared, id)}))
  end

  # How each machine stands now, and since when it has been behind.
  defp looked(state) do
    state = offered(state)
    ids = state.steps.order()
    looks = for id <- ids, look = state.steps.look(id), into: %{}, do: {id, look}
    now = now()

    since =
      for {id, look} <- looks, into: %{} do
        cond do
          # Not linked: what was known of it stays.
          not look.attached -> {id, state.since[id]}
          look.behind == [] -> {id, nil}
          true -> {id, state.since[id] || now}
        end
      end

    since = Map.reject(since, fn {_, at} -> is_nil(at) end)
    # Up to date by another way: nothing is owed to it any more.
    owed = MapSet.reject(state.owed, &match?(%{attached: true, behind: []}, looks[&1]))

    state =
      if since != state.since or owed != state.owed,
        do: write(%{state | since: since, owed: owed}),
        else: state

    pass = state.pass && Pass.only(state.pass, ids)
    %{state | looks: looks, pass: pass}
  end

  # Another pass begins, with what is asked of nobody yet.
  defp begin(state, order, by, who \\ nil) do
    names = Enum.map(order, fn id -> state.steps.name(id) end)

    %{state | pass: Pass.new(order, by: by, now: now()), again: false, unheard: false}
    |> noted(History.begin(state.history, by, who, names, now()))
  end

  # What was done, kept, and in the log: a line for each step.
  defp noted(state, {history, lines}) do
    for line <- lines, do: Logger.info("updates: " <> line)
    %{state | history: history}
  end

  # Said once for as long as a machine stays behind: Home and the Machines
  # page say it from then on (`LoopyardWeb.UpdateLine.long/3`).
  defp long_behind(state) do
    now = now()

    # One that is not linked is said once it is, with what it is behind on.
    long =
      Map.filter(state.since, fn {id, at} ->
        now - at >= day_s() and
          (state.long[id] == at or match?(%{attached: true}, state.looks[id]))
      end)

    for {id, at} <- long, state.long[id] != at do
      behind = Enum.join(state.looks[id].behind, ", ")
      Logger.info("updates: #{state.steps.name(id)} has been behind for a day: #{behind}")
    end

    if long == state.long, do: state, else: write(%{state | long: long})
  end

  # A machine passed over as away that is linked now takes its turn (its
  # attaching may have been said before this server was listening). In a
  # pass a person began that is over, it is `owed` instead: what they were
  # shown before pressing did not have it.
  defp catch_up(%{pass: %Pass{state: :done, by: by}} = state) when by != :roll, do: state

  defp catch_up(%{pass: %Pass{state: was} = pass} = state) do
    pass =
      Enum.reduce(pass.passed, pass, fn
        {id, "away"}, pass ->
          if match?(%{attached: true}, state.looks[id]), do: Pass.attached(pass, id), else: pass

        _, pass ->
          pass
      end)

    if was == :done and Pass.going?(pass),
      do: %{state | pass: pass, history: History.reopen(state.history)},
      else: %{state | pass: pass}
  end

  defp catch_up(state), do: state

  # The roll is only about this server's runner code: a machine behind on
  # a coding agent's version alone is not its to take.
  defp status(%{pass: %Pass{by: :roll}} = state, id) do
    case state.looks[id] do
      %{attached: true, software: nil} -> :current
      %{attached: true} -> :behind
      _ -> :away
    end
  end

  defp status(state, id) do
    case state.looks[id] do
      %{attached: true, behind: []} -> :current
      %{attached: true} -> :behind
      _ -> :away
    end
  end

  # The pass, moved along as far as it goes now.
  defp step(%{pass: %Pass{state: :going, at: nil} = pass} = state) do
    case Pass.next(pass, &status(state, &1), now()) do
      {pass, {:drain, id}} -> drain(%{state | pass: pass}, id)
      {pass, :done} -> ended(%{state | pass: pass})
    end
  end

  defp step(%{pass: %Pass{state: :going, at: id, step: :draining} = pass} = state) do
    steps = state.steps

    cond do
      state.again or state.unheard ->
        drain(state, id)

      # Its link dropped before it was asked to switch: nothing was asked
      # of the machine, so nothing failed. Its agents carry on once it is
      # back, and it catches up then.
      status(state, id) == :away ->
        steps.pick_up(id)
        step(passed_over(state, id, "away"))

      steps.drained?(id) or late?(pass, :update_drain_wait_ms, drain_wait_ms()) ->
        result = if steps.drained?(id), do: "done", else: "not all settled in time"

        state =
          state
          |> noted(History.close(state.history, result, now(), steps.settled(id)))
          |> begin_step(id, "switch")
          |> switch(id)

        step(%{state | pass: Pass.switching(pass, id, now())})

      true ->
        state
    end
  end

  defp step(%{pass: %Pass{state: :going, at: id, step: :switching} = pass} = state) do
    steps = state.steps
    state = if state.again, do: switch(%{state | again: false}, id), else: state

    proof =
      case proof(state, id) do
        {:failed, _} = failed ->
          if state.grace && now() < state.grace, do: :waiting, else: failed

        other ->
          other
      end

    case proof do
      # Given its turn in the roll, it says it waits for its agents (one
      # started a process no keeper holds since it was looked at): let go
      # of, to take it by itself when nothing would be cut.
      :waiting when pass.by == :roll ->
        if steps.waits?(id),
          do: step(passed_over(state, id, "waiting")),
          else: waiting(state, id)

      other ->
        # It has what it is to take, and waits for its agents: those to be
        # stopped have been, so it is told to switch.
        if other == :waiting and steps.waits?(id), do: steps.switch(id, :itself)
        proved(state, id, other)
    end
  end

  defp step(%{pass: %Pass{state: :going, at: id, step: :picking_up} = pass} = state) do
    steps = state.steps
    if state.again, do: steps.pick_up(id)

    if steps.picked_up?(id) or late?(pass, :update_pick_up_ms, 300_000) do
      result = if steps.picked_up?(id), do: "done", else: "not all came back in time"
      pass = Pass.picked_up(pass, id)
      state = noted(%{state | pass: pass}, History.close(state.history, result, now()))
      if Pass.going?(pass), do: step(looked(state)), else: ended(state)
    else
      state
    end
  end

  defp step(state), do: state

  defp proof(%{pass: %Pass{by: :roll}} = state, id), do: state.steps.rolled(id, state.live[id])

  # Its runner stopped for this: the agents that ran on have to be there.
  defp proof(state, id) do
    with :proven <- state.steps.proof(id), %{} = live <- state.live[id] do
      state.steps.rolled(id, live)
    else
      nil -> :proven
      other -> other
    end
  end

  defp proved(%{pass: pass} = state, id, proof) do
    steps = state.steps

    case proof do
      :proven ->
        steps.pick_up(id)
        state = begin_step(state, id, "pick_up")
        step(%{state | pass: Pass.proved(pass, id, now())})

      {:failed, why} ->
        Logger.warning("updates: the pass stops at #{steps.name(id)}: #{why}")
        steps.pick_up(id)

        state =
          state
          |> noted(History.close(state.history, "failed", now()))
          |> begin_step(id, "pick_up")

        step(%{state | pass: Pass.failing(pass, id, why, now())})

      :waiting ->
        waiting(state, id)
    end
  end

  defp waiting(%{pass: pass} = state, id) do
    steps = state.steps

    if late?(pass, :update_switch_ms, 600_000) do
      why = "#{steps.name(id)} did not come back on what it was given in time."
      Logger.warning("updates: the pass stops: #{why}")
      steps.pick_up(id)

      state =
        state |> noted(History.close(state.history, "failed", now())) |> begin_step(id, "pick_up")

      step(%{state | pass: Pass.failing(pass, id, why, now())})
    else
      state
    end
  end

  # The machine's turn: from here on it is offered what this server has
  # (`may_take?/1`), and is told to take it.
  defp switch(state, id) do
    state = clear(state, id)

    live =
      if state.pass.by == :roll or match?(%{software: %{}}, state.looks[id]),
        do: state.steps.live(id)

    state = %{state | live: Map.put(state.live, id, live)}

    case state.steps.switch(id, state.pass.by) do
      :retried -> %{state | grace: now() + div(env(:update_retry_grace_ms, 20_000), 1000)}
      _ -> %{state | grace: nil}
    end
  end

  defp drain(%{pass: pass} = state, id) do
    mode =
      case pass.by do
        :itself -> :quiet
        :roll -> :roll
        _ -> :hand
      end

    late? = late?(pass, :update_heard_ms, 15_000)

    cond do
      # It linked a moment ago, and has not said which processes its
      # keepers hold: whom it would stop is not known yet.
      mode != :roll and not late? and not state.steps.heard?(id) ->
        %{state | unheard: true}

      mode == :quiet and holds_off?(state, id) ->
        step(passed_over(state, id, "work"))

      true ->
        state = begin_step(%{state | unheard: false, again: false}, id, "drain")

        case state.steps.drain(id, mode) do
          # With nothing to wait for, it switches in the same look.
          :ok ->
            step(state)

          {:pass_over, why} ->
            # Nothing is asked of it; whatever was already held carries on.
            state.steps.pick_up(id)
            step(passed_over(state, id, why))
        end
    end
  end

  defp passed_over(state, id, why) do
    noted(
      %{state | pass: Pass.pass_over(state.pass, id, why), again: false, unheard: false},
      History.skip(state.history, id, why, now(), %{"name" => state.steps.name(id)})
    )
  end

  # A step begins on machine `id`, with what it is for, and, of a drain,
  # whom it stops and whom it does not.
  defp begin_step(state, id, step) do
    behind = (state.looks[id] || %{behind: []}).behind

    # Its agents drained, a machine may be behind on nothing any more: the
    # version was there, and only they were on the old one. It takes what
    # it was behind on as the drain began, or a newer one of the same.
    takes =
      if step == "switch",
        do: Enum.uniq_by(behind ++ History.behind(state.history, id), &without_version/1),
        else: behind

    facts = %{
      "name" => state.steps.name(id),
      "behind" => behind,
      "to" => if(step == "switch" && takes != [], do: Enum.join(takes, ", ")),
      "agents" => if(step == "drain", do: agents(state.steps.plan(id)), else: [])
    }

    noted(state, History.step(state.history, id, step, now(), facts))
  end

  # "Claude Code 2.1.357" is another "Claude Code 2.1.346".
  defp without_version(piece), do: String.replace(piece, ~r/ \S+$/, "")

  defp agents(plan) do
    for {stopped, list} <- [{true, plan.stops}, {false, plan.stays}], agent <- list do
      %{"id" => agent.id, "name" => agent.name, "stopped" => stopped, "why" => agent.why}
    end
  end

  # An update by itself leaves work that goes on in the background to end,
  # for up to `:update_work_ms` since it first waited for it.
  defp holds_off?(state, id) do
    case state.steps.work(id) do
      [] -> false
      _ -> now() - (state.held_off[id] || now()) < div(env(:update_work_ms, 1_800_000), 1000)
    end
  end

  # The pass is over, done or stopped: nobody stays held.
  defp ended(%{pass: pass} = state) do
    state.steps.release(nil)
    why = pass.stopped && pass.stopped.why

    state =
      for {id, "away"} <- pass.passed, reduce: state do
        state ->
          facts = %{"name" => state.steps.name(id)}
          noted(state, History.skip(state.history, id, "away", now(), facts))
      end

    state = noted(state, History.finish(state.history, to_string(pass.state), why, now()))

    away = for {id, "away"} <- pass.passed, pass.by == :hand and pass.state == :done, do: id

    owed =
      state.owed |> MapSet.union(MapSet.new(away)) |> MapSet.difference(MapSet.new(pass.moved))

    state = if owed == state.owed, do: state, else: write(%{state | owed: owed})

    cond do
      pass.state == :stopped and pass.by == :itself ->
        %{state | stopped_at: now()}

      # The pass stopped at a machine (the roll, or one a person began):
      # the rest keep what they run, and are not offered this build by
      # themselves while that one is still behind on it.
      pass.state == :stopped ->
        write(%{state | roll_stopped: pass.stopped.machine})

      true ->
        state
    end
  end

  # Longer than any one agent's drain may take (its turn let finish, what
  # it left going, the interrupt, the note, the stop), so the machine is
  # not switched under an agent still being let finish.
  defp drain_wait_ms, do: Loopyard.Agents.Pause.longest() + 60_000

  defp late?(pass, key, default),
    do: (now() - (pass.since || now())) * 1000 >= env(key, default)

  # By itself: the machines behind for longer than a day (or `owed`), and
  # not mid-turn now, in order. Not while work goes on in the background of
  # an agent it would stop (`holds_off?/2`). Not for one that went back (that waits for a hand), and
  # not for a while after a pass that began by itself stopped.
  defp by_itself(%{pass: pass} = state) do
    after_s = div(env(:update_after_ms, 86_400_000), 1000)
    now = now()

    cond do
      pass && Pass.going?(pass) ->
        state

      roll_due?(state) ->
        step(begin(state, state.steps.order(), :roll))

      state.stopped_at && now - state.stopped_at < after_s ->
        state

      true ->
        due =
          for id <- state.steps.order(),
              at = state.since[id],
              owed? <- [MapSet.member?(state.owed, id)],
              is_integer(at) and (owed? or now - at >= after_s),
              match?(%{attached: true, back: nil}, state.looks[id]),
              # Its runner code comes in its turn of the roll, not here
              # (but a person asked for it on one that is owed).
              not roll?(state) or MapSet.member?(state.cleared, id) or
                match?(%{software: nil}, state.looks[id]) or
                (owed? and not stopped_roll?(state)),
              do: id

        state = held_off(state, due)
        ready = Enum.filter(due, &(state.steps.quiet?(&1) and not holds_off?(state, &1)))
        if ready == [], do: state, else: step(begin(state, ready, :itself))
    end
  end

  # Since when each machine that is due has waited for work that goes on:
  # from the first look that found some, until one finds none.
  defp held_off(state, due) do
    held_off =
      for id <- due, state.steps.work(id) != [], into: %{}, do: {id, state.held_off[id] || now()}

    if held_off == state.held_off, do: state, else: write(%{state | held_off: held_off})
  end

  # The roll begins by itself when a linked machine runs other runner code
  # than this server offers, has not had its turn, did not go back from it,
  # and can take it now with nothing cut. After this server starts, the
  # machines are first given a moment to link again, so that its own goes
  # first and the rest in their order. Not while the machine an earlier
  # roll of this build stopped at is still behind.
  defp roll_due?(state) do
    roll?(state) and settled?(state) and not stopped_roll?(state) and
      Enum.any?(state.looks, fn {id, look} ->
        match?(%{attached: true, software: %{back: nil}}, look) and
          not MapSet.member?(state.cleared, id) and state.steps.ready?(id)
      end)
  end

  defp roll?(%{roll?: nil}), do: Application.get_env(:loopyard, :update_roll, true)
  defp roll?(%{roll?: roll?}), do: roll?

  defp settled?(state),
    do: (now() - state.started) * 1000 >= env(:update_roll_settle_ms, 20_000)

  defp stopped_roll?(%{roll_stopped: nil}), do: false

  defp stopped_roll?(%{roll_stopped: id} = state),
    do: match?(%{software: %{}}, state.looks[id])

  # A machine waits for its turn of the roll: looked at again soon, since
  # what makes it ready (its vitals) is not said to this process.
  defp roll_pending?(state) do
    roll?(state) and not stopped_roll?(state) and
      Enum.any?(state.looks, fn {id, look} ->
        match?(%{attached: true, software: %{back: nil}}, look) and
          not MapSet.member?(state.cleared, id)
      end)
  end

  # --- what the screens are told ---

  defp shown(state) do
    machines =
      for {id, look} <- state.looks, into: %{} do
        draining? = state.pass && state.pass.at == id && state.pass.step == :draining
        draining = if draining?, do: state.steps.draining(id), else: 0
        finishing = if draining?, do: state.steps.finishing(id), else: 0

        behind? = look.attached and look.behind != []

        {id,
         %{
           look: look,
           since: state.since[id],
           draining: draining,
           finishing: finishing,
           plan: if(behind?, do: state.steps.plan(id)),
           waits: if(behind?, do: waits(state, id, look))
         }}
      end

    %{pass: state.pass, machines: machines}
  end

  # What a machine that is behind waits on.
  defp waits(state, id, look) do
    turn? = look.software != nil and roll?(state) and not MapSet.member?(state.cleared, id)
    going = state.pass && Pass.going?(state.pass) && state.pass

    cond do
      going && going.at == id ->
        nil

      going && going.at && id in going.order && id not in going.moved &&
          not is_map_key(going.passed, id) ->
        {:after, state.steps.name(going.at)}

      turn? and stopped_roll?(state) and state.roll_stopped != id ->
        {:stopped, state.steps.name(state.roll_stopped)}

      waits = state.steps.waits_on(id) ->
        waits

      true ->
        nil
    end
  end

  defp tell(state) do
    shown = {shown(state), state.history}

    if shown != state.told do
      Loopyard.broadcast(state.topic, {:updates, :changed})
      %{state | told: shown}
    else
      state
    end
  end

  # --- on disk ---

  defp read(state) do
    history =
      with {:ok, text} <- File.read(state.history_file),
           {:ok, %{"passes" => passes}} <- Jason.decode(text),
           do: History.load(passes),
           else: (_ -> [])

    state = %{state | history: history}

    with {:ok, text} <- File.read(state.file), {:ok, %{} = kept} <- Jason.decode(text) do
      since = times(kept["since"])

      cleared =
        case kept["cleared"] do
          list when is_list(list) -> MapSet.new(Enum.filter(list, &is_binary/1))
          _ -> MapSet.new()
        end

      %{
        state
        | pass: Pass.load(kept["pass"]),
          since: since,
          stopped_at: kept["stopped_at"],
          key: if(is_binary(kept["key"]), do: kept["key"]),
          cleared: cleared,
          owed: MapSet.new(for id <- List.wrap(kept["owed"]), is_binary(id), do: id),
          held_off: times(kept["held_off"]),
          long: times(kept["long"]),
          roll_stopped: if(is_binary(kept["roll_stopped"]), do: kept["roll_stopped"])
      }
    else
      _ -> state
    end
  end

  defp times(%{} = map), do: Map.filter(map, fn {_id, at} -> is_integer(at) end)
  defp times(_), do: %{}

  defp write_history(state) do
    kept = Jason.encode_to_iodata!(%{"passes" => state.history}, pretty: true)
    Loopyard.write_private!(state.history_file, kept)
  rescue
    error -> Logger.warning("updates: could not keep the history: #{Exception.message(error)}")
  end

  defp write(state) do
    kept = %{
      "pass" => state.pass && Pass.dump(state.pass),
      "since" => state.since,
      "stopped_at" => state.stopped_at,
      "key" => state.key,
      "cleared" => MapSet.to_list(state.cleared),
      "owed" => MapSet.to_list(state.owed),
      "held_off" => state.held_off,
      "long" => state.long,
      "roll_stopped" => state.roll_stopped
    }

    Loopyard.write_private!(state.file, Jason.encode_to_iodata!(kept, pretty: true))
    state
  rescue
    error ->
      Logger.warning("updates: could not keep the pass: #{Exception.message(error)}")
      state
  end

  defp env(key, default), do: Application.get_env(:loopyard, key, default)
  defp now, do: System.os_time(:second)
end
