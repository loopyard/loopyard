defmodule Loopyard.Agents.Server do
  @moduledoc """
  One agent, live: its record, the conversation built from it, and the process
  a runner holds for it.

  The process belongs to the runner, not to this server. If this server or the
  whole mothership restarts, the process keeps running; on the way back up the
  record is read again and the runner is asked to resume from the last line
  that was stored. Nothing is started twice and nothing is asked of Claude
  twice: every line written to Claude is recorded first, and a line still
  waiting for a process is marked so and sent once one is up.

  Phases: `:idle` (no process), `:starting` (asked for, and not yet heard
  from), `:ready` (Claude waiting), `:working` (a turn is running),
  `:stopping`. A process counts as up only once it has printed a line: until
  then nothing the person wrote is handed to it, so a process that dies on the
  way up (a session it cannot resume) takes nothing with it.

  An account move (`move`) is a short sequence on top of those: interrupt and
  ask for a note (a drain), stop the process, switch the account, start again
  resuming the same session, and ask Claude to continue.
  """
  use GenServer, restart: :transient

  use Loopyard.StateVersion,
    # 2: a move's stage says what `placing`, `cancelled`, `failed` and
    # `settled` did (`Loopyard.Moves.Stage`).
    # 3: its reader keeps what an error stopped it with.
    # 4: its agent keeps who last spoke to it.
    version: 4,
    keys: [
      :id,
      :stamps,
      :receipts,
      :agent,
      :log,
      :n,
      :at,
      :reader,
      :transcript,
      :meter,
      :proc,
      :os_pid,
      :seq,
      :phase,
      :online,
      :away,
      :requests,
      :proposals,
      :told,
      :integration_down,
      :tools_connected,
      :repair,
      :delayed,
      :installing,
      :ahead,
      :kind,
      :models,
      :model_now,
      :effort_now,
      :dirty,
      :flush,
      :ack,
      :move,
      :pause,
      :interrupt,
      :stopping,
      :status,
      :going,
      :steps,
      :activity,
      :doing,
      :since,
      :wait,
      :trying,
      :version_now,
      :proven,
      :link_dropped,
      :awaiting,
      :refetched,
      :fell_back,
      :moved_to,
      :moving,
      :last_move,
      :move_wanted
    ],
    inner: [
      move: [
        :to,
        :stage,
        :continue,
        :refused,
        :drained,
        :mid_turn,
        :interrupted,
        :background,
        :ref,
        :machine,
        :task,
        :progress,
        :times,
        :until,
        :was_running,
        :arrival,
        :result,
        :back,
        :heard
      ],
      pause: [
        :why,
        :resume,
        :stage,
        :how,
        :continue,
        :interrupted,
        :background,
        :can_note,
        :release,
        :ref
      ],
      last_move: [
        :id,
        :to,
        :to_name,
        :from_name,
        :from_path,
        :to_path,
        :steps,
        :outcome,
        :cancel,
        :cancelling,
        :waiting,
        :hurry,
        :stage,
        :line,
        :began,
        :took,
        :until,
        :then,
        :all,
        :rate,
        :left_ms
      ],
      move_wanted: [:plan, :mode, :stage, :ref]
    ]

  alias Loopyard.{
    Accounts,
    Agent,
    Agents,
    Artifacts,
    AgentVersions,
    Inference.Approvals,
    Inference.AgentMessages,
    Inference.Capabilities,
    Inference.Commands,
    Inference.Controls,
    Inference.Recovery,
    Inference.IntegrationHealth,
    Inference.Protocol,
    Inference.Handoff,
    Inference.Listed,
    Inference.Session,
    Machines,
    Store,
    Transcript,
    Uploads
  }

  require Logger
  alias Loopyard.Agents.{Log, Pause}
  alias Loopyard.Inference.{Reader, SubAgents, Tasks}
  alias Loopyard.Moves
  alias Loopyard.Moves.{Sources, Stage, Turns}

  @ack_ms 150
  @write_again_ms 10_000
  @flush_ms 50
  # What a move to another machine changes in the agent's record, and is put
  # back if the agent does not start there.
  @record ~w(machine_id folder session_id resume_at arrival_note)a
  # How long a process asked to stop may take to end.
  @stop_ms 20_000
  # How much of a long conversation a screen is handed at once.
  @shown 400

  def start_link(id),
    do:
      GenServer.start_link(__MODULE__, id, name: {:via, Registry, {Loopyard.Agents.Registry, id}})

  # --- starting up ---

  @impl true
  def init(id) do
    case Store.get(Agent, id) do
      %Agent{archived: false} = agent ->
        if again_and_again?(id),
          do: :ignore,
          else: {:ok, %{id: id, agent: agent}, {:continue, :load}}

      _ ->
        :ignore
    end
  end

  # One that ends as often as it starts is left alone for a while, and then
  # tried again: it must take nothing else down with it, and its machine
  # keeps what it said until it is back.
  @starts 5
  @rest_ms 60_000

  defp again_and_again?(id) do
    registry = Loopyard.Agents.Registry
    key = {:starts, id}
    now = System.monotonic_time(:millisecond)

    recent =
      case Registry.meta(registry, key) do
        {:ok, times} -> Enum.filter(times, &(now - &1 < @rest_ms))
        :error -> []
      end

    if length(recent) >= @starts do
      # Said, and its next start arranged, once for each rest.
      if Registry.meta(registry, {:resting, id}) != {:ok, hd(recent)} do
        Registry.put_meta(registry, {:resting, id}, hd(recent))
        Logger.error("agent #{id}: ended #{@starts} times within a minute; left for a while")
        :timer.apply_after(@rest_ms + 1_000, Agents, :wake, [id])
      end

      true
    else
      Registry.put_meta(registry, key, [now | recent])
      false
    end
  end

  @impl true
  def handle_continue(:load, %{id: id, agent: agent}) do
    was = replay(id, Log.stream(id), agent.incarnation)
    {reader, transcript, meter, model, steps} = was.read
    proc = if reader.proc != :none, do: Agents.proc_id(agent)

    state = %{
      id: id,
      # The stamps of the messages sent from a page, so one sent again after
      # a reload goes once (`{:send, …, stamp}`).
      stamps: was.stamps,
      receipts: AgentMessages.receipts(Enum.reverse(was.deliveries), proc),
      agent: agent,
      log: Log.open(id),
      n: was.n,
      # When it last did something: not when it last started or stopped.
      at: was.at || agent.active_at,
      reader: reader,
      transcript: transcript,
      meter: meter,
      proc: proc,
      os_pid: nil,
      # The last line stored for the process that is (believed) running.
      seq: was.seq,
      phase:
        cond do
          proc == nil -> :idle
          reader.proc in [:starting, :started] -> :starting
          reader.turn_open -> :working
          true -> :ready
        end,
      online: Machines.attached?(agent.machine_id),
      away: nil,
      requests: %{},
      # What its Claude asked the person to allow and is waiting on
      # (`Loopyard.Actions`): ref => %{proc, plan}. Kept only here: the
      # runner says each again after it reconnects, until it is answered.
      proposals: %{},
      # What Claude has been told is past a line (`Loopyard.Health.alarms/1`):
      # each is told once, and again only after it cleared and came back.
      told: [],
      integration_down: MapSet.new(),
      tools_connected: nil,
      repair: nil,
      delayed: nil,
      # The last line its machine's runner said while installing its coding
      # agent first (`installing`), until the process runs.
      installing: nil,
      kind: AgentVersions.kind(Accounts.get(agent.account_id)),
      models: Reader.models(reader),
      model_now: model,
      # The effort Claude says is in force, once it has been asked.
      effort_now: reader.capabilities["effort"],
      dirty: MapSet.new(),
      flush: nil,
      ack: nil,
      move: nil,
      # Held still while its machine is brought up to date, or on the way
      # there or back (`Loopyard.Agents.Pause`): nil otherwise.
      pause: Pause.load(agent.paused),
      interrupt: nil,
      stopping: nil,
      # The first line that came ahead of its turn, and when (`ahead/3`).
      ahead: nil,
      status: nil,
      # The sub-agents and background commands the screens were last told of.
      going: nil,
      # Steps a minute (minute => count), and the last ten minutes as the
      # screens were last told, oldest first: told once a minute, however
      # busy the agent is, so a row's bars cost one update a minute.
      steps: steps,
      activity: activity(steps),
      # What Claude is doing in this turn, in a few words (its latest step or
      # what it last wrote), and when the turn began: what says it is not
      # stuck when nothing else on screen moves.
      doing: nil,
      since: nil,
      # The timer for a wait on a limit: `{until, ref}`.
      wait: nil,
      # The version of its CLI asked for at the last start (a pin), and the
      # one it said it is once up (`Loopyard.AgentVersions`).
      trying: nil,
      version_now: nil,
      # Whether this process has shown its version works: it answered, and
      # then finished a turn or stayed up a while (`prove/1`). One that ends
      # before then is counted as the version not working.
      proven: false,
      # Whether its machine's link dropped while this process ran: an end
      # then is not counted against the version.
      link_dropped: false,
      # The install a start is waiting for (`"claude@2.1.300"`), so a
      # failed one is said in the conversation.
      awaiting: nil,
      # Versions a start fetched again because they had gone from the
      # machine: once each, never in a loop.
      refetched: MapSet.new(),
      # Gone back from a version that did not start (held for every machine):
      # `{from, to}`, until `to` shows it works. Once, never in a loop.
      fell_back: nil,
      # The version every machine runs that this agent was last restarted
      # onto between turns, so it is moved once per version, never in a loop.
      moved_to: nil,
      # Started again for `moved_to`: says what it came up on once it does.
      moving: false,
      # The last move to another machine, once it is over: what the page
      # shows of it (its steps, and what happened) until it is put away.
      last_move: nil,
      # A move to another machine asked for while its machine was being
      # updated: begun when the update is over (`%{plan, mode}`).
      move_wanted: nil
    }

    schedule_minute()
    Recovery.restore(state)
    heard_before(state)
    # A model's own limit read back from the record, still holding: the
    # account keeps it (one said before Loopyard kept them, too).
    with {family, resets} <- state.reader.model_out,
         true <- resets > Loopyard.now(),
         do: Loopyard.Accounts.model_out(state.agent.account_id, family, resets)

    # Hibernated once loaded: the record read to build this (as much as
    # its whole conversation decoded) is garbage now, and an agent left idle
    # would otherwise keep it in its heap until something next woke it.
    {:noreply,
     state |> recover_move() |> away() |> reconcile() |> start_wait() |> arm_wait() |> publish(),
     :hibernate}
  end

  # The conversation, the meter and the model Claude last said it is, as the
  # record has them; and the steps of the last few minutes, each in the
  # minute it was taken, so a restart does not empty every row's bars.
  @doc """
  What an agent's record holds, as its conversation's items
  (`Loopyard.Transcript`), read without a server: for an archived agent.
  """
  def record_items(id) do
    {_reader, transcript, _meter, _model, _steps} = replay(id, Log.stream(id), nil).read
    Transcript.list(transcript)
  end

  # Gone through once, an entry at a time, keeping only what is needed.
  defp replay(id, entries, incarnation) do
    cutoff = minute() - 11

    start = %{
      read: {%Reader{}, Transcript.new(), %{}, nil, %{}},
      stamps: %{},
      deliveries: [],
      n: 0,
      at: nil,
      seq: 0
    }

    Enum.reduce(entries, start, fn entry, was ->
      was = %{
        was
        | n: if(is_integer(entry["n"]), do: max(was.n, entry["n"]), else: was.n),
          at: (Log.activity?(entry) && is_integer(entry["t"]) && entry["t"]) || was.at,
          seq:
            if(incarnation != nil and entry["i"] == incarnation and is_integer(entry["s"]),
              do: entry["s"],
              else: was.seq
            ),
          stamps:
            if(is_binary(entry["stamp"]),
              do: Map.put(was.stamps, entry["stamp"], true),
              else: was.stamps
            ),
          deliveries:
            if(entry["e"] == "delivery", do: [entry | was.deliveries], else: was.deliveries)
      }

      # One that cannot be read is passed over, as it was when it came
      # (`set_aside/5`): it is in the record for good, and an agent that
      # ended on it would end on it at every start.
      try do
        %{was | read: replay_entry(entry, was.read, cutoff)}
      rescue
        error ->
          Logger.error(
            "agent #{id}: entry #{inspect(entry["n"])} of its record passed over: " <>
              Exception.format(:error, error, __STACKTRACE__)
          )

          was
      end
    end)
  end

  defp replay_entry(entry, {reader, transcript, meter, model, steps}, cutoff) do
    {reader, ops} = Reader.read(reader, entry)

    {r, t, m, model} =
      Enum.reduce(ops, {reader, transcript, meter, model}, fn
        {:meter, fields}, {r, t, m, model} -> {r, t, Map.merge(m, fields), model}
        {:model, nil}, {r, t, _m, _was} -> {r, t, %{}, nil}
        {:model, model}, {r, t, m, _was} -> {r, t, m, model}
        op, {r, t, m, model} -> {r, Transcript.change(t, op), m, model}
      end)

    {r, t, m, model, count(steps, entry, ops, cutoff)}
  end

  # Each new item (a step, a reply, a message) counts for the minute it was
  # recorded in.
  defp count(steps, entry, ops, cutoff \\ nil) do
    at = if is_integer(entry["t"]), do: div(entry["t"], 60_000), else: minute()

    case Enum.count(ops, &match?({:put, _}, &1)) do
      0 -> steps
      _ when is_integer(cutoff) and at < cutoff -> steps
      n -> Map.update(steps, at, n, &(&1 + n))
    end
  end

  # Make what the runner holds agree with what the record says.
  defp reconcile(%{online: false} = state), do: state

  # To be started after a move, once its machine is there (`arrive/2`).
  defp reconcile(%{proc: nil, move: %{stage: :starting, machine: %{}}} = state),
    do: start(state)

  defp reconcile(%{proc: nil} = state), do: maybe_start(state)

  # Ending for a move to another machine: what it said meanwhile is asked
  # for, and it is told once more to end, which may never have reached it.
  defp reconcile(%{move: %{stage: stage, machine: %{}}} = state)
       when stage in [:stopping, :cancelling] do
    send_runner(state, {:resume, state.proc, state.seq})
    send_runner(state, {:stop, state.proc})
    # Its time to end is from now.
    if stage == :cancelling, do: hold(state), else: state
  end

  defp reconcile(%{phase: :starting} = state) do
    # The start may never have reached the runner, or its answer may never
    # have reached here. Asking again is safe: a runner starts a name once.
    case Accounts.token(state.agent.account_id) do
      {:ok, token} ->
        start_runner(state, state.agent, token)
        state

      :error ->
        gone(state)
    end
  end

  defp reconcile(state) do
    send_runner(state, {:resume, state.proc, state.seq})
    resend(state)
  end

  # --- what the person does ---

  @impl true
  def handle_call(:view, _from, state),
    do:
      {:reply, Map.put(summary(state), :items, Transcript.tail(state.transcript, @shown)), state}

  def handle_call(:conversation, _from, state) do
    items = Transcript.conversation(state.transcript, @shown)
    {:reply, Map.put(summary(state), :items, items), state}
  end

  def handle_call({:item, id}, _from, state),
    do: {:reply, Transcript.get(state.transcript, id), state}

  def handle_call(:summary, _from, state), do: {:reply, summary(state), state}

  def handle_call({:stop_task, tool, generation}, _, state) do
    session = Session.snapshot(state)

    with true <- session.token == generation and alive?(state),
         %{task: %{id: id} = task} <- Transcript.get(state.transcript, "t:" <> tool),
         true <- Tasks.stoppable?(task, session, state.agent.incarnation),
         %{tool: ^tool} <- state.reader.open[id],
         {:cancel_task, ^id} = operation <- Session.integrations(state.kind).tasks.cancel(id) do
      {:reply, :ok, ask(state, operation, :stop_task)}
    else
      _ -> {:reply, {:error, "This task can no longer be stopped."}, state}
    end
  end

  # One sub-agent or background command: the call that started it and what
  # was done inside it. Read from the conversation; nothing more is kept.
  def handle_call({:task, tool}, _from, state) do
    reply =
      case Transcript.get(state.transcript, "t:" <> tool) do
        %{task: %{} = task} = head ->
          items = Enum.filter(Transcript.list(state.transcript), &Reader.part_of?(&1, tool, task))
          Map.merge(summary(state), %{head: head, items: items})

        _ ->
          nil
      end

    {:reply, reply, state}
  end

  def handle_call(:sub_agents, _from, state) do
    runs = SubAgents.runs(Transcript.list(state.transcript))
    {:reply, Map.put(summary(state), :runs, runs), state}
  end

  def handle_call({:receive_message, _, stamp}, _, state) when is_map_key(state.stamps, stamp),
    do: {:reply, :ok, state}

  # A message another agent sent, which a person approved: in now, or kept
  # in the durable queue while this agent is busy, going in once its turn is
  # over (`AgentMessages.admit/2`). Never refused for being busy: each
  # refusal was another approval for the person, again and again.
  def handle_call({:receive_message, message, stamp}, _, state) do
    extra = %{"stamp" => stamp, "sender" => message.sender, "peer_text" => message.text}
    text = AgentMessages.input(message)
    # Its files go in as a person's do: pictures and documents in the
    # message, anything else to this agent's own files folder.
    files = message[:fitted] || []

    case AgentMessages.admit(state, message) do
      :now ->
        deliver(text, files, extra, put_in(state.stamps[stamp], true))

      :later ->
        {:reply, :ok, state} =
          deliver(text, files, extra, put_in(state.stamps[stamp], true), :hold)

        {:reply, :later, state}

      :refuse ->
        {:reply, {:error, :changed}, state}
    end
  end

  # `by` is who typed it, where the page knows: kept beside the message in the
  # log, never sent to Claude.
  #
  # While Claude is waiting on a question, what is typed is the answer to it:
  # Claude reads nothing else until the question is answered, so a message
  # sent then would sit behind it, looking sent and doing nothing.
  # The same message sent again with the stamp it was sent with (a page
  # that reloaded before it heard it went): it went once, it is not sent
  # again, and the page is told it went.
  def handle_call({:send, _text, _images, _by, stamp}, _from, state)
      when is_binary(stamp) and is_map_key(state.stamps, stamp),
      do: {:reply, :ok, state}

  def handle_call({:send, text, images, by, stamp}, from, state) when is_binary(stamp) do
    state = %{state | stamps: Map.put(state.stamps, stamp, true)}
    handle_call({:send, text, images, Map.put(by_extra(by), "stamp", stamp)}, from, state)
  end

  def handle_call({:send, text, images, by, nil}, from, state),
    do: handle_call({:send, text, images, by}, from, state)

  def handle_call({:send, text, images, by}, from, %{agent: %{rewind_note: note}} = state)
      when is_binary(note) do
    state = say(state, Protocol.user(note), %{"ly" => "rewound"})
    handle_call({:send, text, images, by}, from, save(state, %{state.agent | rewind_note: nil}))
  end

  def handle_call({:send, text, images, by}, from, %{agent: %{arrival_note: note}} = state)
      when is_binary(note) do
    # Said first, ahead of the message that starts it there.
    state = say(state, Protocol.user(note), %{"ly" => "arrived"})
    handle_call({:send, text, images, by}, from, save(state, %{state.agent | arrival_note: nil}))
  end

  def handle_call({:send, text, images, by}, _from, state) do
    # A message typed while Claude waits on its question is a reply in the
    # person's own words: the question is let go, saying so, and the message
    # goes in as itself, seen in the conversation and read next. It used to
    # be taken as the answer to every question at once, and was never seen
    # as a message (the card closed and the words went into each answer).
    state =
      case alive?(state) and open_question(state) do
        {request_id, _questions} -> tell(state, Protocol.deny(request_id, Protocol.replied()))
        _ -> state
      end

    state |> tell_health() |> then(&deliver(text, images, by, &1))
  end

  # A message still kept here is taken back: it is never sent.
  def handle_call({:unsend, n}, _from, state) do
    state =
      if is_map_key(state.reader.pending, n),
        do: state |> record(%{"k" => "drop", "of" => n}) |> publish(),
        else: state

    {:reply, :ok, state}
  end

  def handle_call(:dont_wait, _from, %{reader: %{waiting_until: until}} = state)
      when is_integer(until) do
    state = record(state, note("wait_over", %{"until" => until, "how" => "cancelled"}))
    {:reply, :ok, publish(state)}
  end

  def handle_call(:dont_wait, _from, state), do: {:reply, :ok, state}

  def handle_call({:send_now, n}, _from, state) do
    state =
      cond do
        not is_map_key(state.reader.pending, n) -> state
        state.move != nil -> state
        Pause.holds?(state.pause) -> state
        state.phase == :working and :steer not in Session.features(state) -> state
        alive?(state) -> hand_over(state)
        true -> maybe_start(state)
      end

    {:reply, :ok, publish(state)}
  end

  # A person said to try again after an error stopped it: with what waits to
  # be sent, else with what it was doing. One that never answered is started
  # afresh first.
  def handle_call(:try_again, _from, state) do
    state =
      cond do
        state.reader.trouble == nil or state.move != nil or state.pause != nil or
          not state.online or state.phase not in [:idle, :ready] ->
          state

        state.phase == :ready and is_binary(state.delayed) ->
          stop_process(state, :manual_restart)

        map_size(state.reader.pending) > 0 ->
          if alive?(state), do: flush_queue(state), else: maybe_start(state)

        true ->
          say(
            state,
            Protocol.user(
              "An error stopped you, and the person asked you to try again. Go on with what " <>
                "you were doing; check what already finished before you do anything twice."
            ),
            %{"ly" => "continue"}
          )
      end

    {:reply, :ok, publish(state)}
  end

  # Closing the current turn flushes the durable queue. Do not send
  # ahead of cancellation or let a stale tap interrupt the next turn.
  def handle_call({:stop_and_send, n, since}, from, state) do
    if state.phase == :working and is_nil(state.move) and alive?(state) and
         is_integer(since) and state.since == since and Map.has_key?(state.reader.pending, n) and
         :steer not in Session.features(state) do
      handle_call(:interrupt, from, state)
    else
      {:reply, {:error, "The turn or queue changed. Check the conversation."}, state}
    end
  end

  # One outstanding request per turn, shared by every screen. A runner
  # can stop reading even while its connection still looks healthy.
  def handle_call(:interrupt, _from, %{interrupt: timer} = state) when is_reference(timer),
    do: {:reply, :ok, state}

  def handle_call(:interrupt, _from, state) do
    state =
      if state.phase == :working do
        timer = :erlang.start_timer(5_000, self(), :interrupt)
        ask(%{state | interrupt: timer}, :interrupt, :interrupt)
      else
        state
      end

    {:reply, :ok, state |> drop_proposals("Stopped.") |> publish()}
  end

  def handle_call({:decide, ref, approved?, by, generation}, _, state) do
    now = Loopyard.now()

    case Map.pop(state.proposals, ref) do
      {%{generation: ^generation, plan: %{expires_at: deadline} = plan, proc: proc}, rest}
      when is_integer(deadline) and deadline <= now ->
        {:reply, {:error, "Approval expired."},
         expire_proposal(%{state | proposals: rest}, proc, ref, plan)}

      {%{proc: proc, plan: %{change: {:message, message}} = plan, generation: ^generation}, rest}
      when proc == state.proc ->
        state = %{state | proposals: rest}
        # Persist before dispatch. A server restart in the gap before a
        # receipt must neither re-authorize nor silently send a second copy.
        result = if approved?, do: "pending", else: "declined"
        state = state |> message_receipt(ref, result) |> decided(plan, approved?, by)

        if approved? do
          AgentMessages.deliver(message, proc, ref)
        else
          send_runner(state, {:proposed, proc, ref, AgentMessages.reply(result)})
        end

        {:reply, :ok, publish(state, true)}

      {%{proc: proc, plan: plan, generation: ^generation}, rest} when proc == state.proc ->
        state = %{state | proposals: rest}
        {state, reply} = if approved?, do: carry_out(state, plan), else: {state, {:ok, false}}

        told =
          case reply do
            {:ok, done?} -> {:ok, Loopyard.Actions.told(plan, done?)}
            {:error, why} -> {:error, "It was approved but could not be done: #{why}"}
          end

        send_runner(state, {:proposed, proc, ref, told})
        accepted? = approved? and reply == {:ok, true}
        state = decided(state, plan, accepted?, by)
        # Answer the requesting MCP process and record the decision before stopping it.
        state =
          if accepted? and plan.change == :restart, do: stop_process(state, :restart), else: state

        {:reply, :ok, publish(state, true)}

      _ ->
        {:reply, {:error, "That is no longer waiting for an answer."}, state}
    end
  end

  def handle_call({:auto_approve, on?}, _from, state),
    do: {:reply, :ok, publish(save(state, %{state.agent | auto_approve: on?}), true)}

  def handle_call({:never_ask, on?}, _from, state) do
    state = save(state, %{state.agent | never_ask: on?})

    # What waits for the person now is answered by it too, as their own
    # answer: its card is on the page, and closes as one they allowed. (One
    # the settings allow is never drawn: `Tasks.in_conversation?/1`.)
    state =
      if on? and alive?(state) and is_nil(state.move) do
        for %{kind: :permission, status: :open} = item <- Transcript.list(state.transcript),
            reduce: state do
          state -> settled(state, item, %{})
        end
      else
        state
      end

    {:reply, :ok, publish(state, true)}
  end

  def handle_call({:every_step, on?}, _from, state),
    do: {:reply, :ok, publish(save(state, %{state.agent | every_step: on?}), true)}

  def handle_call({:rewind_scope, n}, _from, state), do: {:reply, rewind_scope(state, n), state}

  # Working or not: a rewind stops the process first (below), and what it
  # was in the middle of stops where it is. Claude is told, with the next
  # message, what was taken back and which files changed after it.
  def handle_call({:rewind, n}, _from, state) do
    case Transcript.get(state.transcript, "u:#{n}") do
      %{kind: :user, before: %{} = before} ->
        scope = rewind_scope(state, n)
        state = save(state, %{state.agent | rewind_note: Protocol.rewind_note(scope)})

        # The process holds the old context: it ends, and the next message
        # starts one from the point before this message.
        state =
          if state.proc do
            send_runner(state, {:stop, state.proc})
            Process.send_after(self(), {:stop_timeout, state.proc}, @stop_ms)
            %{state | phase: :stopping, stopping: :rewind}
          else
            state
          end

        state =
          record(state, %{
            "k" => "rewind",
            "of" => n,
            "session" => before.session,
            "at" => before.at
          })

        state = save(state, Session.rewind(state.agent, kind(state), before))

        Loopyard.broadcast("agent:" <> state.id, {:agent_rewound, state.id})
        {:reply, :ok, publish(state, true)}

      _ ->
        {:reply, {:error, "That message cannot be rewound to."}, state}
    end
  end

  def handle_call({:control, action, proc}, _from, state) when action in [:restart, :stop] do
    if state.proc == proc and alive?(state) and is_nil(state.move) and is_nil(state.stopping) do
      reason = if action == :restart, do: :manual_restart, else: :user
      {:reply, :ok, publish(stop_process(state, reason))}
    else
      {:reply, {:error, "The process changed. Check its status and try again."}, state}
    end
  end

  def handle_call(:stop, _from, %{proc: nil} = state), do: {:reply, :ok, state}

  def handle_call(:stop, _from, state), do: {:reply, :ok, publish(stop_process(state, :user))}

  def handle_call({:answer, request_id, answer}, _from, state) do
    item = Transcript.get(state.transcript, "ask:" <> request_id)
    reply = Approvals.reply(request_id, item, answer)

    cond do
      reply == nil -> {:reply, {:error, "That is no longer waiting for an answer."}, state}
      not alive?(state) -> {:reply, {:error, "The agent is not running."}, state}
      true -> {:reply, :ok, state |> tell(reply) |> publish()}
    end
  end

  # Allow this, and never ask again for its kind of command, on any machine:
  # the rule is kept with the shared settings first, so it is saved even if
  # the answer no longer reaches the agent.
  def handle_call({:always_allow, request_id}, _from, state) do
    item = Transcript.get(state.transcript, "ask:" <> request_id)

    with {:open, %{status: :open, kind: :permission, messaging: nil}} <- {:open, item},
         %{} = rule <- Loopyard.AgentSettings.suggest(item.tool, item.input),
         :ok <- Loopyard.AgentSettings.add(kind(state), "never_ask", rule),
         {:alive, true} <- {:alive, alive?(state)} do
      {:reply, :ok, state |> tell(Approvals.reply(request_id, item, :allow)) |> publish()}
    else
      {:open, _} -> {:reply, {:error, "That is no longer waiting for an answer."}, state}
      {:alive, false} -> {:reply, {:error, "The agent is not running."}, state}
      _ -> {:reply, {:error, "That cannot be always allowed."}, state}
    end
  end

  def handle_call({:readdress, request_id, to}, _from, state) do
    with %{status: :open, kind: :permission} = item <-
           Transcript.get(state.transcript, "ask:" <> request_id),
         true <- alive?(state) and is_nil(state.move),
         true <- Loopyard.Inference.Messaging.recipient?(item, state.agent, to) do
      state = record(state, note("readdressed", %{"of" => request_id, "to" => to}))
      {:reply, :ok, publish(state)}
    else
      _ -> {:reply, {:error, "That message or recipient is no longer available."}, state}
    end
  end

  def handle_call({:commands, token, query, page}, _from, state) do
    session = Session.snapshot(state)

    matches =
      if session.token == token and :commands in session.features,
        do: Commands.page(state.reader.capabilities, query, page),
        else: Commands.page(%{}, query, page)

    {:reply, matches, state}
  end

  def handle_call({:command, _, _, _, stamp}, _, state)
      when is_binary(stamp) and is_map_key(state.stamps, stamp), do: {:reply, :ok, state}

  def handle_call({:command, token, text, by, stamp}, _from, state) do
    session = Session.snapshot(state)

    with true <- session.token == token and :commands in session.features and is_binary(text),
         [name | _] <- String.split(text, ~r/\s/u, parts: 2),
         %{} <- Commands.find(state.reader.capabilities, name) do
      if session.ready and alive?(state) do
        extra = Map.merge(by_extra(by), %{"native" => true, "stamp" => stamp})
        state = if is_binary(stamp), do: put_in(state.stamps[stamp], true), else: state
        # Keep a native command on its own line, only for the process
        # whose catalog the person saw. Never batch or steer it.
        {:reply, :ok, state |> say(Protocol.user(text), extra) |> publish()}
      else
        {:reply, {:error, "Wait for the agent to be ready before running a command."}, state}
      end
    else
      _ -> {:reply, {:error, "The commands changed. Choose again."}, state}
    end
  end

  def handle_call({:session_option, token, key, value}, _from, state) do
    session = Session.snapshot(state)

    with true <- session.token == token and session.ready and alive?(state),
         {request, kind} <- Controls.prepare(session, key, value) do
      {:reply, :ok, state |> tracked(request, kind) |> publish(true)}
    else
      _ ->
        {:reply, {:error, "This option is no longer available. Check the current session."},
         state}
    end
  end

  def handle_call({:reconnect_tools, token}, _from, state) do
    session = Session.snapshot(state)

    if session.token == token and session.ready and alive?(state) and
         session.diagnostics.repair != nil do
      {:reply, :ok, state |> repair_tools(Recovery.action(state, session)) |> publish(true)}
    else
      {:reply, {:error, "Check the tool connection when the agent is ready."}, state}
    end
  end

  def handle_call({:setting, token, {key, value} = change}, from, state) do
    snapshot = Session.snapshot(state)

    if snapshot.token == token and not snapshot.draining and is_nil(snapshot.pending) and
         ((key == :model and Session.selectable?(%{state | models: offered(state)}, value)) or
            (key == :effort and value in snapshot.efforts)) do
      handle_call(change, from, state)
    else
      {:reply, {:error, "The agent changed. Choose again."}, state}
    end
  end

  def handle_call({key, _}, _, %{move: move} = state)
      when key in [:model, :effort] and not is_nil(move),
      do: {:reply, {:error, "The agent is moving."}, state}

  def handle_call({:model, model}, _from, state) do
    was = state.agent.model
    next = %{state.agent | model: model}

    next =
      if state.phase == :idle and next.effort != nil and
           next.effort not in Session.snapshot(%{state | agent: next}).efforts do
        %{next | effort: nil}
      else
        next
      end

    state = save(state, next)

    # Claude may refuse (that model at its limit): the setting goes back to
    # what was in force, and the conversation says so.
    state =
      if model && alive?(state),
        do: ask(state, {:model, model}, {:model, was, model}),
        else: state

    {:reply, :ok, publish(state, true)}
  end

  # Kept for the next process, and told to the one running: Claude takes it
  # from its next message on (`apply_flag_settings`, checked against CLI
  # 2.1.329; nil puts its own default back).
  def handle_call({:effort, effort}, _from, state) do
    choices = Session.snapshot(state).efforts

    if effort != nil and effort not in choices do
      {:reply, {:error, "That effort is unavailable on this model."}, state}
    else
      apply_effort(state, effort)
    end
  end

  def handle_call({:update, fields}, _from, state) do
    name = fields.name || state.agent.name
    state = save(state, %{state.agent | name: name, group: fields.group})
    Loopyard.broadcast("agents", {:agents, :changed})
    {:reply, :ok, publish(state, true)}
  end

  # A new watch link. Only the hash of its token is kept.
  def handle_call(:watch_link, _from, state) do
    token = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

    link = %{
      "id" => Loopyard.new_id(),
      "hash" => Agents.watch_hash(token),
      "at" => Loopyard.now()
    }

    state = save(state, %{state.agent | watch: (state.agent.watch || []) ++ [link]})
    {:reply, {:ok, token}, publish(state, true)}
  end

  # Publishing tells every open page to look again, so a watcher holding the
  # ended link is turned away.
  def handle_call({:unwatch, link_id}, _from, state) do
    watch = Enum.reject(state.agent.watch || [], &(&1["id"] == link_id))
    {:reply, :ok, publish(save(state, %{state.agent | watch: watch}), true)}
  end

  def handle_call(:archive, _from, state) do
    if state.proc, do: send_runner(state, {:stop, state.proc})
    # A move it was on is given up, and leaves nothing.
    state = if state.move || state.move_wanted, do: undo(state), else: state
    save(state, %{state.agent | archived: true})
    Loopyard.broadcast("agents", {:agents, :changed})
    # Every page open on it leaves: none is left showing an agent that is gone.
    Loopyard.broadcast("agent:" <> state.id, {:agent_archived, state.id})
    {:stop, :normal, :ok, state}
  end

  # A file the person attached is removed from the agent's machine and from
  # the list. Only while the machine is there to be told.
  def handle_call({:unfile, name}, _from, state) do
    case send_runner(state, {:unfile, state.id, name}) do
      :ok ->
        Uploads.forget(state.id, name)
        {:reply, :ok, state}

      _ ->
        {:reply, {:error, "Its machine is offline, so the file cannot be removed now."}, state}
    end
  end

  # Its machine is being brought up to date (`Loopyard.Updates`): come to a
  # stopping place and hold still (`{:pause, mode, why}`), then carry on
  # (`:pick_up`). All of it is `Loopyard.Agents.Pause`'s.
  def handle_call({:pause, mode, why}, _from, state) do
    cond do
      state.move != nil ->
        {:reply, {:error, :moving}, state}

      # One still coming up from the last update begins afresh.
      state.pause != nil and state.pause.stage != :starting ->
        {:reply, {:ok, Pause.word(state.pause)}, state}

      true ->
        case Pause.begin(pause_look(state), mode, why) do
          :busy ->
            {:reply, :busy, state}

          step ->
            state = %{state | pause: nil} |> pause_do(step) |> publish(true)
            {:reply, {:ok, Pause.word(state.pause)}, state}
        end
    end
  end

  # Stop now: the wait for its turn (or what it left going) is skipped.
  def handle_call(:pause_hurry, _from, %{pause: %{} = pause} = state),
    do: {:reply, :ok, state |> pause_do(Pause.hurry(pause, pause_leave?(state))) |> publish(true)}

  def handle_call(:pause_hurry, _from, state), do: {:reply, :ok, state}

  def handle_call(:pick_up, _from, %{pause: nil} = state), do: {:reply, :ok, state}
  # Coming to a stop for a move to another machine: not the update's to pick up.
  def handle_call(:pick_up, _from, %{pause: %{why: :move}} = state), do: {:reply, :ok, state}

  def handle_call(:pick_up, _from, state),
    do: {:reply, :ok, state |> pause_do(Pause.pick_up(state.pause)) |> publish(true)}

  def handle_call(
        {:move, _to, _mode},
        _from,
        %{pause: %{stage: stage} = pause, move: nil} = state
      )
      when stage != :starting and not is_map_key(pause, :why)
      when stage != :starting and :erlang.map_get(:why, pause) != :move,
      do: {:reply, {:error, "Its machine is being updated. Try again in a moment."}, state}

  def handle_call({:move, to, mode}, _from, state) do
    cond do
      Accounts.get(to) == nil -> {:reply, {:error, "No such account."}, state}
      to == state.agent.account_id -> {:reply, {:error, "It is already on that account."}, state}
      state.move != nil -> {:reply, {:error, "A move is already under way."}, state}
      # An idle agent can switch accounts without a change of status.
      # Every open picker still needs the new account and session token.
      true -> {:reply, :ok, state |> begin_move(to, mode) |> publish(true)}
    end
  end

  # What a move to another machine needs from the conversation: the paths
  # this agent worked in, and what it has open.
  def handle_call(:move_facts, _from, state) do
    start = Agents.full_folder(state.agent)

    ports =
      for port <- Loopyard.Ports.for_agent(state.id),
          do: "#{port[:name] || "a port"} (#{port[:port]})"

    facts = %{
      "touched" => Moves.touched(Transcript.list(state.transcript), start),
      "ports" => ports
    }

    {:reply, facts, state}
  end

  def handle_call({:move_machine, plan, mode}, _from, state) do
    cond do
      state.move != nil ->
        {:reply, {:error, "A move is already under way."}, state}

      # It was cancelled while it was looked at again.
      state.move_wanted == nil and plan["waited"] != nil ->
        {:reply, {:error, "It was cancelled."}, state}

      # Asked by itself, once it had been looked at again (`move_wanted/1`).
      state.move_wanted != nil and
          not (state.move_wanted.stage == :looking and
                   plan["waited"] == state.move_wanted.plan["id"]) ->
        {:reply, {:error, "A move is already waiting to begin."}, state}

      plan["agent"] != state.id or plan["from"] != state.agent.machine_id ->
        {:reply, {:error, "The agent changed since this was worked out. Look again."}, state}

      plan["ok"] != true ->
        {:reply, {:error, "This move cannot be made as it stands."}, state}

      # Held still while its machine is updated (`Loopyard.Agents.Pause`):
      # the move waits for that, and begins when it is over.
      state.pause != nil ->
        {:reply, :ok, state |> wait_to_begin(plan, mode, :waiting) |> publish(true)}

      Moves.why_not(plan["to"]) != nil ->
        {:reply, {:error, "#{plan["to_name"]} cannot take it now. #{Moves.why_not(plan["to"])}"},
         state}

      # Too many moves go on at one of the two machines: it waits its turn,
      # and goes on working meanwhile (`Loopyard.Moves.Turns`).
      Turns.ask([plan["from"], plan["to"]]) == :wait ->
        {:reply, :ok, state |> wait_to_begin(plan, mode, :queued) |> publish(true)}

      true ->
        Moves.keep(state.id, plan, "carrying")
        {:reply, :ok, %{state | last_move: nil} |> begin_move(nil, mode, plan) |> publish(true)}
    end
  end

  # Not waiting for its note any longer: stopped as it is.
  def handle_call(
        :move_hurry,
        _from,
        %{move: %{machine: %{}, stage: :finishing}, pause: %{why: :move}} = state
      ),
      do: {:reply, :ok, state |> stop_now(3) |> publish(true)}

  def handle_call(:move_hurry, _from, state), do: {:reply, :ok, state}

  # At once, in every stage until the agent has started on the new machine
  # (`Loopyard.Moves.Stage`): nothing that is away is waited for.
  def handle_call(:move_cancel, _from, state) do
    case stage_now(state) do
      {:machine, stage} ->
        {:reply, :ok, state |> cancel_move(Stage.cancel(:machine, stage)) |> publish(true)}

      _ ->
        {:reply, {:error, "No move is under way."}, state}
    end
  end

  # A move that waited for its machine's update could not be made after all.
  def handle_call({:move_not_begun, id, line}, _from, state) do
    case state.move_wanted do
      %{plan: %{"id" => ^id} = plan} ->
        state = state |> over(:put_back) |> not_moved(plan, line)
        {:reply, :ok, publish(state, true)}

      _ ->
        {:reply, :ok, state}
    end
  end

  def handle_call(:move_seen, _from, state),
    do: {:reply, :ok, publish(%{state | last_move: nil}, true)}

  # --- what the runner says ---

  @impl true
  def handle_cast({:runner, {:started, proc, os_pid}}, %{proc: proc, phase: :starting} = state) do
    state = %{state | os_pid: os_pid, installing: nil}

    # Said again when a start is asked for twice (see `reconcile/1`).
    state =
      if state.reader.proc == :starting,
        do:
          record(
            state,
            note("started", %{"i" => state.agent.incarnation, "account" => state.agent.account_id})
          ),
        else: state

    # Whatever it printed while nobody was listening is still held by the runner.
    send_runner(state, {:resume, proc, state.seq})
    # A start that is asked for twice is answered twice; hello is said once.
    state = if state.reader.input == 0, do: hello(state), else: resend(state)
    {:noreply, publish(state)}
  end

  # The machine has no copy of its coding agent, so its runner installs one
  # first: said once in the conversation, and its latest line in the status.
  def handle_cast({:runner, {:installing, proc, line}}, %{proc: proc, phase: :starting} = state) do
    state =
      if state.installing,
        do: state,
        else: record(state, note("installing", %{"cli" => Session.integrations(state.kind).cli}))

    {:noreply, publish(%{state | installing: line}, true)}
  end

  # Waiting for a pinned version to be fetched on the machine first: said
  # calmly, and it starts by itself when it is there (`install_failed/3`
  # says it when it is not).
  def handle_cast({:runner, {:start_failed, proc, {:wait, why}}}, %{proc: proc} = state) do
    # A move waits for it too: it starts there by itself (`reconcile/1`).
    state =
      %{retire_process(state) | awaiting: kind(state)}
      |> account_moved()
      |> record(note("start_failed", %{"reason" => why, "wait" => true}))

    {:noreply, publish(state)}
  end

  # The runner installed its coding agent first and that did not finish:
  # said calmly, in the installer's words; the next message tries again.
  def handle_cast(
        {:runner, {:start_failed, proc, reason}},
        %{proc: proc, installing: line} = state
      )
      when is_binary(line) do
    name = Session.integrations(state.kind).cli

    text =
      "#{name} could not be installed on this machine. #{reason} " <>
        "Nothing else was changed; the next message tries again."

    {:noreply,
     state
     |> retire_process()
     |> account_moved()
     |> record(note("harness", %{"text" => text, "stops" => "Couldn't start"}))
     |> not_up_there("#{name} could not be installed there. #{reason}")
     |> publish()}
  end

  def handle_cast({:runner, {:start_failed, proc, reason}}, %{proc: proc} = state) do
    {:noreply,
     state
     |> retire_process()
     |> account_moved()
     |> refetch(reason)
     |> not_up_there("It could not be started there. #{reason}")
     |> publish()}
  end

  # An install this agent was waiting for did not finish: said once, in
  # plain words; the next message tries again.
  def handle_cast({:install_failed, kind, line}, %{awaiting: kind, proc: nil} = state) do
    name = Session.integrations(kind).cli
    why = if is_binary(line) and line != "", do: " " <> line, else: ""

    text =
      "#{name} could not be installed on this machine.#{why} Nothing else was changed; the next message tries again."

    {:noreply,
     state
     |> Map.put(:awaiting, nil)
     |> record(note("harness", %{"text" => text, "stops" => "Couldn't start"}))
     |> not_up_there("#{name} could not be installed there.#{why}")
     |> publish()}
  end

  def handle_cast({:install_failed, _kind, _line}, state), do: {:noreply, state}

  # Ahead of what is here: printed after the link came back and before the
  # runner heard what to send again. The lines between are on their way, in
  # order, this one among them; taken now, they would come as old news and
  # be lost.
  def handle_cast({:runner, message}, %{proc: proc} = state)
      when elem(message, 0) in [:output, :exited] and elem(message, 1) == proc and
             elem(message, 2) > state.seq + 1,
      do: ahead(message, elem(message, 2), state)

  def handle_cast({:runner, message}, %{proc: proc, ahead: {_, _}} = state)
      when elem(message, 0) in [:output, :exited] and elem(message, 1) == proc and
             elem(message, 2) == state.seq + 1,
      do: handle_cast({:runner, message}, %{state | ahead: nil})

  # Rewound while it was working: what it still says on its way out belongs
  # to the part that was taken back, so none of it is kept.
  def handle_cast(
        {:runner, {:output, proc, seq, _line}},
        %{proc: proc, stopping: :rewind} = state
      )
      when seq > state.seq,
      do: {:noreply, schedule_ack(%{state | seq: seq})}

  def handle_cast({:runner, {:output, proc, seq, line}}, %{proc: proc} = state)
      when seq > state.seq do
    # A program can print bytes that are not text. The record is JSON, which
    # cannot hold them (see `Loopyard.Agents.Line`).
    line = Loopyard.Agents.Line.clean(line)

    # A line that cannot be taken must not be sent again and again: the
    # runner holds every line until it is acknowledged, so a server that dies
    # on one dies on it each time it comes back (2026-12-20: 44 restarts in
    # 47 minutes, the page stalling at each). A bug in the reading is set
    # aside, kept as the text it was and said so in the record, and the next
    # line goes on. Only a bug: an exit (a server that did not answer) may
    # pass by itself, so it still ends this process and the line comes again.
    {state, entry} =
      try do
        take_output(state, proc, seq, line)
      rescue
        error ->
          {set_aside(state, seq, line, error, __STACKTRACE__), nil}
      end

    {:noreply,
     state
     |> heard_of_sign_in(entry)
     |> schedule_ack()
     |> publish(match?(%{"m" => %{"subtype" => "init"}}, entry))}
  end

  def handle_cast({:runner, {:exited, proc, seq, status, tail}}, %{proc: proc} = state) do
    now = state |> exited(status, tail) |> publish()
    # Not in the record yet (`record/2`): said again when it is asked for.
    if Log.kept?(), do: send_runner(state, {:ack, proc, seq})
    {:noreply, now}
  rescue
    # Taken all the same, or it comes again and ends this process each time.
    error ->
      send_runner(state, {:ack, proc, seq})
      reraise error, __STACKTRACE__
  end

  # Its Claude asks, through its Loopyard tools, what it may change or for
  # the person to allow something (`Loopyard.Actions`). Said again after the
  # runner reconnects: a ref already held is not asked twice.
  def handle_cast({:runner, {:propose, proc, ref, request}}, %{proc: proc} = state) do
    cond do
      Map.has_key?(state.proposals, ref) ->
        {:noreply, state}

      request["kind"] == "message" and state.receipts[ref] == "pending" ->
        # A reconnect while the recipient is accepting the message.
        # The original worker will answer this same request.
        {:noreply, state}

      request["kind"] == "message" and Map.has_key?(state.receipts, ref) ->
        send_runner(state, {:proposed, proc, ref, AgentMessages.reply(state.receipts[ref])})
        {:noreply, state}

      request["kind"] == "attachment" ->
        name = request["name"]

        case Loopyard.Artifacts.attachment(state.id, name, request["data"]) do
          {:ok, source} ->
            state =
              record(
                state,
                note("attachment", %{"name" => name, "source" => source, "ref" => ref})
              )

            send_runner(state, {:proposed, proc, ref, {:ok, "Attached #{name} to the chat."}})
            {:noreply, publish(state, true)}

          :error ->
            send_runner(state, {:proposed, proc, ref, {:error, "Could not attach that file."}})
            {:noreply, state}
        end

      request["kind"] == "health" ->
        send_runner(state, {:proposed, proc, ref, {:ok, Loopyard.Health.summary(state.agent)}})
        {:noreply, state}

      request["kind"] == "agents" ->
        send_runner(state, {:proposed, proc, ref, {:ok, Loopyard.Health.others(state.agent)}})
        {:noreply, state}

      request["kind"] == "list" ->
        send_runner(
          state,
          {:proposed, proc, ref,
           {:ok,
            Loopyard.Actions.describe(
              action_agent(state),
              Session.available_models(state.kind, offered(state))
            )}}
        )

        {:noreply, state}

      true ->
        now = Loopyard.now()
        policy = Session.integrations(state.kind)[:approval_deadline]
        deadline = policy && policy.deadline(request, now)

        case Loopyard.Actions.plan(
               action_agent(state),
               request,
               Session.available_models(state.kind, offered(state))
             ) do
          planned when is_integer(deadline) and deadline <= now ->
            plan = with {:ok, plan} <- planned, do: plan, else: (_ -> nil)
            {:noreply, expire_proposal(state, proc, ref, plan)}

          {:error, why} ->
            send_runner(state, {:proposed, proc, ref, {:error, why}})
            {:noreply, state}

          {:ok, %{routine: true} = plan} when state.agent.auto_approve ->
            {state, reply} = carry_out(state, plan)

            told =
              case reply do
                {:ok, done?} -> {:ok, Loopyard.Actions.told(plan, done?)}
                {:error, why} -> {:error, why}
              end

            send_runner(state, {:proposed, proc, ref, told})
            state = decided(state, plan, match?({:ok, _}, reply), :auto)
            {:noreply, publish(state, true)}

          {:ok, plan} ->
            plan = Map.merge(plan, %{at: now, expires_at: deadline})
            generation = Loopyard.new_id()

            if deadline do
              Process.send_after(
                self(),
                {:proposal_expired, ref, generation},
                max(0, deadline - Loopyard.now())
              )
            end

            state = %{
              state
              | proposals:
                  Map.put(state.proposals, ref, %{
                    proc: proc,
                    plan: plan,
                    generation: generation
                  })
            }

            {:noreply, publish(state, true)}
        end
    end
  end

  def handle_cast({:runner, {:propose, proc, ref, _request}}, state) do
    send_runner(state, {:proposed, proc, ref, {:error, "That process is not this agent's own."}})
    {:noreply, state}
  end

  def handle_cast({:runner, {:gone, proc}}, %{proc: proc} = state),
    do: {:noreply, state |> gone() |> publish()}

  # The runner wrote input up to line `x`: those lines need not be kept.
  def handle_cast({:runner, {:taken, proc, x}}, %{proc: proc} = state) do
    state =
      if Enum.any?(state.reader.flying, fn {n, _} -> n <= x end),
        do: record(state, %{"k" => "taken", "x" => x}),
        else: state

    {:noreply, state}
  end

  # The end of a background command's output file, for whoever is looking
  # at its page. Nothing is kept: it goes straight to the screens.
  def handle_cast({:peek, tool}, %{proc: proc} = state) when is_binary(proc) do
    with true <- :background in Session.features(state),
         %{task: %{output_file: path, incarnation: i}}
         when is_binary(path) and i == state.agent.incarnation <-
           Transcript.get(state.transcript, "t:" <> tool) do
      send_runner(state, {:peek, proc, tool, path})
    end

    {:noreply, state}
  end

  def handle_cast({:peek, _tool}, state), do: {:noreply, state}

  def handle_cast({:runner, {:peeked, proc, tool, tail}}, %{proc: proc} = state) do
    Loopyard.broadcast("agent:" <> state.id, {:task_output, tool, tail})
    {:noreply, state}
  end

  # Something about a process that is not this agent's current one.
  def handle_cast({:runner, {:exited, proc, seq, _status, _tail}}, state) do
    send_runner(state, {:ack, proc, seq})
    {:noreply, state}
  end

  def handle_cast({:runner, {kind, proc, _, _}}, state)
      when kind == :output and proc != state.proc do
    send_runner(state, {:stop, proc})
    {:noreply, state}
  end

  def handle_cast(
        {:tools_status, machine, proc, connected},
        %{agent: %{machine_id: machine}, proc: proc, stopping: nil, move: nil} = state
      )
      when is_binary(proc) and is_boolean(connected) do
    state =
      observe_integrations(Recovery.connection(state, connected), %{
        kind: :tools_connection,
        connected: connected
      })

    {:noreply, publish(state, true)}
  end

  def handle_cast({:tools_status, _, _, _}, state), do: {:noreply, state}

  def handle_cast({:runner, _other}, state), do: {:noreply, state}

  def handle_cast(:sign_in_changed, state),
    do: {:noreply, state |> signed_in_again() |> publish()}

  def handle_cast(:attached, state) do
    state = reconcile(%{state | online: true})
    # What was written while the machine was away goes to the process that
    # kept running there, unless it is mid-turn: then it waits for the turn
    # to end, as it would have, and can still be taken back.
    state = if state.phase == :ready, do: flush_queue(state), else: state
    # Its account may have been signed in while it was away.
    {:noreply, state |> signed_in_again() |> publish()}
  end

  def handle_cast(:detached, state),
    do:
      {:noreply,
       publish(
         away(%{state | online: false, link_dropped: state.link_dropped or state.proc != nil})
       )}

  # A machine that has only just gone, or has not yet come back after
  # Loopyard started, is most likely on its way: for a moment it is said to
  # be reconnecting, and only after that to be offline.
  @settle 20_000

  defp away(%{online: false} = state) do
    Process.send_after(self(), :settled, @settle + 100)
    %{state | away: System.monotonic_time(:millisecond)}
  end

  defp away(state), do: state

  defp settling?(%{online: false, away: at}) when is_integer(at),
    do: System.monotonic_time(:millisecond) - at < @settle

  defp settling?(_state), do: false

  # --- timers ---

  # How long after a limit's reset the agent goes on: the reset is the
  # service's, and a moment past it the first try is not refused again.
  defp wait_slack, do: Application.get_env(:loopyard, :wait_slack, 60_000)

  # Refused at a limit and not yet waited for: it waits for the reset Claude
  # named, or, refused again after going on by itself, a little longer each
  # time (`retry/0`), then gives up. An entry of its record, so a restart
  # keeps it; the person can say not to wait.
  defp retry,
    do:
      Application.get_env(:loopyard, :wait_retry, [
        60_000,
        120_000,
        240_000,
        600_000,
        600_000,
        600_000
      ])

  @stale_reset 10 * 60_000

  defp start_wait(%{reader: %{limited: %{resets: resets}, waiting_until: nil} = r} = state)
       when r.refusals > r.wait_seen and not r.wait_stopped do
    now = Loopyard.now()

    cond do
      # The reset Claude named; one just past goes on now. One long past is
      # an old refusal read back from the record (a limit hit before waits
      # were kept): nobody is waiting on it, and going on would spend.
      is_integer(resets) and not r.resumed and resets > now - @stale_reset ->
        record(state, note("wait", %{"until" => max(resets, now - wait_slack()), "try" => 0}))

      # Refused again after going on: soon, then less often.
      r.resumed and r.wait_tries < length(retry()) ->
        until = now + Enum.at(retry(), r.wait_tries) - wait_slack()
        record(state, note("wait", %{"until" => until, "try" => r.wait_tries + 1}))

      true ->
        state
    end
  end

  defp start_wait(state), do: state

  # The timer for the wait in the record, set once.
  defp arm_wait(%{reader: %{waiting_until: nil}, wait: {_, ref}} = state) do
    Process.cancel_timer(ref)
    %{state | wait: nil}
  end

  defp arm_wait(%{reader: %{waiting_until: until}, wait: wait} = state)
       when is_integer(until) do
    case wait do
      {^until, _} ->
        state

      _ ->
        if wait, do: Process.cancel_timer(elem(wait, 1))
        after_ms = max(until + wait_slack() - Loopyard.now(), 0)

        %{state | wait: {until, Process.send_after(self(), {:wait_over, until}, after_ms)}}
        |> tick_wait()
    end
  end

  defp arm_wait(state), do: state

  # A wait's card counts down from what the server says the time is: told
  # once a minute, and as the wait starts or the server does.
  defp tick_wait(%{reader: %{waiting_until: until}} = state) when is_integer(until),
    do:
      apply_op(
        {:patch, "wait:#{until}", %{now: Loopyard.now(), ends: until + wait_slack()}},
        state
      )

  defp tick_wait(state), do: state

  @impl true
  def handle_info({:wait_over, until}, %{reader: %{waiting_until: until}} = state) do
    state =
      %{state | wait: nil}
      |> record(note("wait_over", %{"until" => until, "how" => "resumed"}))
      |> say(Protocol.user(Handoff.resume_prompt()), %{"ly" => "resume"})

    {:noreply, publish(state)}
  end

  def handle_info({:wait_over, _until}, state), do: {:noreply, state}

  def handle_info({:proposal_expired, ref, generation}, state) do
    case Map.pop(state.proposals, ref) do
      {%{generation: ^generation, proc: proc, plan: plan}, rest} ->
        {:noreply, expire_proposal(%{state | proposals: rest}, proc, ref, plan)}

      _ ->
        {:noreply, state}
    end
  end

  def handle_info({:message_result, proc, ref, result}, %{proc: proc} = state) do
    if state.receipts[ref] == "pending" do
      state = message_receipt(state, ref, result)
      reply = AgentMessages.reply(result)
      send_runner(state, {:proposed, proc, ref, reply})

      case reply do
        {:ok, _} ->
          {:noreply, state}

        {:error, text} ->
          {:noreply, state |> record(note("error", %{"text" => text})) |> publish(true)}
      end
    else
      {:noreply, state}
    end
  end

  def handle_info({:repair_tools, proc}, %{proc: proc, tools_connected: false} = state) do
    case Recovery.automatic(state) do
      :attempt -> {:noreply, state |> repair_tools(:targeted) |> publish(true)}
      :defer -> {:noreply, %{state | repair: :deferred}}
      :skip -> {:noreply, state}
    end
  end

  def handle_info({:repair_timeout, proc, ref}, %{proc: proc, repair: ref} = state)
      when not is_nil(ref) do
    {:noreply, publish(%{state | repair: nil, requests: Map.delete(state.requests, ref)}, true)}
  end

  def handle_info({:protocol_timeout, proc, id}, %{proc: proc, delayed: id} = state),
    do: {:noreply, state}

  # The first request to a new process went unanswered, and it has said
  # nothing at all since it started: it hangs. It is stopped, and its end
  # counts as the version not starting. (Not while its machine is away, or
  # while the version is still being fetched there.)
  def handle_info({:protocol_timeout, proc, id}, %{proc: proc, phase: :starting} = state)
      when is_map_key(state.requests, id) do
    if on_machine?(state) and state.online,
      do: {:noreply, state |> stop_process(:hung) |> publish(true)},
      else: {:noreply, state}
  end

  # It has said something, but not answered the first request: slow, not
  # broken. Said calmly, and waited for as long again; then said plainly,
  # and nothing is rolled back.
  def handle_info({:protocol_timeout, proc, id}, %{proc: proc} = state)
      when :erlang.map_get(id, state.requests) == :initialize do
    name = Session.integrations(kind(state)).cli
    Process.send_after(self(), {:hello_late, proc, id}, hello_ms())

    text =
      "#{name} is still starting on this machine. It is slow rather than broken, so Loopyard is waiting for it."

    {:noreply, state |> record(note("harness", %{"text" => text})) |> publish(true)}
  end

  def handle_info({:hello_late, proc, id}, %{proc: proc} = state)
      when is_map_key(state.requests, id) do
    name = Session.integrations(kind(state)).cli
    minutes = div(2 * hello_ms(), 60_000)
    waited = if minutes > 0, do: "in #{minutes} minutes", else: "yet"

    text =
      "#{name} started but has not answered #{waited}. Nothing was rolled back: " <>
        "try again, or look at the machine."

    {:noreply,
     state
     |> Map.put(:delayed, id)
     |> record(note("error", %{"text" => text, "stops" => "Not answering"}))
     |> publish(true)}
  end

  def handle_info({:hello_late, _proc, _id}, state), do: {:noreply, state}

  def handle_info({:prove, proc}, %{proc: proc} = state) do
    {:noreply, if(alive?(state), do: prove(state, true), else: state)}
  end

  def handle_info({:prove, _proc}, state), do: {:noreply, state}

  def handle_info({:protocol_timeout, proc, id}, %{proc: proc} = state) do
    case state.requests[id] do
      nil ->
        {:noreply, state}

      _ ->
        # A missing protocol reply is actionable. A silent turn alone isn't.
        # Keep the turn, permissions and unsent text exactly where they are.
        state = %{state | delayed: id}
        text = "The agent has not confirmed a request. Check the connection in Agent settings."

        :telemetry.execute([:loopyard, :inference, :timeout], %{count: 1}, %{
          agent_id: state.id,
          provider: state.kind
        })

        {:noreply, state |> record(note("error", %{"text" => text})) |> publish(true)}
    end
  end

  def handle_info(:settled, state), do: {:noreply, publish(state)}

  # Once a minute the screens hear the last ten minutes of steps (and only
  # then): the bars move a minute at a time.
  def handle_info(:minute, state) do
    schedule_minute()
    state = tick_wait(state)
    cutoff = minute() - 11
    steps = Map.reject(state.steps, fn {m, _} -> m < cutoff end)
    timed? = Enum.any?(state.proposals, fn {_, p} -> is_integer(p.plan[:expires_at]) end)
    state = %{state | steps: steps, activity: activity(steps)} |> move_to_fleet() |> ask_turn()
    # How long a machine is still waited for goes on, too.
    {:noreply, publish(state, timed? or match?({:machine, _}, stage_now(state)))}
  end

  def handle_info(:flush, state) do
    items =
      state.dirty
      |> Enum.flat_map(&List.wrap(Transcript.get(state.transcript, &1)))
      |> Enum.sort_by(& &1.pos)

    if items != [], do: Loopyard.broadcast("agent:" <> state.id, {:agent_items, state.id, items})
    {:noreply, %{state | dirty: MapSet.new(), flush: nil}}
  end

  def handle_info(:ack, state) do
    # Only what is in the record: the runner keeps the rest until it is.
    if state.proc && Log.kept?(), do: send_runner(state, {:ack, state.proc, state.seq})
    {:noreply, %{state | ack: nil}}
  end

  def handle_info(:write_again, state) do
    case Log.flush(state.log) do
      :ok ->
        Logger.info("agent #{state.id}: its record is written again")
        {:noreply, schedule_ack(state)}

      {:error, _} ->
        Process.send_after(self(), :write_again, @write_again_ms)
        {:noreply, state}
    end
  end

  def handle_info({:timeout, timer, :interrupt}, %{interrupt: timer} = state),
    do: {:noreply, publish(%{state | interrupt: :delayed})}

  # A move to another machine has its own time for this, and does not take
  # the process to have ended (`stop_again/1`).
  def handle_info({:stop_timeout, _proc}, %{move: %{stage: stage, machine: %{}}} = state)
      when stage in [:stopping, :cancelling],
      do: {:noreply, state}

  def handle_info({:stop_timeout, proc}, %{proc: proc, phase: :stopping} = state),
    do: {:noreply, state |> gone() |> publish()}

  # A move to another machine, as it is carried (`Loopyard.Moves.start/2`).
  def handle_info(
        {:move_event, id, event},
        %{move: %{machine: %{"id" => id}, stage: stage}} = state
      )
      when stage in [:carrying, :paused, :placing] do
    state =
      case event do
        {:progress, progress} -> carried(state, progress)
        {:done, result} -> arrive(state, result)
        {:failed, line} -> stay(state, line)
      end

    {:noreply, publish(state, true)}
  end

  # The process carrying it ended without a word: as if it had failed.
  def handle_info(
        {:DOWN, _ref, :process, pid, reason},
        %{move: %{task: pid, stage: stage, machine: plan}} = state
      )
      when stage in [:carrying, :paused, :placing] and reason != :normal do
    Moves.put_back(plan)
    {:noreply, state |> stay("It stopped unexpectedly on the way.") |> publish(true)}
  end

  def handle_info(
        {:pause_timeout, ref},
        %{pause: %{ref: ref, stage: :stopping}, move: %{machine: %{}}} = state
      ),
      do: {:noreply, state}

  def handle_info({:pause_timeout, ref}, %{pause: %{ref: ref, stage: :stopping}} = state),
    do: {:noreply, state |> gone() |> publish()}

  def handle_info({:pause_timeout, ref}, %{pause: %{ref: ref} = pause} = state),
    do: {:noreply, state |> pause_do(Pause.timeout(pause, pause_leave?(state))) |> publish()}

  def handle_info({:pause_check, ref}, %{pause: %{ref: ref} = pause} = state),
    do: {:noreply, state |> pause_do(Pause.recheck(pause, pause_going?(state))) |> publish()}

  # A stage took as long as it may (`Loopyard.Moves.Stage`).
  def handle_info({:move_timeout, ref, stage}, %{move: %{ref: ref, stage: stage}} = state) do
    kind = kind_of(state.move)
    # The carrying is given its time from when it last said something.
    quiet = Loopyard.now() - state.move.heard
    left = Stage.timeout(kind, stage) - quiet

    if Stage.carries?(stage) and left > 0 do
      Process.send_after(self(), {:move_timeout, ref, stage}, left)
      {:noreply, state}
    else
      {:noreply, state |> too_long(kind, stage) |> publish(true)}
    end
  end

  # It has not said that it ended: told again, for as long as it is waited for.
  def handle_info({:stop_again, ref}, %{move: %{ref: ref}} = state) do
    if state.online, do: send_runner(state, {:stop, state.proc})
    {:noreply, stop_again(state)}
  end

  def handle_info(:move_turn, state), do: {:noreply, state |> its_turn() |> publish(true)}

  def handle_info(
        {:move_timeout, ref, stage},
        %{move: nil, move_wanted: %{ref: ref, stage: stage, plan: plan}} = state
      ) do
    state = state |> over(:put_back) |> not_moved(plan, Stage.late(:machine, stage, plan))
    {:noreply, publish(state, true)}
  end

  def handle_info(_other, state), do: {:noreply, state}

  # Only live, accepted output enters here. Replaying the durable notes
  # must never publish an old outage as a new one.
  defp observe_integrations(state, id) when is_binary(id),
    do: observe_integrations(state, Transcript.get(state.transcript, id) || %{})

  defp observe_integrations(state, item) do
    checks = Session.integrations(state.kind).checks
    # Include the monitor's verdict only for observers, never in the transcript.
    observed = Map.put(item, :tools_connected, state.tools_connected)
    {down, events} = IntegrationHealth.observe(checks, state.integration_down, observed)

    Enum.reduce(events, %{state | integration_down: down}, fn {check, result}, state ->
      status = if result == :recovered, do: :recovered, else: :failed

      :telemetry.execute([:loopyard, :inference, :integration], %{count: 1}, %{
        agent_id: state.id,
        provider: state.kind,
        check: check,
        status: status
      })

      state = Recovery.transition(state, check, result)
      Loopyard.broadcast("agent:" <> state.id, {:agent_view, state.id})

      case result do
        {:error, text} -> record(state, note("error", %{"text" => text}))
        :recovered -> state
      end
    end)
  end

  # --- a line from the process ---

  defp take_output(state, proc, seq, line) do
    entry =
      case Session.decode(state.kind, line) do
        {:ok, %{} = message} ->
          %{
            "k" => "out",
            "i" => state.agent.incarnation,
            "s" => seq,
            "m" => Artifacts.externalize(state.id, Session.incoming(message, proc))
          }

        _ ->
          raw_entry(state, seq, line)
      end

    # Its first line is what says the process is up.
    up? = state.phase == :starting
    # Codex gives us the new session id on this very first line. Decide
    # whether it needs the earlier conversation before recording that id.
    fresh? = state.agent.session_id == nil
    state = %{state | seq: seq, phase: if(up?, do: :ready, else: state.phase)}

    # Partial text is shown as it arrives but not kept: the finished message
    # that follows says the same thing in one line.
    state =
      case entry do
        %{"m" => %{"type" => "stream_event"}} -> fold(state, entry)
        _ -> record(state, entry)
      end

    state =
      if up?,
        do:
          state
          |> schedule_prove()
          |> rebuild_prompt(fresh?)
          |> pause_started()
          |> flush_queue()
          |> moved_and_started(),
        else: state

    {state, entry}
  end

  defp raw_entry(state, seq, line) do
    %{
      "k" => "raw",
      "i" => state.agent.incarnation,
      "s" => seq,
      "line" => String.slice(line, 0, 4_000)
    }
  end

  # The line could not be read. Keep what it said as text, say that it was
  # set aside, and go on from the next. The state is what it was before the
  # line (a failed step leaves nothing half done), except that it is taken.
  defp set_aside(state, seq, line, error, stacktrace) do
    Logger.error(
      "agent #{state.id}: line #{seq} set aside: " <>
        Exception.format(:error, error, stacktrace)
    )

    state = %{state | seq: seq}

    try do
      state
      |> record(raw_entry(state, seq, line))
      |> record(
        note("error", %{
          "text" => "A line from the agent could not be read and was set aside.",
          "detail" => Exception.message(error) |> String.slice(0, 300)
        })
      )
    rescue
      # Even the record refused it: the line is still taken, or it comes again.
      _ -> state
    end
  end

  # --- the record ---

  # Write an entry to the record, then act on what it means.
  defp record(state, entry) do
    n = state.n + 1
    entry = Map.merge(entry, %{"n" => n, "t" => Loopyard.now()})
    held? = not Log.kept?()

    # Not written (the disk is full): held here, tried again, and not
    # acknowledged to its machine until it is.
    with {:error, reason} when not held? <- Log.append(state.log, entry) do
      Logger.error("agent #{state.id}: its record cannot be written (#{inspect(reason)}); held")
      Process.send_after(self(), :write_again, @write_again_ms)
    end

    state = if Log.activity?(entry), do: %{state | at: entry["t"]}, else: state
    fold(%{state | n: n}, entry)
  end

  defp fold(state, entry) do
    model_out = state.reader.model_out
    {reader, ops} = Reader.read(state.reader, entry)

    state =
      if reader.capabilities != state.reader.capabilities do
        Loopyard.broadcast("agent:" <> state.id, {:agent_view, state.id})

        %{
          state
          | models: Reader.models(reader),
            effort_now: reader.capabilities["effort"]
        }
        |> heard_models()
      else
        state
      end

    state = Enum.reduce(ops, %{state | reader: reader}, &apply_op/2)

    with {family, resets} <- reader.model_out,
         true <- reader.model_out != model_out,
         do: Loopyard.Accounts.model_out(state.agent.account_id, family, resets)

    %{state | steps: count(state.steps, entry, ops)} |> start_wait() |> arm_wait()
  end

  defp minute, do: div(System.system_time(:second), 60)

  defp schedule_minute do
    ms = 60_000 - rem(System.system_time(:millisecond), 60_000) + 50
    Process.send_after(self(), :minute, ms)
  end

  # The last ten minutes, oldest first, the one just ended last.
  defp activity(steps) do
    now = minute()
    for m <- (now - 10)..(now - 1)//1, do: Map.get(steps, m, 0)
  end

  defp note(event, fields), do: Map.merge(%{"k" => "note", "e" => event}, fields)

  defp apply_op({:put, item} = op, state),
    do: state |> Map.put(:doing, doing(item) || state.doing) |> changed(op, item.id)

  defp apply_op({:patch, id, %{status: _, output: _, images: _}} = op, state),
    do: state |> changed(op, id) |> observe_integrations(id)

  defp apply_op({:patch, id, _fields} = op, state), do: changed(state, op, id)
  defp apply_op({:merge, id, _key, _fields} = op, state), do: changed(state, op, id)
  defp apply_op({:move, id} = op, state), do: changed(state, op, id)
  defp apply_op({:rewind, id, _note} = op, state), do: changed(state, op, id)

  defp apply_op({:turn, :open}, %{phase: :ready} = state),
    do: %{state | phase: :working, since: state.since || Loopyard.now(), doing: nil}

  defp apply_op({:turn, :open}, state), do: %{state | since: state.since || Loopyard.now()}

  # An idle refusal can reach us just after the previous result.
  defp apply_op(:flush_if_ready, %{phase: :ready} = state), do: flush_queue(state)

  defp apply_op({:turn, :closed}, state) do
    state = if alive?(state), do: prove(state, true), else: state
    state = if state.phase == :working, do: %{state | phase: :ready}, else: state
    state = %{state | doing: nil, since: nil, interrupt: nil}
    # What was typed while the turn ran goes now.
    if alive?(state),
      do: state |> keep_active_at() |> turn_closed() |> flush_queue() |> move_to_fleet(),
      else: state
  end

  # A forked session (after a rewind) comes with an id of its own: from
  # then on that is the one resumed, from its end.
  defp apply_op({:session, id}, state),
    do:
      if(state.agent.session_id == id and state.agent.resume_at == nil,
        do: state,
        else: save(state, %{state.agent | session_id: id, resume_at: nil})
      )

  defp apply_op({:model, nil}, state),
    do: %{
      state
      | model_now: nil,
        models: [],
        effort_now: nil,
        version_now: nil,
        meter: %{},
        delayed: nil,
        requests: %{}
    }

  defp apply_op({:model, model}, state), do: %{state | model_now: model}

  # It came up on this version: one that works once it has shown it does.
  defp apply_op({:version, version}, state),
    do: prove(%{state | version_now: version}, state.proven) |> said_after_move(version)

  defp apply_op({:meter, fields}, state), do: %{state | meter: Map.merge(state.meter, fields)}

  defp apply_op({:limits, info}, state) do
    Accounts.observe(state.agent.account_id, info)
    state
  end

  defp apply_op({:response, request_id, subtype, body}, state) do
    {kind, requests} = Map.pop(state.requests, request_id)

    state = %{
      state
      | requests: requests,
        delayed: if(state.delayed != request_id, do: state.delayed)
    }

    case kind do
      :repair when state.repair == request_id and subtype == "error" ->
        publish(%{state | repair: nil}, true)

      {:control, _, _} when subtype == "error" ->
        state
        |> record(
          note("error", %{
            "text" => "The agent declined the setting. The previous selection is still shown."
          })
        )
        |> publish(true)

      {:control, key, :read_back} ->
        state |> ask(:settings, {:control, key, :ack}) |> publish(true)

      {:control, _, _} ->
        publish(state, true)

      {:effort, was, wanted} when subtype == "error" and state.agent.effort == wanted ->
        state
        |> save(%{state.agent | effort: was})
        |> record(note("error", %{"text" => "The agent declined the effort change."}))
        |> publish(true)

      :stop_task when subtype == "error" ->
        state
        |> record(note("error", %{"text" => "The harness could not stop this task."}))
        |> publish(true)

      :initialize ->
        applied(%{state | models: with([] <- Capabilities.models(body), do: state.models)})

      # Refused: still on the model in force, and the setting says so again.
      {:model, was, wanted} when subtype == "error" and state.agent.model == wanted ->
        now = body["model"] || state.model_now

        state
        |> save(%{state.agent | model: was})
        |> Map.put(:model_now, now)
        |> record(
          note("model_refused", %{"wanted" => wanted, "now" => now, "why" => body["error"]})
        )
        |> publish(true)

      # A model may not take the effort the last one did: ask what holds now.
      kind
      when kind in [:model, :effort] or (is_tuple(kind) and elem(kind, 0) in [:model, :effort]) ->
        applied(state)

      :settings ->
        case body do
          %{"applied" => %{"effort" => effort}} when effort != state.effort_now ->
            # Not part of the status, so the screens are told here.
            Loopyard.broadcast("agent:" <> state.id, {:agent_view, state.id})
            %{state | effort_now: effort}

          _ ->
            state
        end

      :context ->
        %{state | meter: Map.merge(state.meter, Capabilities.context(body))}

      _ ->
        state
    end
  end

  # Keep historical questions readable, but never leave a live request
  # waiting for an editor the current session cannot offer.
  defp apply_op({:ask, rid}, state) do
    case Transcript.get(state.transcript, "ask:" <> rid) do
      %{kind: :question} ->
        if :questions in Session.features(state),
          do: state,
          else:
            tell(state, Protocol.deny(rid, "This session cannot display questions. Ask in chat."))

      %{kind: :permission, status: :open} = item ->
        settled(state, item)

      _ ->
        state
    end
  end

  defp apply_op({:auto_answer, rid, input}, state),
    do: tell(state, Protocol.allow(rid, input))

  defp apply_op({:unsupported, request_id}, state),
    do: tell(state, Protocol.unsupported(request_id))

  defp apply_op(_other, state), do: state

  # A request the shared settings answer (`Loopyard.AgentSettings`): reading
  # and measuring, and what the person said to always allow or refuse. Live
  # only (replay never calls this), and written into the record as the
  # settings' answer, so the conversation read again shows what happened then.
  #
  # A message to another agent is the person's to send, whatever is set.
  # Claude Code's own safety check is too, unless this agent never asks: then
  # it is answered as it is where the machine's settings bypass permissions
  # (`Loopyard.Claude.Approvals`).
  defp settled(state, item, by \\ %{"ly" => "settings"})

  defp settled(state, %{messaging: module}, _by) when not is_nil(module), do: state

  defp settled(state, item, by) do
    never_ask? = never_ask?(state, item)

    if item[:safety] == true and not never_ask?,
      do: state,
      else: by_settings(state, item, never_ask?, by)
  end

  # A session put in Plan mode keeps to it: leaving the plan is asked.
  defp never_ask?(state, item),
    do:
      state.agent.never_ask == true and item.tool != "ExitPlanMode" and
        state.reader.capabilities["permission"] != "plan"

  defp by_settings(state, item, never_ask?, by) do
    case Loopyard.AgentSettings.decide(kind(state), item.tool, item.input, never_ask?) do
      :allow ->
        tell(state, Protocol.allow(item.request_id, item.input), by)

      :refuse ->
        tell(
          state,
          Protocol.deny(item.request_id, "Loopyard's settings for coding agents refuse this."),
          %{"ly" => "settings"}
        )

      :ask ->
        state
    end
  end

  # Ask Claude what it will use for its next message: the effort in force
  # is its to say (a default, a model without effort, a cap).
  defp apply_effort(state, effort) do
    was = state.agent.effort
    state = save(state, %{state.agent | effort: effort})

    state =
      ask(state, {:effort, effort}, {:effort, was, effort})

    {:reply, :ok, publish(state, true)}
  end

  defp applied(state),
    do:
      if(:effort in Session.features(state),
        do: ask(state, :settings, :settings),
        else: state
      )

  defp changed(state, op, id),
    do: %{
      state
      | transcript: Transcript.change(state.transcript, op),
        dirty: MapSet.put(state.dirty, id)
    }

  # After a turn: move a drain along, and ask how full the context is.
  defp turn_closed(%{move: %{stage: :interrupting}} = state), do: drain(state)

  defp turn_closed(%{move: %{stage: :draining} = move} = state),
    do: stop_for_move(%{state | move: %{move | drained: true}})

  defp turn_closed(%{pause: %{stage: stage} = pause} = state)
       when stage in [:finishing, :interrupting, :noting],
       do: pause_do(state, Pause.turn_closed(pause, pause_going?(state)))

  defp turn_closed(state),
    do:
      if(:usage in Session.features(state),
        do: ask(state, :context, :context),
        else: state
      )

  # --- writing to Claude ---

  # With the person's message, what has gone past a line since Claude was
  # last told (its machine's disk, its account's week): said once, quietly
  # in the conversation, never every turn.
  defp tell_health(state) do
    alarms = Loopyard.Health.alarms(state.agent)
    new = Enum.reject(alarms, fn {key, _} -> key in state.told end)
    state = %{state | told: Enum.map(alarms, &elem(&1, 0))}

    case Loopyard.Health.note(new) do
      nil -> state
      note -> say(state, Protocol.user(note), %{"ly" => "health"})
    end
  end

  # Asked of the machines themselves, not of what this server last heard: a
  # link can have dropped a moment ago.
  # A message from the person, sent: saved, and handed to Claude.
  defp deliver(text, images, by, state, how \\ :as_session) do
    extra = by_extra(by)

    # Files that are only saved come last, so the note's names after the
    # files in the message are those saved-only ones (`Uploads.carried/2`).
    images = Enum.sort_by(images, &Loopyard.Attachments.saved_only?/1)
    dir = Uploads.dir(state.agent)

    # With no folder on its machine, a file Claude cannot take inline has
    # nowhere to go.
    images =
      if dir, do: images, else: Enum.reject(images, &Loopyard.Attachments.saved_only?/1)

    # A picture the message is about is the conversation's already: it is
    # not kept again as a file given.
    saved =
      Uploads.keep(state.id, dir, Enum.reject(images, &Loopyard.Inference.About.about?/1))

    message = Protocol.user(text, images, saved)
    state = spoken(%{state | at: Loopyard.now()}, extra["by"])

    # Only a steering-capable session can take another message mid-turn.
    # Keep the rest in the durable queue until this turn or handoff ends.
    # `:hold`: kept in the durable queue whatever the session could take.
    # Held for an update of its machine: kept the same way, and delivered
    # once the agent is picked up.
    delivery =
      if how == :hold or Pause.holds?(state.pause),
        do: :queue,
        else: Session.delivery(state)

    state =
      case delivery do
        :queue ->
          record(state, Map.put(stored(state, message, extra), "d", false))

        :steer ->
          if alive?(state),
            do: say(state, Map.put(message, "steer_id", state.n + 1), extra),
            else: record(state, Map.put(stored(state, message, extra), "d", false))

        :send ->
          say(state, message, extra)
      end

    {:reply, :ok, publish(state)}
  end

  defp alive?(state),
    do:
      state.proc != nil and state.phase in [:ready, :working] and
        Machines.attached?(state.agent.machine_id)

  # A message for Claude that must not be lost: recorded first, sent now if a
  # process is up, otherwise kept and sent as soon as one is.
  defp spoken(%{agent: %{spoke: by}} = state, by), do: state

  defp spoken(state, by) when is_binary(by), do: save(state, %{state.agent | spoke: by})
  defp spoken(state, _by), do: state

  # What it waits on a person for, oldest first, each with an id of its own
  # and what it asks in a line or two (`Loopyard.Alerts`).
  defp asking(state) do
    asks =
      for id <- state.reader.asks,
          %{} = item <- [Transcript.get(state.transcript, "ask:" <> id)],
          do: {item[:at] || 0, %{id: id, text: ask_words(item)}}

    proposals =
      for {ref, %{plan: plan, generation: generation}} <- state.proposals,
          do: {plan[:at] || 0, %{id: "#{ref}.#{generation}", text: plan.title}}

    (asks ++ proposals)
    |> Enum.sort_by(fn {at, ask} -> {at, ask.id} end)
    |> Enum.map(&elem(&1, 1))
  end

  defp ask_words(%{kind: :question, questions: [%{"question" => text} | _]}) when is_binary(text),
    do: String.slice(text, 0, 300)

  defp ask_words(%{kind: :permission, tool: tool, input: input} = item) do
    what = item[:description] || step_words(tool, input) || "Use #{tool}"
    "Allow this? " <> String.slice(what, 0, 300)
  end

  defp ask_words(_item), do: "It has a question for you."

  # The question Claude is waiting on, if any: its request and what it asks.
  defp open_question(state) do
    Enum.find_value(state.reader.asks, fn request_id ->
      case Transcript.get(state.transcript, "ask:" <> request_id) do
        %{status: :open, kind: :question, questions: [_ | _] = questions} = item
        when not is_map_key(item, :parent) or is_nil(item.parent) ->
          {request_id, questions}

        _ ->
          nil
      end
    end)
  end

  # The session was checked just before this write. If the link disappears
  # now, only this same process may collect the numbered line on reconnect.
  defp say(state, message, %{"native" => true} = extra) do
    entry = Map.put(stored(state, message, extra), "d", true)
    write(state, entry, Session.encode(state.kind, message, state.proc))
  end

  defp say(state, message, extra) do
    stored = stored(state, message, extra)

    if alive?(state),
      do:
        state
        |> send_files(message)
        |> write(Map.put(stored, "d", true), Session.encode(state.kind, message, state.proc)),
      else: state |> record(Map.put(stored, "d", false)) |> maybe_start()
  end

  # What a rewind to before message `n` takes back, for the page to show and
  # for Claude to be told.
  defp rewind_scope(state, n) do
    case Transcript.from(state.transcript, "u:#{n}") do
      [] ->
        nil

      [start | _] = gone ->
        gone = Enum.reject(gone, & &1[:gone])
        tools = Enum.filter(gone, &(&1.kind == :tool))

        files =
          for %{name: name, input: %{"file_path" => path}} <- tools,
              name in ~w(Edit Write MultiEdit NotebookEdit),
              uniq: true,
              do: path

        %{
          text: start.text,
          since: start[:at],
          yours: Enum.count(gone, &(&1.kind == :user)),
          theirs: Enum.count(gone, &(&1.kind != :user)),
          steps: length(tools),
          commands: Enum.count(tools, &(&1.name == "Bash")),
          files: files
        }
    end
  end

  # Who sent it (a person's id, never their name), and the stamp it was
  # sent with, as the entry keeps them.
  defp by_extra(%{} = extra), do: extra
  defp by_extra(by) when is_binary(by), do: %{"by" => by}
  defp by_extra(_by), do: %{}

  defp stored(state, message, extra),
    do: Map.merge(%{"k" => "in", "m" => Artifacts.externalize(state.id, message)}, extra)

  # A line that only means something to the process that is up now (an answer,
  # an interrupt). With no process it is dropped.
  defp tell(state, message, extra \\ %{}) do
    if alive?(state),
      do:
        write(
          state,
          Map.merge(extra, %{"k" => "in", "m" => message, "d" => true}),
          Session.encode(state.kind, message, state.proc)
        ),
      else: state
  end

  # One line for the process's stdin. It is numbered and recorded before it is
  # sent, and the reader keeps it (`flying`) until the runner says it wrote it.
  # A link can die under a line without anyone noticing, so being sent proves
  # nothing: whenever the runner comes back everything still flying is sent
  # again, and the runner writes each number once.
  defp write(state, entry, line) do
    x = state.reader.input + 1
    state = record(state, Map.put(entry, "x", x))
    send_runner(state, {:input, state.proc, x, line})
    state
  end

  defp resend(state) do
    for {x, {_back, message}} <- Enum.sort(state.reader.flying) do
      message = Artifacts.inline(state.id, message)
      send_files(state, message)

      send_runner(
        state,
        {:input, state.proc, x, Session.encode(state.kind, message, state.proc)}
      )
    end

    state
  end

  defp repair_tools(state, :targeted) do
    {id, message} = Session.integrations(state.kind).recovery.request()
    Process.send_after(self(), {:repair_timeout, state.proc, id}, 30_000)
    tell(%{state | repair: id, requests: Map.put(state.requests, id, :repair)}, message)
  end

  defp repair_tools(state, {:command, command, _}) do
    ref = make_ref()
    Process.send_after(self(), {:repair_timeout, state.proc, ref}, 30_000)
    say(%{state | repair: ref}, Protocol.user(command), %{"ly" => "reconnect", "native" => true})
  end

  defp tracked(state, {request_id, message}, kind) do
    if is_tuple(kind) and elem(kind, 0) in [:control, :model, :effort] do
      Process.send_after(self(), {:protocol_timeout, state.proc, request_id}, 25_000)
    end

    tell(%{state | requests: Map.put(state.requests, request_id, kind)}, message)
  end

  # A request to the CLI whose answer is expected.
  defp ask(state, operation, kind) do
    if alive?(state) do
      # The runner accepts only consecutive input numbers. Repair any gap
      # before Stop, even if the link hasn't reconnected to trigger resend.
      if kind == :interrupt, do: resend(state)
      tracked(state, Session.request(state.kind, operation), kind)
    else
      state
    end
  end

  # How long a new process has to answer the first thing said to it. One
  # that has its version on the machine, and has said nothing at all by
  # then, hangs; one that has said something is slow (`{:hello_late, …}`).
  # Long, for a machine under heavy load.
  @doc false
  def hello_ms, do: Application.get_env(:loopyard, :hello_ms, 180_000)

  # The first thing said to a new process. Its answer lists the models, and is
  # the line that shows the process is up.
  defp hello(state) do
    {request_id, message} = Session.initialize(state.kind)
    Process.send_after(self(), {:protocol_timeout, state.proc, request_id}, hello_ms())

    write(
      %{state | requests: Map.put(state.requests, request_id, :initialize)},
      %{"k" => "in", "m" => message, "d" => true},
      Session.encode(state.kind, message, state.proc)
    )
  end

  # What people said while no process was up (the reader's `pending`) goes to
  # the one that now is, oldest first.
  defp flush_queue(%{move: %{stage: stage}} = state)
       when stage in [:draining, :interrupting, :finishing, :stopping] or
              stage in [:cancelling, :carrying, :paused, :placing],
       do: state

  defp flush_queue(%{pause: %{stage: stage}} = state) when stage != :starting, do: state

  defp flush_queue(state) do
    if Machines.attached?(state.agent.machine_id), do: hand_over(state), else: state
  end

  # Everything waiting goes as one message, so Claude takes it in one turn
  # however many times the person pressed send.
  defp hand_over(%{reader: %{steers: steers}} = state) when map_size(steers) > 0, do: state

  defp hand_over(state) do
    case Enum.sort(state.reader.pending) do
      [] ->
        state

      waiting ->
        message =
          Artifacts.inline(state.id, waiting |> Enum.map(&elem(&1, 1)) |> Reader.together())

        state
        |> send_files(message)
        |> write(
          %{"k" => "sent", "of" => Enum.map(waiting, &elem(&1, 0))},
          Session.encode(state.kind, message, state.proc)
        )
    end
  end

  defp send_runner(state, term), do: Machines.send_to(state.agent.machine_id, term)

  # What an approved proposal changes, done the way the settings column does
  # it: `{state, {:ok, true}}`, or `{state, {:error, why}}`. A confirm changes
  # nothing here; its agent does the thing.
  defp action_agent(state), do: Map.put(state.agent, :inference, Session.snapshot(state))

  defp carry_out(state, %{change: :restart}) do
    if alive?(state) and is_nil(state.move) and is_nil(state.stopping),
      do: {state, {:ok, true}},
      else: {state, {:error, "This agent is no longer available to restart."}}
  end

  defp carry_out(state, %{change: nil}), do: {state, {:ok, true}}

  defp carry_out(state, %{change: {:update, fields}}),
    do: done(handle_call({:update, fields}, nil, state))

  defp carry_out(state, %{change: {:model, model}}),
    do: done(handle_call({:model, model}, nil, state))

  defp carry_out(state, %{change: {:effort, effort}}),
    do: done(handle_call({:effort, effort}, nil, state))

  defp carry_out(state, %{change: {:move, to}}),
    do: done(handle_call({:move, to, :drain}, nil, state))

  defp done({:reply, :ok, state}), do: {state, {:ok, true}}
  defp done({:reply, {:error, why}, state}), do: {state, {:error, why}}

  defp message_receipt(state, ref, result) do
    record(
      put_in(state.receipts[ref], result),
      note("delivery", %{"proc" => state.proc, "ref" => ref, "result" => result})
    )
  end

  # Record the change and who decided it. Only routine changes can be automatic.
  defp decided(state, plan, approved?, by) do
    record(
      state,
      note("decided", %{
        "title" => plan.title,
        "rows" => Enum.map(plan.rows, &Tuple.to_list/1),
        "approved" => approved?,
        "by" => if(by == :auto, do: nil, else: by),
        "auto" => by == :auto
      })
    )
  end

  # The proposals waiting end with the process, or when the person stops the
  # agent; its Claude is told, if it is still there to hear.
  defp drop_proposals(%{proposals: proposals} = state, _why) when proposals == %{}, do: state

  defp drop_proposals(state, why) do
    if why do
      for {ref, %{proc: proc}} <- state.proposals,
          do: send_runner(state, {:proposed, proc, ref, {:error, why}})
    end

    %{state | proposals: %{}}
  end

  # --- the process ---

  # Between turns, an agent whose CLI says it runs an older version than
  # the one every machine runs (`AgentVersions.fleet/1`) is started again
  # on it, resuming its session: only when nothing would be cut (no turn,
  # question, approval, queued message, sub-agent or background command),
  # once per version, and only when the start would run that version: it is
  # on the machine, so the start names it by path or `--agent-version`, not
  # whatever `claude` the machine has. Never backwards, and never on a
  # guess: an agent that has not said its version stays as it is.
  defp move_to_fleet(state) do
    kind = kind(state)
    running = state.version_now || state.reader.said_version
    to = kind in AgentVersions.kinds() && start_runs(state, kind)

    if is_binary(to) and is_binary(running) and newer?(to, running) and
         state.moved_to != to and between_turns?(state) and
         is_binary(state.agent.session_id) and ports_stay?(state) do
      name = Session.integrations(kind).cli

      text =
        "Moving from #{name} #{running} to #{to}, the version every machine runs, between turns. " <>
          "The conversation carries on."

      Logger.info(
        "agents: #{state.id} moves between turns from #{name} #{running} to #{to}, " <>
          "the version every machine runs"
      )

      %{state | moved_to: to, moving: true}
      |> record(note("harness", %{"text" => text, "from" => running, "to" => to}))
      |> stop_process(:fleet)
    else
      state
    end
  end

  # The version a start now would run, when Loopyard names it there: the
  # fleet version, once its machine has it and has not failed to fetch it.
  defp start_runs(state, kind) do
    with v when is_binary(v) <- AgentVersions.fleet(kind),
         false <- fetch_failed?(state, v),
         true <- v in Loopyard.Installs.versions(Machines.facts(state.agent.machine_id), kind) do
      v
    else
      _ -> nil
    end
  end

  defp newer?(a, b), do: LoopyardRunner.Tools.compare(a, b) == :gt

  # After a move, what the CLI says it came up on, said once.
  defp said_after_move(%{moving: true} = state, version) do
    name = Session.integrations(kind(state)).cli

    text =
      if version == state.moved_to,
        do: "Now on #{name} #{version}.",
        else: "It came up on #{name} #{version}, not #{state.moved_to}. It stays on it."

    %{state | moving: false} |> record(note("harness", %{"text" => text, "version" => version}))
  end

  defp said_after_move(state, _version), do: state

  # A port ends with the process that registered it, unless its runner gives
  # it to the agent's next one: on an older runner, an agent with a dev
  # server open is not moved, or the person's address for it would go dead.
  defp ports_stay?(state) do
    Machines.facts(state.agent.machine_id)["ports_stay"] == true or
      Loopyard.Ports.for_agent(state.agent.id) == []
  end

  defp between_turns?(state) do
    alive?(state) and state.phase == :ready and is_nil(state.move) and is_nil(state.pause) and
      is_nil(state.stopping) and is_nil(state.interrupt) and
      MapSet.size(state.reader.asks) == 0 and state.proposals == %{} and
      map_size(state.reader.pending) == 0 and Reader.background(state.reader) == [] and
      Reader.going(state.reader) == []
  end

  defp stop_process(state, reason) do
    send_runner(state, {:stop, state.proc})
    Process.send_after(self(), {:stop_timeout, state.proc}, @stop_ms)
    %{state | phase: :stopping, stopping: reason}
  end

  # What the runner holds is asked for again from the last line here, and
  # starts at or before the first that was ahead. If it does not follow the
  # last one here even so, the runner let go of some itself (it holds only
  # so much), and what is there is taken. Not come in a while: asked again.
  @ahead_ms 5_000

  defp ahead(message, seq, state) do
    now = System.monotonic_time(:millisecond)

    case state.ahead do
      {first, _at} when seq <= first ->
        handle_cast({:runner, message}, %{state | ahead: nil, seq: seq - 1})

      {_first, at} when now - at < @ahead_ms ->
        {:noreply, state}

      _ ->
        send_runner(state, {:resume, state.proc, state.seq})
        {:noreply, %{state | ahead: {seq, now}}}
    end
  end

  defp maybe_start(%{proc: nil, phase: :idle, move: nil, pause: nil} = state),
    do: if(map_size(state.reader.pending) > 0, do: start(state), else: state)

  defp maybe_start(state), do: state

  defp start(%{online: false} = state), do: state

  defp start(state) do
    case Accounts.token(state.agent.account_id) do
      {:ok, token} ->
        agent = Store.put(%{state.agent | incarnation: state.agent.incarnation + 1})

        state = %{
          state
          | agent: agent,
            proc: Agents.proc_id(agent),
            integration_down: MapSet.new(),
            tools_connected: nil,
            repair: nil,
            delayed: nil,
            installing: nil,
            seq: 0,
            ahead: nil,
            os_pid: nil,
            phase: :starting,
            proven: false,
            link_dropped: false,
            version_now: nil,
            awaiting: nil
        }

        {version, state} = version_to_run(state)

        state =
          record(
            %{state | trying: version},
            note("starting", %{
              "i" => agent.incarnation,
              "account" => agent.account_id,
              "provider" => state.kind,
              "harness" => Session.integrations(state.kind).name,
              "resume" => agent.session_id != nil,
              "version" => version
            })
          )

        start_runner(state, agent, token)
        state

      :error ->
        text =
          "This agent's account has no sign-in. Sign in to it again, or move the agent to another."

        state
        |> account_moved()
        |> not_signed_in(text, nil, false)
        |> not_up_there("Its account has no token.")
    end
  end

  # The folder for what the person attaches is made first, since Claude is
  # pointed at it as it starts.
  defp start_runner(state, agent, token) do
    files = Uploads.dir(agent)
    if files, do: send_runner(state, {:files, agent.id})
    facts = Machines.facts(agent.machine_id)
    tools = {facts["mcp"], Agents.proc_id(agent)}

    adapter = Session.integrations(kind(state)).launch
    spec = adapter.launch(agent, token, facts, tools, files, state.trying)

    case spec do
      {:wait, why} ->
        GenServer.cast(self(), {:runner, {:start_failed, state.proc, {:wait, why}}})

      {:error, why} ->
        GenServer.cast(self(), {:runner, {:start_failed, state.proc, why}})

      spec ->
        spec =
          if is_map(facts["mcp"]) and Session.integrations(state.kind)[:recovery] do
            put_in(spec.env["LOOPYARD_EXPECT_TOOLS"], "1")
          else
            spec
          end

        send_runner(state, {:start, state.proc, spec})
    end
  end

  defp kind(state), do: state.kind

  # The version every machine runs (`Loopyard.AgentVersions.fleet/1`), or
  # nil while none is known (each machine runs its own newest). Before the
  # server has found a release itself, a version newer than every held one
  # on this machine moves the fleet onto it: the newer one may be the fix.
  # A machine that could not fetch the named version runs its own newest,
  # and its page says it lags.
  defp version_to_run(%{fell_back: {_from, to}} = state), do: {to, state}

  defp version_to_run(state) do
    kind = kind(state)
    info = AgentVersions.info(kind)
    now = current_version(state)

    state =
      if info.held != [] and is_binary(now) and AgentVersions.seen(kind, now) do
        name = Session.integrations(kind).cli
        from = hd(info.held)

        text =
          "#{name} #{now} is here, newer than #{from}, which did not start. Agents roll forward onto it."

        record(state, note("rolled_back", %{"text" => text, "from" => info.fleet, "to" => now}))
      else
        state
      end

    case AgentVersions.fleet(kind) do
      nil -> {nil, state}
      v -> {unless(fetch_failed?(state, v), do: v, else: now), state}
    end
  end

  # The named version could not be fetched on this machine, and it has
  # another to run meanwhile.
  defp fetch_failed?(state, version) do
    machine = state.agent.machine_id
    facts = Machines.facts(machine)
    program = with(%{program: p} <- Loopyard.Installs.tool(kind(state)), do: p, else: (_ -> nil))
    install = Loopyard.Installs.state(machine, "#{kind(state)}@#{version}")

    failed? =
      match?(%{phase: :failed}, install) or
        get_in(facts, ["acp", "failed", program || "", "version"]) == version

    failed? and Loopyard.Installs.versions(facts, kind(state)) != [] and
      version not in Loopyard.Installs.versions(facts, kind(state))
  end

  # The version a start that asked for none would have run: the newest the
  # machine said it has.
  defp current_version(state) do
    facts = Machines.facts(state.agent.machine_id)

    adapter = Session.integrations(kind(state)).launch
    adapter.current_version(facts)
  end

  # --- going back from a version that does not work ---

  # How long a process that answered must stay up, when it has not yet
  # finished a turn, before its version counts as one that works.
  defp prove_ms, do: Application.get_env(:loopyard, :prove_ms, 30_000)

  # Exit statuses of a process ended by SIGHUP, SIGINT, SIGKILL or SIGTERM:
  # what the runner, the system or a person sends. (A harness macOS kills
  # as it launches also ends with SIGKILL: it is said, not gone back from.)
  @outside_signals [129, 130, 137, 143]

  # An agent whose process ended under its work is started again and told to
  # go on, this often within this long. Past that something ends it each
  # time, and a person has to look.
  @most_pick_ups 3
  @pick_up_ms 10 * 60_000

  defp schedule_prove(state) do
    Process.send_after(self(), {:prove, state.proc}, prove_ms())
    state
  end

  # Shown to work (`now?`): the version it said is remembered as one that
  # works. A version said after that is remembered as it comes.
  defp prove(state, false), do: state

  defp prove(state, true) do
    if state.version_now, do: AgentVersions.worked(kind(state), state.version_now)
    %{state | proven: true, fell_back: nil}
  end

  # It ended before it showed its version works. Why decides what happens:
  # the account (it could not sign in) and the machine (the version could
  # not be fetched there) change no version; only the version itself is
  # gone back from. Answers the new state, or nil to end as any exit does.
  defp did_not_work(state, status, tail, how_working) do
    name = Session.integrations(kind(state)).cli
    tried = state.trying || AgentVersions.tried(tail) || current_version(state)
    named = if tried, do: "#{name} #{tried}", else: name

    case AgentVersions.cause(status, tail) do
      :account ->
        text =
          "#{name} could not sign in with this agent's account. " <>
            "It goes on by itself once the account is signed in."

        {_how, working?} = how_working

        state
        |> record(note("exited", %{"why" => "handled", "status" => status}))
        |> not_signed_in(text, tail, working?)

      :fetch ->
        text =
          "#{named} is not on this machine and could not be fetched. " <>
            "Nothing was changed; the next message tries again."

        state
        |> record(note("exited", %{"why" => "handled", "status" => status}))
        |> record(
          note("harness", %{"text" => text, "detail" => tail, "stops" => "Couldn't start"})
        )

      :version ->
        roll_back(state, tried, named, status, tail, how_working)
    end
  end

  # Said here, and looked into for the account (`Loopyard.SignIns`), which
  # tells this agent when it changed. `owed?`: it was at work when it was
  # refused, so it is asked to go on then.
  defp not_signed_in(state, text, detail, owed?) do
    Loopyard.SignIns.failed(state.agent.account_id, state.id)

    record(
      state,
      note("error", %{"text" => text, "detail" => detail, "sign_in" => true, "owed" => owed?})
    )
  end

  # The end of a turn says how its account stands, too: answered, its
  # sign-in works; refused in the middle of it, it is as one that could not
  # start.
  @refused_turn ~r/access token could not be refreshed|please run \/login|authentication_failed|invalid authentication credentials|oauth token has expired|\b401 unauthorized\b/i

  defp heard_of_sign_in(state, %{"m" => %{"type" => "result"} = m}) do
    text = m["result"]

    cond do
      m["is_error"] != true ->
        Accounts.works(state.agent.account_id)
        state

      is_binary(text) and text =~ @refused_turn ->
        not_signed_in(
          state,
          "This agent's account was refused partway. It goes on by itself once the account is signed in.",
          nil,
          true
        )

      true ->
        state
    end
  end

  defp heard_of_sign_in(state, _entry), do: state

  # Its account's sign-in changed. One that stopped for it goes on: with
  # what is waiting to be sent, or with what it was doing.
  defp signed_in_again(state) do
    trouble = signed_out(state)

    cond do
      trouble == nil or Accounts.refused?(Accounts.get(state.agent.account_id)) or
        state.move != nil or state.pause != nil or not state.online ->
        state

      state.phase == :idle and map_size(state.reader.pending) > 0 ->
        maybe_start(state)

      state.phase == :idle and trouble[:owed] == true ->
        say(
          state,
          Protocol.user(
            "You were stopped because your account's sign-in had ended. It works again. " <>
              "Go on with what you were doing; check what already finished before you do anything twice."
          ),
          %{"ly" => "continue"}
        )

      # Up, with the sign-in it began with: it starts again on this one.
      state.phase == :ready and trouble[:owed] == true ->
        stop_process(state, :restart)

      true ->
        state
    end
  end

  # What it last said of not being signed in, if it has not been answered
  # since.
  defp signed_out(state) do
    state.transcript
    |> Transcript.list()
    |> Enum.reverse()
    |> Enum.find(&(&1.kind == :text or &1[:sign_in] == true))
    |> then(&if &1[:sign_in] == true, do: &1)
  end

  # If the version is what changed, it is held back for every machine, and
  # agents go back to the last one that worked, starting again there. Once,
  # never in a loop: if that one does not start either, the version was
  # not the problem, and the hold is taken back.
  defp roll_back(state, tried, named, status, tail, {how, working?}) do
    handled = note("exited", %{"why" => "handled", "status" => status})
    name = Session.integrations(kind(state)).cli

    case state.fell_back || AgentVersions.hold(kind(state), tried) do
      {from, to} when is_binary(from) ->
        AgentVersions.unhold(kind(state), from)

        text =
          "#{name} #{to} #{how} either, so the version was not the problem. " <>
            "Agents use #{from} again."

        state
        |> Map.put(:fell_back, nil)
        |> record(handled)
        |> record(
          note("rolled_back", %{"text" => text, "from" => to, "to" => from, "detail" => tail})
        )

      {:held, to} ->
        text =
          "#{named} #{how}. That's okay: every machine went back to #{to}, the last version that worked. " <>
            "Agents stay on it until a newer one comes."

        state
        |> Map.put(:fell_back, {tried, to})
        |> record(handled)
        |> record(
          note("rolled_back", %{"text" => text, "from" => tried, "to" => to, "detail" => tail})
        )
        |> start()
        |> continue_on(working?, to)

      :released ->
        text =
          "#{named} #{how} either, so the version was not the problem. " <>
            "Agents roll forward again."

        state
        |> record(handled)
        |> record(
          note("rolled_back", %{"text" => text, "from" => tried, "to" => nil, "detail" => tail})
        )

      :none ->
        nil
    end
  end

  # It had taken a message when it ended: the version gone back to is asked
  # to go on with it, as it is after a restart.
  defp continue_on(state, false, _to), do: state

  defp continue_on(state, true, to) do
    last =
      state.transcript
      |> Transcript.list()
      |> Enum.filter(&(&1.kind == :user and is_binary(&1[:text])))
      |> List.last()

    said = if last, do: "\n\nThe person's last message was:\n\n" <> last.text, else: ""

    prompt =
      "Loopyard went back to version #{to} of you after a newer version stopped while working on this." <>
        said <>
        "\n\nContinue the previous task. Check what already finished before retrying anything."

    say(state, Protocol.user(prompt), %{"ly" => "continue"})
  end

  # A start the runner could not make because the version asked for has
  # gone from the machine since it last said what it has (an updater let
  # it go): fetched again, once, and started when it is there.
  defp refetch(state, reason) do
    spec = state.trying && "#{kind(state)}@#{state.trying}"

    gone? = is_binary(reason) and reason =~ "is not installed on this machine"

    if gone? and is_binary(spec) and Loopyard.Installs.valid?(spec) and
         not MapSet.member?(state.refetched, spec) and
         Loopyard.Installs.start(state.agent.machine_id, spec) == :ok do
      name = Session.integrations(kind(state)).cli

      record(
        %{state | awaiting: kind(state), refetched: MapSet.put(state.refetched, spec)},
        note("start_failed", %{
          "reason" =>
            "#{name} #{state.trying} had gone from this machine. Fetching it again; the agent starts by itself when it is there.",
          "wait" => true
        })
      )
    else
      record(state, note("start_failed", %{"reason" => reason}))
    end
  end

  # Whether the version a start asked for was on the machine (as it last
  # said), so a start that does not answer is not one still installing it.
  defp on_machine?(state) do
    case LoopyardRunner.Tools.tool(kind(state)) do
      %{prefer_path: false, program: program} ->
        versions =
          get_in(Machines.facts(state.agent.machine_id), ["acp", "versions", program]) || %{}

        if state.trying, do: Map.has_key?(versions, state.trying), else: versions != %{}

      _ ->
        true
    end
  end

  # A message's files go to the agent's machine just ahead of the message,
  # every time the message goes: a link that drops between the two sends
  # both again.
  defp send_files(state, message) do
    for {name, bytes} <- Uploads.carried(message, state.id),
        do: send_runner(state, {:file, state.id, name, bytes})

    state
  end

  # A disconnected runner may return with the same process. Only a confirmed
  # exit retires the outstanding requests and proposals owned by it.
  defp retire_process(state) do
    %{
      state
      | proc: nil,
        integration_down: MapSet.new(),
        tools_connected: nil,
        repair: nil,
        delayed: nil,
        installing: nil,
        os_pid: nil,
        phase: :idle,
        stopping: nil,
        ack: cancel(state.ack),
        proposals: %{},
        receipts: %{},
        requests: %{}
    }
  end

  defp exited(%{pause: %{stage: stage}} = state, status, _tail)
       when stage in [:finishing, :interrupting, :noting, :winding, :stopping],
       do: pause_ended(state, status)

  # The process started for a pick up ended before it was up (its version
  # does not run there, say). What ends an agent is as ever (a version
  # that did not work is gone back from, and it starts again); when
  # nothing was started in its place, the pick up is over all the same.
  defp exited(%{pause: %{stage: :starting}} = state, status, tail),
    do: state |> ended_by_itself(status, tail) |> pause_not_up()

  defp exited(state, status, tail), do: ended_by_itself(state, status, tail)

  defp ended_by_itself(state, status, tail) do
    # An exit during handoff is final for the old process. Its synthetic
    # turn close must not send a drain prompt or claim it left a note.
    state =
      case state.move do
        %{stage: stage} = move when stage in [:interrupting, :draining] ->
          stage(state, :stopping, %{
            move
            | interrupted: Map.values(state.reader.running),
              background: Reader.background(state.reader)
          })

        _ ->
          state
      end

    why =
      cond do
        match?(%{stage: stage} when stage in [:stopping, :cancelling], state.move) -> "move"
        state.stopping in [:user, :rewind, :restart, :manual_restart, :fleet] -> "stop"
        true -> "unexpected"
      end

    # Stopped for not answering as it started (`:hung`): as if it ended.
    hung? = state.stopping == :hung

    # A session the CLI cannot find is started over from Loopyard's own record
    # (see `rebuild_prompt/2`). It cannot happen twice in a row: the next start
    # resumes nothing.
    lost_session? =
      why == "unexpected" and state.phase == :starting and state.agent.session_id != nil and
        tail =~ ~r/No conversation found/i

    manual? = why == "stop" and state.stopping in [:manual_restart, :fleet]
    restart? = why == "stop" and state.stopping == :restart
    # It ended before showing its version works: before it answered, or
    # seconds after (`prove/2`).
    # Ended by a signal from outside it (the runner stopping it, a restart,
    # the machine going down, a build switch) or while its machine's link
    # was down: not the version's doing.
    outside? = (status in @outside_signals and not hung?) or state.link_dropped

    early? =
      why == "unexpected" and not state.proven and not lost_session? and not outside?

    how =
      cond do
        hung? -> "did not answer as it started"
        state.phase == :starting -> "did not start"
        true -> "stopped seconds after it started"
      end

    working? = state.phase == :working
    cut = Map.values(state.reader.running)
    lost = Reader.background(state.reader)
    # Work is owed an end: a turn was open, or something it left going died.
    owed? = why == "unexpected" and (working? or lost != []) and state.reader.limited == nil
    state = retire_process(state)
    # A session started over is still the move's start.
    state = if lost_session?, do: state, else: account_moved(state, why)
    # Refused by its account, however long it had run (`AgentVersions.cause/2`).
    refused? = why == "unexpected" and status == 77
    rolled = (early? or refused?) && did_not_work(state, status, tail, {how, working?})

    cond do
      # Started again on another version, or not: then the move did not work.
      rolled ->
        not_up_there(rolled, "Its coding agent #{how} there.")

      lost_session? ->
        state =
          record(
            state,
            note("error", %{
              "text" =>
                "The earlier session could not be resumed here; starting a new one from Loopyard's record."
            })
          )

        start(save(state, %{state.agent | session_id: nil, resume_at: nil}))

      why == "move" ->
        state |> record(note("exited", %{"why" => why, "status" => status})) |> after_stop()

      true ->
        again = if owed?, do: pick_up(state)
        fields = then_what(%{"why" => why, "status" => status, "tail" => tail}, again)

        state =
          state
          |> record(note("exited", fields))
          |> not_up_there("Its coding agent ended as it started there.")

        # Only a confirmed exit may start a replacement. A message already
        # waiting takes precedence over a synthetic continuation.
        cond do
          # A move that did not happen has started it where it was.
          state.proc != nil ->
            state

          # A person refreshing the harness has not asked for a new turn.
          manual? ->
            start(state)

          restart? and map_size(state.reader.pending) == 0 ->
            prompt =
              "Loopyard restarted this agent with the person's approval. Continue the previous task. Check what already finished before retrying anything. Do not request another restart."

            say(state, Protocol.user(prompt), %{"ly" => "continue"})

          why == "stop" ->
            maybe_start(state)

          again == "again" ->
            say(state, Protocol.user(Handoff.killed_prompt(cut, lost)), %{"ly" => "again"})

          true ->
            state
        end
    end
  end

  defp pick_up(state), do: if(picked_up(state) < @most_pick_ups, do: "again", else: "enough")

  defp then_what(fields, nil), do: fields
  defp then_what(fields, again), do: Map.put(fields, "then", again)

  # How often this agent was picked up of late, as its record says: counted
  # there, a restart of this server forgets none.
  defp picked_up(state) do
    since = Loopyard.now() - @pick_up_ms

    Enum.count(Transcript.list(state.transcript), fn item ->
      item[:picked_up] == true and is_integer(item[:at]) and item.at > since
    end)
  end

  # The runner no longer has the process, or never answered a stop.
  defp gone(%{move: %{stage: stage}} = state)
       when stage in [:stopping, :cancelling, :interrupting, :draining],
       do: exited(state, -1, "")

  defp gone(%{pause: %{stage: stage}} = state)
       when stage in [:finishing, :interrupting, :noting, :winding, :stopping],
       do: pause_ended(state, -1)

  # The new machine's runner was started again before the agent was up
  # there: it is started once more, in the time the start has.
  defp gone(%{move: %{stage: :starting, machine: %{}}} = state),
    do: state |> retire_process() |> record(note("gone", %{})) |> start()

  # It may still run: a runner that knows it has ended says so (`exited/3`,
  # which starts it again), so nothing is started beside it here.
  defp gone(state) do
    state
    |> retire_process()
    |> account_moved()
    |> record(note("gone", %{}))
    |> keep_active_at()
    |> pause_not_up()
  end

  # A process that resumes no session, for a conversation Claude has already
  # taken part in, is a new session that knows none of it: it is handed
  # Loopyard's record first.
  defp rebuild_prompt(state, true) do
    if Enum.any?(Transcript.list(state.transcript), &(&1.kind == :text)),
      do:
        say(state, Protocol.user(Handoff.rebuild_prompt(Transcript.record(state.transcript))), %{
          "ly" => "rebuild"
        }),
      else: state
  end

  defp rebuild_prompt(state, false), do: state

  # --- moving to another account ---

  # `plan` is given for a move to another machine (`Loopyard.Moves`): the
  # same steps up to the stop, then its folder is carried instead of its
  # account changed (`after_stop/2`).
  defp begin_move(state, to, mode, plan \\ nil) do
    move = %{
      to: to,
      stage: nil,
      continue: false,
      refused: false,
      drained: false,
      mid_turn: state.phase == :working,
      interrupted: [],
      background: [],
      ref: nil,
      machine: plan && Map.delete(plan, "waited"),
      # For a move to another machine: the process carrying it, how far
      # that has got and when it last said so, when each step began and
      # ended; and once all of it is there, what arrived, what the agent
      # is told, and what its record said before (`arrive/2`). `until`: when
      # the wait of finishing up it is at is over.
      task: nil,
      progress: nil,
      heard: Loopyard.now(),
      times: %{},
      until: nil,
      was_running: state.proc != nil,
      arrival: nil,
      result: nil,
      back: nil
    }

    # One that waited for an update begins from there.
    move = if state.move_wanted, do: %{move | stage: state.move_wanted.stage}, else: move
    state = %{state | move_wanted: nil}

    out? = Accounts.out?(Accounts.get(state.agent.account_id))

    cond do
      state.proc == nil ->
        # Nothing is running: the next start simply uses the other account.
        state = if plan, do: %{state | move: move}, else: stage(state, :stopping, move)
        after_stop(state, false)

      # To another machine: it comes to its stopping place the way it does
      # for an update of its machine (`Loopyard.Agents.Pause`).
      plan != nil ->
        finish_for_move(%{state | move: move}, mode)

      state.phase == :working and mode == :drain and not out? and state.online ->
        # Interrupt, so Claude can be asked something now rather than whenever
        # the current turn would have ended.
        state
        |> stage(:interrupting, %{move | continue: true})
        |> ask(:interrupt, :interrupt)

      true ->
        # Between turns is not the same as nothing going on: Claude may have
        # left a command running in the background and be waiting for it. That
        # dies with the process, so Claude is told afterwards.
        # A turn the old account refused at its limit is still owed an
        # answer: the new account gives it, without anyone asking again.
        refused? = state.reader.limited != nil
        busy? = state.phase == :working or Reader.background(state.reader) != [] or refused?
        stop_for_move(%{state | move: %{move | continue: busy?, refused: refused?}})
    end
  end

  # "Finishing up" of a move to another machine is the drain an update of
  # the machine uses, and no other: the turn given a while to finish by
  # itself (then nothing is cut and nothing said), what it left going
  # given a while, and only then the interrupt and the note, each wait
  # bounded, then the stop. The pause is marked as the move's (`why`), so
  # what it says and keeps is the move's (`pause_effect/2`), and once the
  # process has ended the move goes on (`pause_ended/2`).
  defp finish_for_move(state, mode) do
    look = %{pause_look(state) | proc?: true, waiting?: false}
    # Stop now: it is not asked for a note, nor waited for.
    look = if mode == :drain, do: look, else: %{look | can_note?: false, going?: false}
    {pause, effects} = Pause.begin(look, :hand)
    # A turn the account refused at its limit is still owed an answer.
    refused? = state.reader.limited != nil

    move = %{
      state.move
      | continue: pause.continue or refused?,
        refused: refused?
    }

    # Between turns with nothing going there is nothing to finish.
    move = if pause.stage == :stopping, do: move, else: step(move, "finish", :live)
    state |> stage(:finishing, move) |> pause_do({Map.put(pause, :why, :move), effects})
  end

  # Whether it is coming to a stop for a move, not for an update.
  defp move_pause?(state), do: match?(%{why: :move}, state.pause)

  # "Stop now": each wait is treated as over until the stop is asked for.
  defp stop_now(%{pause: %{stage: :stopping}} = state, _left), do: state
  defp stop_now(state, 0), do: state

  defp stop_now(%{pause: %{} = pause} = state, left),
    do: state |> pause_do(Pause.timeout(pause)) |> stop_now(left - 1)

  defp stop_now(state, _left), do: state

  # The one place an agent is asked to come to a stopping place before a
  # move to another account.
  defp drain(state) do
    state
    |> stage(:draining, state.move)
    |> say(Protocol.user(Handoff.drain_prompt(:account)), %{"ly" => "drain"})
  end

  defp stop_for_move(state) do
    send_runner(state, {:stop, state.proc})

    stage(%{state | phase: :stopping}, :stopping, %{
      state.move
      | interrupted: Map.values(state.reader.running),
        background: Reader.background(state.reader)
    })
  end

  # --- the stage of a move ---

  # The one way a move goes from one stage to the next. `Loopyard.Moves.Stage`
  # says which may follow and how long each may take.
  defp stage(state, to, move) do
    kind = kind_of(move)

    if Stage.may?(kind, move.stage, to) do
      ref = make_ref()
      Process.send_after(self(), {:move_timeout, ref, to}, Stage.timeout(kind, to))
      state = %{state | move: %{move | stage: to, ref: ref, heard: Loopyard.now()}}
      if kind == :machine and to in [:stopping, :cancelling], do: stop_again(state), else: state
    else
      wrong_stage(%{state | move: move}, to)
    end
  end

  defp stop_again(state) do
    ms = Application.get_env(:loopyard, :move_stop_again_ms, 15_000)
    Process.send_after(self(), {:stop_again, state.move.ref}, ms)
    state
  end

  # A cancelled move whose agent has not ended has its time again.
  defp hold(state) do
    ms = Stage.timeout(:machine, :cancelling)
    ref = make_ref()
    Process.send_after(self(), {:move_timeout, ref, :cancelling}, ms)
    stop_again(put_in(state.move.ref, ref))
  end

  # The same for one that has not begun: it waits for an update.
  defp wanted_stage(state, to, wanted) do
    if Stage.may?(:machine, wanted.stage, to) do
      ref = make_ref()
      Process.send_after(self(), {:move_timeout, ref, to}, Stage.timeout(:machine, to))
      %{state | move_wanted: %{wanted | stage: to, ref: ref}}
    else
      wrong_stage(%{state | move_wanted: wanted}, to)
    end
  end

  # The one way a move ends: `:arrived` or `:put_back`.
  defp over(state, ended) do
    {kind, stage} = stage_now(state)

    if Stage.may?(kind, stage, ended) do
      if kind == :machine do
        Moves.forget(state.id)
        Turns.done()
      end

      %{state | move: nil, move_wanted: nil}
    else
      wrong_stage(state, ended)
    end
  end

  defp stage_now(%{move: %{} = move}), do: {kind_of(move), move.stage}
  defp stage_now(%{move_wanted: %{stage: stage}}), do: {:machine, stage}
  defp stage_now(_state), do: nil

  defp kind_of(%{machine: nil}), do: :account
  defp kind_of(_move), do: :machine

  # A mistake in here. Everything is put back, whatever it was: that is
  # right from every stage.
  defp wrong_stage(state, to) do
    text =
      "move of agent #{state.id}: #{inspect(stage_now(state))} may not lead to #{inspect(to)}"

    if Application.get_env(:loopyard, :move_stages_strict, false), do: raise(text)
    Logger.error(text)
    undo(state)
  end

  # Whatever a move is at, it is over, nothing of it stays on the new
  # machine, and the agent's record says what it said before. What the
  # agent is to be told or do is for whoever asks.
  defp undo(state) do
    state =
      case state.move do
        %{machine: %{} = plan} = move ->
          if Stage.carries?(move.stage) or move.stage == :starting,
            do: Moves.stop(move.task, plan)

          restored(state)

        _ ->
          state
      end

    if match?({:machine, _}, stage_now(state)) do
      Moves.forget(state.id)
      Turns.done()
    end

    pause = if move_pause?(state), do: nil, else: state.pause
    %{state | move: nil, move_wanted: nil, pause: pause}
  end

  # The agent's record as it was before everything was in place (`arrive/2`).
  # A process started on the new machine is told to stop there, and is
  # stopped as that machine comes back if it is away.
  defp restored(%{move: %{back: %{} = back}} = state) do
    if state.proc, do: send_runner(state, {:stop, state.proc})
    agent = Map.merge(state.agent, Map.new(@record, &{&1, back[Atom.to_string(&1)]}))

    %{retire_process(state) | awaiting: nil}
    |> save(agent)
    |> Map.put(:online, Machines.attached?(agent.machine_id))
  end

  defp restored(state), do: state

  # A change of account is over as soon as it was tried: what the start
  # came to is said by itself.
  defp account_moved(state, why \\ nil)
  defp account_moved(state, "move"), do: state

  defp account_moved(%{move: %{machine: nil, stage: :starting}} = state, _why),
    do: over(state, :arrived)

  defp account_moved(%{move: %{machine: nil}} = state, _why), do: over(state, :put_back)
  defp account_moved(state, _why), do: state

  # It did not start on the new machine, and nothing is on its way there:
  # the move did not happen.
  defp not_up_there(
         %{proc: nil, awaiting: nil, move: %{stage: :starting, machine: %{}}} = state,
         line
       ),
       do: put_back(state, line)

  defp not_up_there(state, _line), do: state

  # The carrying is stopped if it still goes on, all of it is taken away on
  # the new machine, and the agent goes on where it was. None of that waits
  # for a machine.
  defp put_back(%{move: move} = state, line) do
    Moves.stop(move.task, move.machine)
    stay(state, line)
  end

  # What Cancel does, by what the stage says.
  defp cancel_move(state, :drop) do
    plan = state.move_wanted.plan
    state |> over(:put_back) |> record(note("move_failed", %{"text" => unchanged(plan)}))
  end

  # Still running where it was: it simply stays. One that was interrupted
  # or asked for its note is told that it did not happen.
  defp cancel_move(%{move: %{machine: plan}} = state, :stay) do
    asked? = state.pause != nil and state.pause.stage in [:interrupting, :noting]
    noting? = asked? and state.pause.stage == :noting
    state = %{over(state, :put_back) | last_move: nil, pause: nil}
    state = record(state, note("move_failed", %{"text" => unchanged(plan)}))
    if asked?, do: carry_on_here(state, plan, noting?), else: written_meanwhile(state)
  end

  defp cancel_move(state, :wait), do: give_up(state, "Cancelled.")
  defp cancel_move(state, :put_back), do: put_back(state, "Cancelled.")
  # It is being cancelled.
  defp cancel_move(state, nil), do: state

  # Given up as the agent ends: written down first, or a restart would go on
  # with the move. The agent starts again once its machine has said that it
  # ended.
  defp give_up(%{move: move} = state, line) do
    plan = with {plan, _stage} <- Moves.kept(state.id), do: plan, else: (_ -> move.machine)
    Moves.keep(state.id, Map.put(plan, "ended", line), "cancelled")
    stage(state, :cancelling, %{move | machine: Map.put(move.machine, "ended", line)})
  end

  defp unchanged(plan),
    do: "The move to #{plan["to_name"]} was cancelled. Nothing was changed."

  defp carry_on_here(state, plan, noted?) do
    say(state, Protocol.user(Handoff.stayed_prompt(plan["to_name"], noted?)), %{
      "ly" => "continue"
    })
  end

  defp written_meanwhile(state),
    do: if(alive?(state) and state.phase == :ready, do: flush_queue(state), else: state)

  # A stage's time is up.
  defp too_long(state, kind, stage) do
    case Stage.spec(kind, stage).over do
      :stop -> stop_for_move(state)
      :gone -> gone(state)
      :cancel -> give_up(state, Stage.late(kind, stage, state.move.machine))
      :hold -> if(ending_there?(state), do: hold(state), else: gone(state))
      :arrived -> over(state, :arrived)
      :put_back -> put_back(state, Stage.late(kind, stage, state.move.machine))
      :stay -> not_settled(state)
    end
  end

  # Its machine is away, so the process may well still run there.
  defp ending_there?(state),
    do: not state.online and Machines.get(state.agent.machine_id) != nil

  defp not_settled(%{move: %{machine: plan}} = state) do
    state
    |> cancel_move(:stay)
    |> not_moved(plan, Stage.late(:machine, :finishing, plan))
  end

  # A move that never began, or was given up before anything was sent.
  defp not_moved(state, plan, line) do
    text = "It was not moved to #{plan["to_name"]}: #{line}"
    record(state, note("move_failed", %{"text" => text}))
  end

  # The old process is gone, or there was none: on to the other account,
  # or the other machine.
  defp after_stop(state, restart? \\ true)

  defp after_stop(%{move: %{machine: nil}} = state, restart?), do: switch_account(state, restart?)

  defp after_stop(%{move: %{stage: :cancelling, machine: plan}} = state, _restart?),
    do: stay(state, plan["ended"] || "Cancelled.")

  defp after_stop(%{move: %{machine: plan} = move} = state, _restart?) do
    move = move |> step("stop", :done) |> step("pack", :live)
    # From here a restart of this server goes on with it (`recover_move/1`).
    Moves.keep(state.id, Map.put(plan, "stopped", stopped(move)), "carrying")
    carry_on(%{state | move: move})
  end

  defp carry_on(%{move: move} = state) do
    # One that was on its way when this server last stopped has it still.
    Turns.hold([move.machine["from"], move.machine["to"]])
    task = Moves.start(move.machine, self())
    Process.monitor(task)
    stage(state, :carrying, %{move | task: task})
  end

  # What a move has to know, once its agent has ended, to start it again on
  # either machine: kept with the plan, and read back by `resumed/1`.
  @stopped ~w(was_running continue mid_turn drained refused interrupted background)a

  defp stopped(move) do
    move
    |> Map.take(@stopped)
    |> Map.put(:times, Map.new(move.times, fn {id, {from, to}} -> {id, [from, to]} end))
  end

  defp resumed(stopped) do
    times = Map.new(stopped["times"], fn {id, [from, to]} -> {id, {from, to}} end)
    kept = Map.new(@stopped, &{&1, stopped[Atom.to_string(&1)]})
    blank_move(nil) |> Map.merge(kept) |> Map.put(:times, times)
  end

  # When a step of a move to another machine began and ended.
  defp step(%{machine: nil} = move, _id, _how), do: move

  defp step(move, id, :live),
    do: %{move | times: Map.put_new(move.times, id, {Loopyard.now(), nil})}

  defp step(move, id, :done) do
    case move.times[id] do
      {from, nil} -> %{move | times: Map.put(move.times, id, {from, Loopyard.now()})}
      _ -> move
    end
  end

  # How far the carrying has got: each step is live or done as the two
  # machines say, never by a clock.
  defp carried(%{move: move} = state, progress) do
    last? = progress["unit"] == progress["units"]
    at = progress["at"]
    sent? = progress["send"]["bytes"] > 0
    done? = fn key -> last? and progress[key]["done"] == true end

    marks = [
      {"pack", :live, true},
      {"send", :live, sent?},
      {"unpack", :live, sent?},
      {"pack", :done, done?.("pack")},
      {"send", :done, done?.("send")},
      {"unpack", :done, last? and at in ["checking", "placing", "placed"]},
      # Each part is checked as it is there, not only the last.
      {"check", :live, at in ["checking", "placing", "placed"]},
      {"check", :done, last? and at in ["placing", "placed"]},
      {"place", :live, last? and at in ["placing", "placed"]},
      {"place", :done, last? and at == "placed"}
    ]

    move =
      Enum.reduce(marks, move, fn {id, how, on?}, m -> if on?, do: step(m, id, how), else: m end)

    move = %{move | progress: progress, heard: Loopyard.now()}

    to =
      cond do
        is_map_key(progress, "paused") -> :paused
        last? and at in ["placing", "placed"] -> :placing
        true -> :carrying
      end

    if to == move.stage, do: %{state | move: move}, else: stage(state, to, move)
  end

  # Everything is in place on the new machine: the agent's record says so.
  # One that was working is started there, and only once it is up is the move
  # over; until then all of it can still be put back. One that was not is
  # there now, and starts with the next message.
  defp arrive(%{move: %{machine: plan} = move} = state, result) do
    agent = state.agent
    back = Map.new(@record, &{Atom.to_string(&1), Map.get(agent, &1)})
    start? = move.was_running and move.continue

    # From here a restart goes on from what arrived.
    plan = Map.merge(plan, %{"result" => result, "back" => back, "stopped" => stopped(move)})
    Moves.keep(state.id, plan, "placed")
    resumed? = result["resumed"] == true and agent.session_id != nil

    how =
      cond do
        move.drained -> :drained
        move.mid_turn -> :cut
        true -> :between
      end

    arrival = fn how ->
      Handoff.arrival_prompt(
        how,
        plan["from_name"],
        plan["to_name"],
        agent.folder,
        result["folder"],
        move.interrupted,
        move.background
      )
    end

    agent = %{
      agent
      | machine_id: plan["to"],
        folder: result["folder"],
        session_id: if(resumed?, do: agent.session_id),
        resume_at: if(resumed?, do: agent.resume_at),
        # Nothing was running: it is told with the message that starts it there.
        arrival_note: if(start?, do: nil, else: arrival.(:idle))
    }

    said = if start?, do: arrival.(how)
    state = state |> save(agent) |> Map.put(:online, Machines.attached?(plan["to"]))
    Loopyard.broadcast("agents", {:agents, :changed})

    move = %{
      step(move, "place", :done)
      | machine: plan,
        arrival: said,
        result: result,
        back: back
    }

    if start? do
      Moves.keep(state.id, Map.put(plan, "arrival", said), "starting")
      state |> stage(:starting, step(move, "start", :live)) |> start()
    else
      %{state | move: move} |> arrived() |> maybe_start()
    end
  end

  # The move is over, and the agent is that machine's. What it left is
  # kept a while longer (`Loopyard.Moves.Sources`).
  defp arrived(%{move: %{machine: plan, result: result, back: back} = move} = state) do
    agent = state.agent
    resumed? = result["resumed"] == true and back["session_id"] != nil

    picked_up =
      cond do
        back["session_id"] == nil ->
          ""

        resumed? ->
          " Its session came along, so it picks up where it was."

        true ->
          " Its session's record was not found on #{plan["from_name"]}, so it starts fresh from its notes."
      end

    extra =
      [
        if(result["left"] != [], do: "Not carried: #{Enum.join(result["left"], ", ")}."),
        for(
          %{"kept" => kept, "arrived" => arrived} <- result["beside"],
          do: "#{kept} was there already and differs: the one that came is #{arrived}."
        )
      ]
      |> List.flatten()
      |> Enum.reject(&is_nil/1)
      |> Enum.map_join(&(" " <> &1))

    detail =
      "From #{plan["from_name"]}, #{plan["from_folder"]}, to #{result["folder"]}: " <>
        "#{Moves.size(result["bytes"])} in #{files(result["files"])}, checked as it arrived." <>
        picked_up <>
        extra <>
        " The folder on #{plan["from_name"]} is still there, as it was."

    # Written down before the move is forgotten: a server that stops in
    # between does this again.
    Sources.left(agent, plan, result)
    Moves.settle(plan["to"], plan["id"])
    view = move_view(state, :done)

    state =
      %{over(%{state | move: move}, :arrived) | last_move: view}
      |> record(
        note("moved_machine", %{
          "from" => plan["from"],
          "to" => plan["to"],
          "to_name" => plan["to_name"],
          "detail" => detail
        })
      )

    if state.proc, do: Sources.started(agent.id, agent.machine_id)
    state
  end

  # The move did not happen: said calmly, and the agent is where it was,
  # running again if it was working when it was stopped for this.
  defp stay(%{move: %{machine: plan} = move} = state, line) do
    from = plan["from_name"]
    cancelled? = line == "Cancelled."

    text =
      if cancelled?,
        do:
          "The move to #{plan["to_name"]} was cancelled. Everything was put back: it is still on #{from}, as it was.",
        else:
          "It was not moved to #{plan["to_name"]}: #{line} Everything was put back: " <>
            "it is still on #{from}, as it was." <> Moves.kept_line(state.id, plan["to_name"])

    view = move_view(state, {:failed, text})

    state =
      %{(state |> restored() |> over(:put_back)) | last_move: view}
      |> record(note("move_failed", %{"text" => text}))

    Loopyard.broadcast("agents", {:agents, :changed})

    # Its machine may be the one that is away: then it starts when it is back.
    if move.was_running and move.continue,
      do: carry_on_here(state, plan, move.drained),
      else: maybe_start(state)
  end

  # A move that was under way when this server last stopped goes on from
  # where it was, by what was kept of it (`Loopyard.Moves.keep/3`): each stage
  # as `Loopyard.Moves.Stage` says.
  defp recover_move(state) do
    recovered(state, Moves.kept(state.id))
  rescue
    # An agent that cannot come up because of a move is worse than a move
    # that did not happen.
    error ->
      if Application.get_env(:loopyard, :move_stages_strict, false),
        do: reraise(error, __STACKTRACE__)

      Logger.error(
        "move of agent #{state.id}: " <> Exception.format(:error, error, __STACKTRACE__)
      )

      {plan, _stage} = Moves.kept(state.id)

      # Unless its record says the new machine already: then it is there.
      if plan["from"] == state.agent.machine_id, do: Moves.put_back(plan)
      Moves.forget(state.id)
      state
  end

  defp recovered(state, kept) do
    here = state.agent.machine_id

    case kept do
      {%{"from" => ^here} = plan, "waiting"} ->
        state
        |> wait_to_begin(Map.delete(plan, "mode"), mode(plan["mode"]), :waiting)
        |> move_wanted()

      {%{"result" => %{} = result, "from" => ^here} = plan, "placed"} ->
        state |> stage(:placing, going_on(plan)) |> arrive(result)

      # Its record says the new machine already.
      {%{"result" => %{} = result, "back" => %{} = back, "to" => ^here} = plan, stage}
      when stage in ["placed", "starting"] ->
        move = %{going_on(plan) | result: result, back: back, arrival: plan["arrival"]}

        cond do
          stage == "placed" -> state |> stage(:placing, move) |> arrived()
          # It was up, and the server stopped before it had said so.
          state.phase in [:ready, :working] -> moved_and_started(stage(state, :starting, move))
          # Started, or started again, as its machine attaches (`reconcile/1`).
          true -> stage(state, :starting, step(move, "start", :live))
        end

      {%{"stopped" => %{}, "from" => ^here} = plan, "carrying"} when state.proc == nil ->
        carry_on(%{state | move: going_on(plan)})

      # The stop had been asked for: it goes on when the process has ended.
      {%{"stopped" => %{}, "from" => ^here} = plan, "carrying"} ->
        stage(state, :stopping, going_on(plan))

      # Given up as it ended: it goes on where it is once that has happened.
      {%{"stopped" => %{}, "from" => ^here} = plan, "cancelled"} ->
        state = stage(state, :cancelling, going_on(plan))
        if state.proc, do: state, else: after_stop(state)

      {%{"from" => ^here} = plan, _stage} ->
        text =
          "The move to #{plan["to_name"]} stopped when Loopyard restarted. " <>
            "Everything was put back: it is still on #{plan["from_name"]}, as it was."

        # Its page says so too, where the steps were.
        view = move_view(%{state | move: blank_move(plan)}, {:failed, text})
        Moves.put_back(plan)
        Moves.forget(state.id)
        state = record(%{state | last_move: view}, note("move_failed", %{"text" => text}))
        # Interrupted, or asked for its note: told that it did not happen.
        if plan["asked"], do: carry_on_here(state, plan, plan["asked"] == "note"), else: state

      {_plan, _stage} ->
        Moves.forget(state.id)
        state

      nil ->
        state
    end
  end

  defp mode("now"), do: :now
  defp mode(_), do: :drain

  defp going_on(plan) do
    stopped = plan["stopped"]
    move = if stopped, do: resumed(stopped), else: blank_move(nil)
    %{move | machine: Map.drop(plan, ~w(stopped asked arrival))}
  end

  defp blank_move(plan),
    do: %{
      to: nil,
      stage: nil,
      continue: false,
      refused: false,
      drained: false,
      mid_turn: false,
      interrupted: [],
      background: [],
      ref: nil,
      machine: plan,
      task: nil,
      progress: nil,
      heard: Loopyard.now(),
      times: %{},
      until: nil,
      was_running: false,
      arrival: nil,
      result: nil,
      back: nil
    }

  # Its machine is being updated (`:waiting`), or others go first
  # (`:queued`): the move begins after that.
  defp wait_to_begin(state, plan, mode, stage_to) do
    # Others may go while it waits for an update.
    if stage_to == :waiting, do: Turns.done()
    plan = Map.delete(plan, "waited")
    Moves.keep(state.id, Map.put(plan, "mode", to_string(mode)), "waiting")
    stage = state.move_wanted && state.move_wanted.stage
    wanted = %{plan: plan, mode: mode, stage: stage, ref: nil}
    wanted_stage(%{state | last_move: nil}, stage_to, wanted)
  end

  @steps [
    {"finish", "Finishing up"},
    {"stop", "Stopped"},
    {"pack", "Packing"},
    {"send", "Sending"},
    {"unpack", "Unpacking"},
    {"check", "Checking"},
    {"place", "Putting in place"},
    {"start", "Starting"}
  ]

  # Each wait of "finishing up": what it is, and what follows when its time
  # is over.
  @finishing %{
    finishing:
      {"The agent is finishing what it is doing on %{from}.",
       "it is interrupted and asked to note where it is"},
    winding:
      {"What the agent has going in the background on %{from} is let finish.",
       "the agent is asked to note where it is"},
    interrupting: {"The agent is being interrupted on %{from}.", "it is stopped as it is"},
    noting: {"The agent is noting where it is, to go on from there.", "it is stopped as it is"}
  }

  # What a page shows of a move to another machine: its steps, each not
  # yet reached, live, done, failed (the first one that did not finish) or
  # stopped (under way when the move ended). Packing, sending and unpacking
  # go on at once, so there is one time for all of it (`began`, `took`) and
  # none for each.
  defp move_view(%{move: %{machine: %{} = plan} = move} = state, outcome) do
    began = move.times |> Enum.map(fn {_id, {from, _to}} -> from end) |> Enum.min(fn -> nil end)
    live = for {id, {_from, nil}} <- move.times, do: id

    failed =
      if match?({:failed, _}, outcome),
        do: Enum.find(Enum.map(@steps, &elem(&1, 0)), &(&1 in live))

    steps =
      for {{id, label}, n} <- Enum.with_index(@steps, 1) do
        state =
          case move.times[id] do
            {_from, to} when is_integer(to) -> :done
            {_from, nil} when id == failed -> :failed
            {_from, nil} when outcome == :going -> :live
            {_from, nil} when outcome == :done -> :done
            # Under way when the move ended: it did not finish.
            {_from, nil} -> :stopped
            # Passed by: it was not working, so there was nothing to finish.
            nil when id == "finish" and map_size(move.times) > 0 -> :skipped
            nil -> if(outcome == :going, do: :todo, else: :skipped)
          end

        %{
          id: id,
          n: n,
          label: step_label(id, label, plan),
          state: state,
          # A move that ended early never got to starting anything.
          detail:
            if(id == "start" and state == :skipped and outcome != :done,
              do: nil,
              else: step_detail(id, move, plan, state)
            )
        }
      end

    going? = outcome == :going
    progress = (going? && Stage.carries?(move.stage) && move.progress) || %{}

    # A start on a machine that is away waits for it, for as long as a start
    # may take; so does an end on one.
    away? =
      going? and move.stage in [:starting, :stopping, :cancelling] and not state.online

    until =
      cond do
        # Given up already: it takes as long as that machine is away.
        away? and move.stage == :cancelling -> nil
        away? -> move.heard + Stage.timeout(:machine, move.stage)
        going? and move.stage == :finishing -> move.until
        true -> progress["until"]
      end

    Map.merge(view_of(plan), %{
      steps: steps,
      outcome: outcome,
      began: began,
      took: if(not going? and began, do: max(Loopyard.now() - began, 0)),
      stage: if(going?, do: move.stage),
      line: if(going?, do: stage_line(state, move, plan, away?)),
      until: until,
      then: until && after_that(state),
      all: progress["all"],
      # Nothing goes anywhere while a machine is waited for.
      rate: if(move.stage == :paused, do: 0, else: progress["rate"] || 0),
      left_ms: progress["left_ms"],
      cancel: going? and Stage.cancel(:machine, move.stage) != nil,
      cancelling: going? and move.stage == :cancelling,
      hurry: going? and move.stage == :finishing
    })
  end

  defp given_up(move), do: move.machine["ended"] || "Cancelled."

  defp view_of(plan) do
    %{
      id: plan["id"],
      to: plan["to"],
      to_name: plan["to_name"],
      from_name: plan["from_name"],
      from_path: plan["from_path"],
      to_path: plan["to_path"],
      stage: nil,
      line: nil,
      began: nil,
      took: nil,
      until: nil,
      then: nil,
      all: nil,
      rate: 0,
      left_ms: nil,
      waiting: nil,
      cancel: false,
      cancelling: false,
      hurry: false
    }
  end

  defp stage_line(_state, %{stage: :stopping}, plan, true),
    do:
      "Waiting for #{plan["from_name"]} to say that the agent has ended there. Nothing is sent before that."

  defp stage_line(_state, %{stage: :cancelling} = move, plan, true),
    do:
      "#{given_up(move)} The agent goes on on #{plan["from_name"]} as soon as that machine is back."

  defp stage_line(_state, %{stage: :cancelling} = move, plan, _away?),
    do: "#{given_up(move)} #{Stage.line(:machine, :cancelling, plan)}"

  defp stage_line(_state, _move, plan, true),
    do: "All of it is in place. The agent starts as soon as #{plan["to_name"]} is back."

  defp stage_line(%{installing: line} = state, %{stage: :starting}, plan, _away?)
       when is_binary(line),
       do:
         "All of it is in place. #{Session.integrations(state.kind).cli} is being installed on #{plan["to_name"]} first."

  defp stage_line(%{awaiting: kind} = state, %{stage: :starting}, plan, _away?)
       when kind != nil,
       do:
         "All of it is in place. #{Session.integrations(state.kind).cli} is being fetched on #{plan["to_name"]} first."

  # What dropped, and who is waited for.
  defp stage_line(_state, %{stage: :paused, progress: %{"why" => why} = p}, _plan, _away?) do
    case p["paused"] do
      [] -> "#{why} It is tried again in a moment."
      names -> "#{why} Waiting for #{Enum.join(names, " and ")}. It goes on from here by itself."
    end
  end

  # Which of the waits of "finishing up" it is at (`Loopyard.Agents.Pause`).
  defp stage_line(%{pause: %{stage: at}}, %{stage: :finishing}, plan, _away?)
       when is_map_key(@finishing, at),
       do: String.replace(elem(@finishing[at], 0), "%{from}", plan["from_name"])

  defp stage_line(_state, move, plan, _away?), do: Stage.line(:machine, move.stage, plan)

  # What comes when the time a stage waits is over: read after "then".
  defp after_that(%{pause: %{stage: at}, move: %{stage: :finishing}})
       when is_map_key(@finishing, at),
       do: elem(@finishing[at], 1)

  defp after_that(_state), do: "everything is put back"

  # A move that waits for its machine's update: nothing has begun.
  defp waiting_view(%{plan: plan, stage: stage}) do
    line = Stage.line(:machine, stage, plan)

    Map.merge(view_of(plan), %{
      steps:
        for {{id, label}, n} <- Enum.with_index(@steps, 1) do
          label = step_label(id, label, plan)
          %{id: id, n: n, label: label, state: :todo, detail: nil}
        end,
      outcome: :going,
      stage: stage,
      line: line,
      waiting: line,
      cancel: true
    })
  end

  defp step_label("pack", label, plan), do: "#{label} on #{plan["from_name"]}"

  defp step_label(id, label, plan) when id in ["unpack", "start"],
    do: "#{label} on #{plan["to_name"]}"

  defp step_label(_id, label, _plan), do: label

  defp step_detail("finish", _move, _plan, :skipped), do: "It was not working."
  defp step_detail("stop", %{was_running: false}, _plan, _state), do: "Nothing was running."

  defp step_detail("stop", _move, plan, :done) do
    case plan["ports"] do
      [] -> "The agent ended."
      ports -> "The agent and its dev servers ended: #{Enum.join(ports, ", ")}."
    end
  end

  defp step_detail(id, %{progress: %{} = p}, _plan, state)
       when state in [:live, :done, :failed, :stopped] do
    size = &Moves.size/1
    waits = if state == :live and id == waiting_step(p), do: waits_for(p["paused"])
    whole = p["whole"] || %{"read" => 0, "files" => 0, "sent" => 0}
    # All parts together, whichever is under way; one that is done has no
    # "of" any more, and a file that grew meanwhile makes none more than all.
    so_far = fn bytes, files ->
      if state == :done,
        do: "#{size.(bytes)}, #{files(files)}",
        else:
          "#{size.(min(bytes, p["all"]["of"]))} of #{size.(p["all"]["of"])}, #{files(min(files, p["all"]["of_files"]))}"
    end

    case id do
      _ when is_binary(waits) ->
        waits

      "pack" ->
        case p["pack"] do
          # Listed first, every file read once for its hash.
          %{"listed" => n, "read" => read} when is_integer(n) and is_integer(read) ->
            "#{files(n)} listed, #{size.(read)} read"

          %{"listed" => n} when is_integer(n) ->
            "#{files(n)} listed"

          _ ->
            so_far.(whole["read"], whole["files"])
        end

      "send" ->
        # How fast is said once, with what has arrived.
        "#{size.(whole["sent"])} sent, compressed"

      "unpack" ->
        so_far.(p["all"]["bytes"], p["all"]["files"])

      "check" ->
        "Every file against the list made before it was sent."

      _ ->
        nil
    end
  end

  defp step_detail("start", _move, _plan, :skipped), do: "It starts there with the next message."

  defp step_detail(_id, _move, _plan, _state), do: nil

  defp files(1), do: "1 file"
  defp files(n), do: "#{n} files"

  # Which step says that a machine is waited for: the one that cannot go on
  # without it.
  defp waiting_step(%{"at" => at}) when at in ["placing", "placed"], do: "place"
  defp waiting_step(%{"send" => %{"done" => true}}), do: "unpack"
  defp waiting_step(%{"send" => %{"bytes" => bytes}}) when bytes > 0, do: "send"
  defp waiting_step(_progress), do: "pack"

  defp waits_for([]), do: "Trying again in a moment."

  # The line above the steps says the rest (`stage_line/4`).
  defp waits_for([_ | _] = names), do: "Waiting for #{Enum.join(names, " and ")}."

  defp waits_for(_none), do: nil

  # The old process is gone (or there was none): change the account, say so in
  # the record, and start again on it.
  defp switch_account(state, restart?) do
    move = state.move
    from = state.agent.account_id

    detail =
      cond do
        not restart? -> "Nothing was running."
        move.drained -> "The agent left a note first."
        move.mid_turn -> "Stopped as it was; no note."
        true -> "It was between turns."
      end

    interrupted =
      if move.interrupted == [],
        do: "",
        else: " Running when it stopped: #{Enum.join(move.interrupted, ", ")}."

    background =
      if move.background == [],
        do: "",
        else: " Stopped in the background: #{Enum.join(move.background, "; ")}."

    agent = Session.move(state.agent, move.to)

    state =
      state
      |> Map.put(:kind, AgentVersions.kind(Accounts.get(agent.account_id)))
      |> save(agent)
      |> record(
        note("moved", %{
          "from" => from,
          "to" => move.to,
          "detail" => detail <> interrupted <> background
        })
      )

    Loopyard.broadcast("agents", {:agents, :changed})

    if restart? do
      state = state |> stage(:starting, move) |> start()
      if state.proc == nil, do: account_moved(state), else: state
    else
      state |> over(:arrived) |> maybe_start()
    end
  end

  # Up on the other machine: told where it is, and to check what it needs.
  defp moved_and_started(%{move: %{stage: :starting, machine: %{}} = move} = state) do
    state = arrived(%{state | move: step(move, "start", :done)})
    say(state, Protocol.user(move.arrival), %{"ly" => "arrived"})
  end

  defp moved_and_started(%{move: %{stage: :starting} = move} = state) do
    state = over(state, :arrived)

    how =
      cond do
        move.drained -> :drained
        move.mid_turn -> :cut
        move.refused -> :refused
        true -> :between
      end

    if move.continue,
      do:
        say(
          state,
          Protocol.user(Handoff.continue_prompt(how, move.interrupted, move.background)),
          %{"ly" => "continue"}
        ),
      else: state
  end

  # Every other start: what an earlier move left has its day from now.
  defp moved_and_started(state) do
    Sources.started(state.id, state.agent.machine_id)
    state
  end

  # --- held still for an update of its machine (`Loopyard.Agents.Pause`) ---

  defp pause_look(state) do
    %{
      proc?: state.proc != nil and state.phase in [:starting, :ready, :working],
      phase: if(state.phase == :starting, do: :ready, else: state.phase),
      waiting?: alive?(state) and (MapSet.size(state.reader.asks) > 0 or state.proposals != %{}),
      going?: Reader.going(state.reader) != [] or Reader.background(state.reader) != [],
      # An account at its limit, or a machine not linked, cannot write a note.
      can_note?: alive?(state) and not Accounts.out?(Accounts.get(state.agent.account_id))
    }
  end

  # A sub-agent or background command still runs.
  defp pause_going?(state),
    do: Reader.going(state.reader) != [] or Reader.background(state.reader) != []

  # It waits on the person for something that stays when its machine's
  # runner stops (a question or an approval of its own, not a proposal the
  # runner holds): left as it is rather than interrupted.
  # One being moved to another machine is never left: its process cannot
  # go along.
  defp pause_leave?(state),
    do:
      not move_pause?(state) and alive?(state) and MapSet.size(state.reader.asks) > 0 and
        state.proposals == %{}

  # Carry out what `Pause` answered: the pause as it is now, and its effects.
  defp pause_do(state, {pause, effects}) do
    effects |> Enum.reduce(%{state | pause: pause}, &pause_effect/2) |> move_wanted()
  end

  defp asked(%{move: %{machine: plan}} = state, what),
    do: Moves.keep(state.id, Map.put(plan, "asked", what), "carrying")

  # Asked again now and then: whoever keeps the turns may have started again.
  defp ask_turn(%{move_wanted: %{stage: :queued, plan: plan}} = state) do
    if Turns.ask([plan["from"], plan["to"]]) == :go, do: its_turn(state), else: state
  end

  defp ask_turn(state), do: state

  # Its turn has come. One given to a move that is no more is given back.
  defp its_turn(%{move: nil, move_wanted: %{stage: :queued} = wanted} = state),
    do: look_again(state, wanted)

  defp its_turn(%{move: nil, move_wanted: nil} = state) do
    Turns.done()
    state
  end

  defp its_turn(state), do: state

  # The update is over, and a move was asked for meanwhile: it is worked
  # out again as things are now, and begun (`Loopyard.Agents.move_waited/3`).
  defp move_wanted(
         %{
           pause: nil,
           move: nil,
           move_wanted: %{stage: :waiting} = wanted
         } =
           state
       ),
       do: look_again(state, wanted)

  defp move_wanted(state), do: state

  defp look_again(%{id: id} = state, %{plan: plan, mode: mode} = wanted) do
    Task.start(fn -> Loopyard.Agents.move_waited(id, plan, mode) end)
    wanted_stage(state, :looking, wanted)
  end

  # What the drain asks of an agent that is being moved to another
  # machine: the same steps, in the move's words, and nothing kept with
  # the agent (a server started again puts the move back).
  # What was asked of it is kept with the move: if it does not go on after a
  # restart, the agent is told so (`recover_move/1`).
  defp pause_effect(:say_note, %{pause: %{why: :move}} = state) do
    asked(state, "note")
    say(state, Protocol.user(Handoff.drain_prompt(:machine)), %{"ly" => "drain"})
  end

  defp pause_effect(:interrupt, %{pause: %{why: :move}} = state) do
    asked(state, "interrupt")
    state |> pause_sub_agents() |> ask(:interrupt, :interrupt)
  end

  defp pause_effect({:note, _text}, %{pause: %{why: :move}} = state), do: state
  defp pause_effect(:keep, %{pause: %{why: :move}} = state), do: state

  defp pause_effect(:stop, %{pause: %{why: :move}, move: %{} = move} = state) do
    pause =
      Pause.running(
        state.pause,
        Map.values(state.reader.running),
        Reader.background(state.reader)
      )

    move = move |> step("finish", :done) |> step("stop", :live)

    # Kept before it is asked for: from here a restart goes on with the move.
    stopped =
      stopped(%{
        move
        | drained: pause.how == :noted,
          continue: pause.continue or pause.background != [] or move.refused,
          interrupted: pause.interrupted,
          background: pause.background
      })

    Moves.keep(state.id, Map.put(move.machine, "stopped", stopped), "carrying")
    send_runner(state, {:stop, state.proc})
    stage(%{state | phase: :stopping, pause: pause}, :stopping, move)
  end

  defp pause_effect(:interrupt, state),
    do: state |> pause_sub_agents() |> ask(:interrupt, :interrupt)

  defp pause_effect(:say_note, state),
    do:
      state
      |> pause_sub_agents()
      |> say(Protocol.user(Handoff.update_drain_prompt()), %{"ly" => "update_drain"})

  defp pause_effect(:stop, state) do
    state = pause_sub_agents(state)

    pause =
      Pause.running(
        state.pause,
        Map.values(state.reader.running),
        Reader.background(state.reader)
      )

    send_runner(state, {:stop, state.proc})
    %{state | phase: :stopping, stopping: :update, pause: pause}
  end

  defp pause_effect({:timer, ms}, state) do
    ref = make_ref()
    Process.send_after(self(), {:pause_timeout, ref}, ms)
    state = %{state | pause: %{state.pause | ref: ref}}

    if move_pause?(state),
      do: put_in(state.move.until, Loopyard.now() + ms),
      else: state
  end

  defp pause_effect(:recheck, state) do
    Process.send_after(self(), {:pause_check, state.pause.ref}, 1_000)
    state
  end

  defp pause_effect({:note, text}, state), do: record(state, note("update", %{"text" => text}))

  defp pause_effect(:keep, state) do
    kept = Pause.dump(state.pause)
    if state.agent.paused == kept, do: state, else: save(state, %{state.agent | paused: kept})
  end

  defp pause_effect(:start, state) do
    state = start(state)
    if state.proc == nil, do: pause_do(state, Pause.not_started(state.pause)), else: state
  end

  defp pause_effect(:start_if_waiting, state), do: maybe_start(state)

  defp pause_effect(:flush, state),
    do: if(alive?(state) and state.phase == :ready, do: flush_queue(state), else: state)

  defp pause_effect({:say_continue, how, interrupted, background, resume}, state) do
    # Only a session that is resumed still knows its sub-agents.
    resume = if is_binary(state.agent.session_id), do: resume, else: []

    words =
      Tasks.resume_words(state.kind, Enum.map(resume, &%{id: &1["id"], name: &1["name"]}))

    say(
      state,
      Protocol.user(Handoff.update_continue_prompt(how, interrupted, background, words)),
      %{"ly" => "update_continue"}
    )
  end

  # The agent's own sub-agents that end with its process, seen before each
  # thing that ends them (an interrupt, the note, the stop), without those
  # that finished meanwhile. One a sub-agent started is that one's to ask.
  defp pause_sub_agents(state) do
    seen =
      for %{agent: true, by: nil, tool: tool} = task when is_binary(tool) <-
            Reader.work(state.reader),
          do: %{"id" => task.id, "name" => task.name, "tool" => tool}

    tasks =
      (state.pause.resume ++ seen)
      |> Enum.uniq_by(& &1["id"])
      |> Enum.reject(fn %{"tool" => tool} ->
        match?(
          %{task: %{status: "completed"}},
          Transcript.get(state.transcript, "t:" <> tool)
        )
      end)

    %{state | pause: Pause.resumes(state.pause, tasks)}
  end

  # The process of an agent being drained has ended: it is held (or, when
  # the update was given up on meanwhile, started again at once).
  # Coming to a stop for a move to another machine: the move goes on
  # with what the drain found out.
  defp pause_ended(%{pause: %{why: :move} = pause, move: %{machine: %{}} = move} = state, status) do
    {held, _effects} = Pause.ended(%{pause | release: false})

    move = %{
      move
      | drained: held.how == :noted,
        continue: held.continue or move.refused,
        interrupted: held.interrupted,
        background: held.background
    }

    %{state | pause: nil, move: move}
    |> retire_process()
    |> record(note("exited", %{"why" => "move", "status" => status}))
    |> after_stop()
  end

  defp pause_ended(state, status) do
    pause = state.pause

    state
    |> retire_process()
    |> account_moved()
    |> record(note("exited", %{"why" => "stop", "status" => status}))
    |> pause_do(Pause.ended(pause))
    |> keep_active_at()
  end

  # The process started for the pick up is gone, and none is starting.
  defp pause_not_up(%{proc: nil, pause: %{stage: :starting} = pause} = state),
    do: pause_do(state, Pause.ended(pause))

  defp pause_not_up(state), do: state

  # The process started for the pick up is up.
  defp pause_started(%{pause: %{stage: :starting} = pause} = state),
    do: pause_do(state, Pause.started(pause))

  defp pause_started(state), do: state

  # What its process listed, kept for the agents that are not running
  # (`Loopyard.Inference.Listed`), under the version it runs: the one it
  # said, else the one its start asked for.
  defp heard_models(state) do
    version = state.reader.capabilities["version"] || state.trying

    Listed.keep(
      state.kind,
      state.agent.account_id,
      version,
      Capabilities.models(state.reader.capabilities)
    )

    state
  end

  # As the record has it: from the process still running, else the last one.
  defp heard_before(%{reader: reader} = state) do
    {kind, models, version} =
      case {reader.capabilities, reader.last_models} do
        {%{"models" => [_ | _]} = caps, _} -> {reader.provider, caps["models"], caps["version"]}
        {_, {kind, models}} -> {kind, models, reader.said_version}
        _ -> {reader.provider, [], nil}
      end

    if kind == state.kind,
      do:
        Listed.keep(
          kind,
          state.agent.account_id,
          version,
          Capabilities.models(%{"models" => models})
        )
  end

  # The models to choose from: its process's own list while it has said one,
  # else what the version its next start runs listed for any agent.
  defp offered(state) do
    with [] <- Capabilities.models(state.reader.capabilities),
         [] <- Listed.models(state.kind, state.agent.account_id),
         do: state.models
  end

  # --- telling the screens ---

  defp summary(state),
    do: %{
      agent: state.agent,
      session: Session.snapshot(state),
      status: status(state),
      meter: state.meter,
      models: offered(state),
      model_now: state.model_now,
      effort_now: state.effort_now,
      # What each finished turn cost, newest first (`Loopyard.Inference.Reader`).
      spent: spent_now(state),
      going: Reader.going(state.reader),
      proposals: proposals(state),
      # A move to another machine: under way, or the last one, over.
      move:
        cond do
          match?(%{machine: %{}}, state.move) -> move_view(state, :going)
          state.move == nil and state.move_wanted != nil -> waiting_view(state.move_wanted)
          true -> state.last_move
        end
    }

  # Nobody answered in time. The agent is told so; the conversation keeps
  # what was asked as a decision that expired, which is not an error.
  defp expire_proposal(state, proc, ref, plan) do
    text = "Approval expired. Nothing was authorized. Ask again if still needed."
    send_runner(state, {:proposed, proc, ref, {:error, text}})

    rows = if plan, do: Enum.map(plan.rows, &Tuple.to_list/1), else: []

    state
    |> record(note("expired", %{"title" => plan && plan.title, "rows" => rows}))
    |> publish(true)
  end

  # What waits on the person, oldest first, for the screens.
  defp proposals(state) do
    state.proposals
    |> Enum.map(fn {ref, %{plan: plan, generation: generation}} ->
      Map.merge(Map.delete(plan, :change), %{ref: ref, generation: generation})
    end)
    |> Enum.sort_by(& &1.at)
  end

  # The turn going now counts too, by its tokens so far, so the figure moves
  # while Claude works; what it cost comes with its result.
  defp spent_now(state) do
    case Reader.live_tokens(state.reader) do
      0 ->
        state.reader.spent

      n ->
        [
          %{at: Loopyard.now(), account: state.reader.account, usd: 0, price: :pending, tokens: n}
          | state.reader.spent
        ]
    end
  end

  defp save(state, %Agent{} = agent), do: %{state | agent: Store.put(agent)}

  # The time it last did something, kept with the agent at a turn's end and
  # when it stops, so it keeps its place in the list while at rest.
  defp keep_active_at(%{at: at, agent: %Agent{active_at: at}} = state), do: state

  defp keep_active_at(%{at: at} = state) when is_integer(at),
    do: save(state, %{state.agent | active_at: at})

  defp keep_active_at(state), do: state

  defp status(state) do
    %{
      phase: state.phase,
      # The coding agent being installed on its machine first, by name.
      installing: state.installing && Session.integrations(state.kind).cli,
      steering: :steer in Session.features(state),
      waiting: MapSet.size(state.reader.asks) > 0 or state.proposals != %{},
      asks: asking(state),
      # How many of those are approvals its runner holds (`Loopyard.Actions`).
      proposals: map_size(state.proposals),
      # Refused for a plan's limit and not past its reset.
      limited: limited(state.reader.limited),
      # What an error stopped it with, in a few words, until it goes on.
      trouble: state.reader.trouble,
      # Its account's provider refuses the sign-in, for every agent on it.
      signed_out: Accounts.refused?(Accounts.get(state.agent.account_id)),
      # Waiting for the limit to reset, then going on: whole minutes left.
      resumes_in: resumes_in(state.reader.waiting_until),
      online: state.online,
      settling: settling?(state),
      moving: state.move && state.move.to,
      # The machine it is being carried to, while it is.
      moving_machine: state.move && state.move.machine && state.move.machine["to"],
      # Held still for an update of its machine: `:draining`, `:held`,
      # `:starting`, or nil.
      update: if(move_pause?(state), do: nil, else: Pause.word(state.pause)),
      # Its turn (or what it left going) is being let finish first: Stop
      # now would skip that.
      finishing: not move_pause?(state) and Pause.waiting?(state.pause),
      # The version its coding agent says it runs, once it has.
      version: state.version_now || state.reader.said_version,
      at: state.at,
      queued: map_size(state.reader.pending),
      # Commands Claude left running after its turn ended.
      background: length(Reader.background(state.reader)),
      # What is going on now, counted: sub-agents and background commands.
      agents: Enum.count(Reader.going(state.reader), & &1.agent),
      commands: Enum.count(Reader.going(state.reader), &(not &1.agent)),
      # The same by name, and since when: what a stop of it would cut
      # (`Loopyard.Updates.Machine.plan/1`).
      work: Reader.work(state.reader),
      activity: state.activity,
      interrupt: if(is_reference(state.interrupt), do: :pending, else: state.interrupt),
      doing: state.phase == :working && state.doing,
      since: state.phase == :working && state.since,
      # In thousands: the screens hear when the figure they show moves.
      tokens_k: div(Reader.live_tokens(state.reader), 1000)
    }
  end

  # Claude's own steps and words (not a sub-agent's), each in a few words.
  defp doing(%{kind: :plan, parent: nil}), do: "Planning"
  defp doing(%{kind: :tool, parent: nil, name: name, input: input}), do: step_words(name, input)

  defp doing(%{kind: :text, parent: nil, text: text}) when is_binary(text) do
    case text
         |> String.split("\n", trim: true)
         |> Enum.map(&String.trim/1)
         |> Enum.reject(&(&1 == "")) do
      [] -> nil
      lines -> lines |> List.last() |> String.trim_leading("#") |> String.trim() |> clip()
    end
  end

  defp doing(_item), do: nil

  defp step_words("Bash", %{"description" => text}) when is_binary(text), do: clip(text)
  defp step_words("Bash", %{"command" => text}) when is_binary(text), do: clip("Running " <> text)

  defp step_words("Read", %{"file_path" => path}) when is_binary(path),
    do: "Reading " <> Path.basename(path)

  defp step_words(tool, %{"file_path" => path})
       when tool in ~w(Edit Write MultiEdit) and is_binary(path),
       do: "Editing " <> Path.basename(path)

  defp step_words(tool, %{"pattern" => text}) when tool in ~w(Grep Glob) and is_binary(text),
    do: clip("Searching for " <> text)

  defp step_words("WebSearch", %{"query" => text}) when is_binary(text),
    do: clip("Searching the web for " <> text)

  defp step_words("WebFetch", %{"url" => url}) when is_binary(url),
    do: "Reading " <> (URI.parse(url).host || "a web page")

  defp step_words(tool, %{"description" => text}) when tool in ~w(Agent Task) and is_binary(text),
    do: clip("Sub-agent: " <> text)

  defp step_words("TodoWrite", _input), do: "Planning"

  defp step_words(tool, _input)
       when tool in ~w(mcp__loopyard__confirm mcp__loopyard__do_action),
       do: "Waiting for your approval"

  defp step_words("mcp__" <> rest, _input),
    do: "Using " <> (rest |> String.split("__") |> List.last())

  defp step_words(tool, _input) when is_binary(tool), do: "Using " <> tool
  defp step_words(_tool, _input), do: nil

  defp clip(text) do
    text = text |> String.split("\n") |> hd() |> String.trim()
    if String.length(text) > 90, do: String.slice(text, 0, 89) <> "…", else: text
  end

  defp limited(%{resets: resets} = limit) when is_integer(resets),
    do: if(resets > Loopyard.now(), do: limit)

  defp limited(limit), do: limit

  defp resumes_in(nil), do: nil
  defp resumes_in(until), do: max(div(until + wait_slack() - Loopyard.now(), 60_000), 0)

  defp publish(state, force \\ false) do
    state = if state.phase == :working, do: state, else: %{state | interrupt: nil}
    state = Recovery.resume(state)
    status = status(state)
    going = Reader.going(state.reader)

    state =
      cond do
        force or status != state.status ->
          Registry.update_value(Loopyard.Agents.Registry, state.id, fn _ -> status end)
          Loopyard.broadcast("agents", {:agent_status, state.id, status})
          Loopyard.broadcast("agent:" <> state.id, {:agent_view, state.id})
          %{state | status: status, going: going}

        # A sub-agent starts or ends in the middle of a turn, which leaves the
        # state as it was: only the agent's own screens list what is going on.
        going != state.going ->
          Loopyard.broadcast("agent:" <> state.id, {:agent_view, state.id})
          %{state | going: going}

        true ->
          state
      end

    if MapSet.size(state.dirty) > 0 and state.flush == nil,
      do: %{state | flush: Process.send_after(self(), :flush, @flush_ms)},
      else: state
  end

  defp schedule_ack(%{ack: nil} = state),
    do: %{state | ack: Process.send_after(self(), :ack, @ack_ms)}

  defp schedule_ack(state), do: state

  defp cancel(nil), do: nil

  defp cancel(timer) do
    Process.cancel_timer(timer)
    nil
  end
end
