defmodule Loopyard.Inference.Reader do
  @moduledoc """
  Reads an agent's record (`Loopyard.Agents.Log`) one entry at a time and says
  what each entry means: changes to the conversation on screen, and facts the
  agent's server acts on.

  Claude Code and the ACP bridge both emit these events. This is a
  pure fold: the same entries always give the same result, so the conversation
  can be rebuilt from the record at any time, and a better reading here applies
  to everything already recorded.

  `read/2` returns the new reader and a list of operations:

    * `{:put, item}` / `{:patch, id, fields}` / `{:merge, id, key, fields}` —
      changes to `Loopyard.Transcript`
    * `{:turn, :open | :closed}` — The agent started or finished working
    * `{:session, id}` / `{:model, name}` — from the agent’s `init`
    * `{:limits, info}` — the account's limit windows, as the agent reported them
    * `{:meter, map}` — context tokens in use, the window, the running cost
    * `{:ask, request_id}` — The agent is waiting for an answer (a question or a
      permission); the item was put just before
    * `{:response, request_id, subtype, body}` — the answer to one of
      Loopyard's own requests
    * `{:unsupported, request_id}` — a request from the CLI Loopyard has no
      answer for and must refuse so the CLI does not wait
    * `{:api_error, kind}` — the API refused the turn (`"rate_limit"`, …)
  """

  alias Loopyard.Inference.{Approvals, Plans, Providers, Steering, Tasks, Usage, StreamJSON}
  defdelegate live_tokens(r), to: Usage

  @doc """
  The models to offer: what the running process listed, else what the last
  process of this provider listed, else none (the caller's own short list).
  """
  def models(%__MODULE__{} = r) do
    case Loopyard.Inference.Capabilities.models(r.capabilities) do
      [] ->
        case r.last_models do
          {provider, models} when provider == r.provider ->
            Loopyard.Inference.Capabilities.models(%{"models" => models})

          _ ->
            []
        end

      models ->
        models
    end
  end

  defstruct incarnation: nil,
            provider: "claude",
            harness: nil,
            capabilities: %{},
            # The models the last process listed: {provider, the list as sent}.
            # A process says them once, as it starts. One whose list was lost
            # (a line that could not be read) must not leave the picker with
            # the two models built in.
            last_models: nil,
            last_efforts: nil,
            plan_calls: %{},
            plans: %{},
            blocks: %{},
            live: %{},
            running: %{},
            asks: MapSet.new(),
            tasks: %{},
            # Every task not yet over (a sub-agent or a command): task =>
            # `%{tool: id or nil, description: text, agent: boolean,
            # background: boolean, by: the sub-agent's call or nil}`. One in
            # the background outlives its turn.
            open: %{},
            # The account a move just went to: the start on it that follows
            # is the move's own, already said by its card.
            moved_to: nil,
            # A call made inside a sub-agent => that sub-agent's call, kept
            # while the sub-agent runs, so a task it starts says whose it is.
            callers: %{},
            # When the entry being read was written.
            at: nil,
            turn_open: false,
            proc: :none,
            # A person's messages not yet handed to any process: entry => message.
            pending: %{},
            steers: %{},
            steer_deferred: false,
            # The number of the last line written to the process that is up, and
            # the lines the runner has not yet said it wrote:
            # number => {entry to send again to the next process, or nil; message}.
            input: 0,
            flying: %{},
            # The account the last process was started on, Claude's session and
            # its running total, and what each finished turn cost (newest first):
            # `%{at: ms, account: id, usd: number, tokens: count}`.
            account: nil,
            session: nil,
            usage_model: nil,
            legacy_usage: false,
            # The version its running CLI said it is, read again from the
            # log after a restart of the server; nil until it says.
            said_version: nil,
            cost: 0,
            # Every running total Claude has reported since Loopyard last
            # started it afresh.
            totals: [],
            spent: [],
            # The turn going now, before its result says what it cost: the
            # tokens of each message so far, by message id (a message's
            # usage comes again with each of its parts).
            turn_tokens: %{},
            # Refused for a plan's limit, until a reply comes through again:
            # `%{text: what Claude said, short; resets: ms or nil}`.
            limited: nil,
            # What an error stopped it with, in a few words for its badge,
            # until it goes on: nil while nothing did (`stopped_by/2`).
            trouble: nil,
            # The turn being read has said so in the conversation already.
            limit_said: false,
            # The line that said the last limit: a wait for it takes its place.
            limit_note: nil,
            # The last limit of a model's own Claude named, the agent's or a
            # sub-agent's: `{"fable", resets ms}`, for the account to keep.
            model_out: nil,
            # Refusals at a limit, the agent's own, counted: a wait starts
            # for one it has not waited for (`wait_seen`).
            refusals: 0,
            # Waiting for the limit to reset, then going on by itself: when
            # (ms). Nil when not waiting.
            waiting_until: nil,
            # The refusals there were when the last wait began.
            wait_seen: 0,
            # How many times it has gone on and been refused again since a
            # reply last came through: each waits longer.
            wait_tries: 0,
            # It went on by itself and no reply has come since.
            resumed: false,
            # The person said not to wait: no wait until a reply comes.
            wait_stopped: false,
            # The last message of Claude's own (not a sub-agent's) in the
            # session, by its id there: where a rewind to the next message
            # of the person's resumes.
            last_uuid: nil

  @output_limit 30_000

  @doc "Read one entry of the record."
  def read(%__MODULE__{} = r, entry) do
    {r, ops} = entry(r, entry)
    {%{r | trouble: stopped_by(entry, r.trouble)}, ops}
  end

  # What an error stopped the agent with, once `entry` is read. Only an error
  # it cannot go on from by itself: one it worked past, and a limit it waits
  # out, are lines in the conversation and no more. Any next step ends it.
  defp stopped_by(%{"k" => "note", "e" => e} = entry, was) do
    case e do
      "start_failed" ->
        if entry["wait"], do: nil, else: "Couldn't start"

      "exited" ->
        cond do
          # The line that follows says it.
          entry["why"] == "handled" -> was
          entry["why"] in ["stop", "move"] -> nil
          elem(unexpected(entry), 0) == :error -> "Stopped on an error"
          true -> nil
        end

      "error" ->
        if sign_in(entry) == %{}, do: entry["stops"] || was, else: "Can't sign in"

      "harness" ->
        entry["stops"] || was

      e when e in ["starting", "installing", "moved", "gone"] ->
        nil

      _ ->
        was
    end
  end

  defp stopped_by(%{"k" => "out", "m" => %{"type" => "result"} = m}, _was) do
    aborted? =
      is_binary(m["terminal_reason"]) and String.starts_with?(m["terminal_reason"], "aborted")

    if m["is_error"] == true and not aborted? and not Usage.limit?(m),
      do: "Stopped on an error"
  end

  defp stopped_by(%{"k" => "out", "m" => %{"type" => "assistant"} = m}, was),
    do: if(m["parent_tool_use_id"] || m["error"], do: was)

  defp stopped_by(%{"k" => "in", "m" => %{"type" => "user"}, "d" => false}, was), do: was
  defp stopped_by(%{"k" => "in", "m" => %{"type" => "user"}}, _was), do: nil
  defp stopped_by(%{"k" => k}, _was) when k in ["sent", "rewind"], do: nil
  defp stopped_by(_entry, was), do: was

  defp entry(%__MODULE__{} = r, %{"k" => "out", "m" => %{} = m} = entry),
    do: out(%{r | at: entry["t"]} |> up() |> Usage.spend(m, entry["t"]) |> last_said(m), m)

  # The person took back message `of` and all after it. The conversation goes
  # back to before it; the session to the point recorded with it.
  defp entry(%__MODULE__{} = r, %{"k" => "rewind", "of" => n} = entry) do
    {%{
       r
       | last_uuid: entry["at"],
         session: entry["session"],
         tasks: %{},
         plans: %{},
         plan_calls: %{},
         open: %{},
         callers: %{},
         running: %{},
         turn_open: false
     }, [{:rewind, "u:#{n}", note_item("rewind:#{n}", :info, nil, nil, entry)}]}
  end

  defp entry(%__MODULE__{} = r, %{"k" => "raw"}), do: {up(r), []}
  defp entry(%__MODULE__{} = r, %{"k" => "in", "m" => %{} = m} = entry), do: sent(r, m, entry)

  # What was waiting is handed over, all of it as one message: `of` is the
  # messages it is made of (one number in logs from before they were batched).
  defp entry(%__MODULE__{} = r, %{"k" => "sent", "of" => of} = entry) do
    pairs = for n <- List.wrap(of), m = r.pending[n], do: {n, m}
    r = fly(r, entry, pairs, together(Enum.map(pairs, &elem(&1, 1))))

    ops =
      Enum.flat_map(pairs, fn {n, _} ->
        [{:patch, "u:#{n}", %{waiting: false}}, {:move, "u:#{n}"}]
      end)

    {%{r | pending: Map.drop(r.pending, List.wrap(of)), turn_open: true}, ops ++ [{:turn, :open}]}
  end

  # A message that was waiting was taken back before it was sent.
  defp entry(%__MODULE__{} = r, %{"k" => "drop", "of" => n}),
    do:
      {%{r | pending: Map.delete(r.pending, n)},
       [{:patch, "u:#{n}", %{waiting: false, gone: true}}]}

  # The runner wrote the process's input up to line `x`.
  defp entry(%__MODULE__{} = r, %{"k" => "taken", "x" => x}) when is_integer(x),
    do: {%{r | flying: Map.reject(r.flying, fn {n, _} -> n <= x end)}, []}

  defp entry(%__MODULE__{} = r, %{"k" => "note"} = entry), do: note(%{r | at: entry["t"]}, entry)
  defp entry(%__MODULE__{} = r, _entry), do: {r, []}

  # A line handed to the process that is up stays here until the runner says
  # it wrote it. Lines from before input was numbered carry no number.
  defp fly(r, %{"x" => x}, back, %{} = m) when is_integer(x),
    do: %{r | input: x, flying: Map.put(r.flying, x, {back, m})}

  defp fly(r, _entry, _back, _m), do: r

  # The process is over, or another is starting. What a person said and the
  # process never took goes to the next one; anything else it was owed (an
  # answer, an interrupt, Loopyard's own asides) meant something only to it.
  defp grounded(r) do
    r =
      case r.capabilities do
        %{"models" => [_ | _] = models} -> %{r | last_models: {r.provider, models}}
        _ -> r
      end

    back = for {_x, {back, m}} <- r.flying, pair <- owed(back, m), into: %{}, do: pair

    %{
      r
      | capabilities: %{},
        plans: %{},
        plan_calls: %{},
        steer_deferred: false,
        flying: %{},
        input: 0,
        pending: Map.merge(r.pending, back)
    }
  end

  @doc "Several messages from the person as the one message the agent is given."
  def together([one]), do: one

  def together([first | _] = messages),
    do:
      put_in(
        first,
        ["message", "content"],
        Enum.flat_map(messages, &List.wrap(&1["message"]["content"]))
      )

  def together([]), do: nil

  # The messages a line was made of, to wait again.
  defp owed(nil, _m), do: []
  defp owed({:native, _}, _m), do: []
  defp owed(pairs, _m) when is_list(pairs), do: pairs
  defp owed(n, m), do: [{n, m}]

  # A process is up once it has printed a line.
  defp up(%__MODULE__{proc: proc} = r) when proc in [:starting, :started],
    do: %{r | proc: :running}

  defp up(r), do: r

  defdelegate background(r), to: Tasks
  defdelegate going(r), to: Tasks
  defdelegate work(r), to: Tasks
  defdelegate part_of?(item, tool, task), to: Tasks

  # --- what Loopyard wrote to the agent ---

  defp last_said(r, %{"type" => "assistant", "uuid" => uuid} = m) when is_binary(uuid),
    do: if(m["parent_tool_use_id"], do: r, else: %{r | last_uuid: uuid})

  defp last_said(r, %{"type" => "result", "session_id" => session, "checkpoint" => cursor})
       when session == r.session and (is_binary(cursor) or is_nil(cursor)),
       do: %{r | last_uuid: cursor}

  defp last_said(r, _m), do: r

  defp sent(r, %{"type" => "user", "message" => %{"content" => content}} = m, entry) do
    n = entry["n"]
    r = if entry["d"] == false, do: %{r | pending: Map.put(r.pending, n, m)}, else: r
    r = Steering.track(r, n, m)
    sending = Map.has_key?(r.steers, n)

    back =
      cond do
        entry["native"] -> {:native, n}
        entry["ly"] || sending -> nil
        true -> n
      end

    r = fly(r, entry, back, m)

    item =
      case entry["ly"] do
        nil ->
          %{
            id: "u:#{n}",
            kind: :user,
            text: entry["peer_text"] || text(content),
            sender: entry["sender"],
            native: entry["native"] == true,
            images: images(content),
            files: files(content),
            by: entry["by"],
            stamp: entry["stamp"],
            at: entry["t"],
            n: n,
            waiting: entry["d"] == false or sending,
            sending: sending,
            # Where Claude's session stood just before it: a rewind to this
            # message resumes there.
            before: %{session: r.session, at: Loopyard.Inference.Rewind.before_message(r)}
          }

        why ->
          note_item("u:#{n}", :info, ly(why), nil, entry)
      end

    # A message kept back starts no turn: it has not reached Claude.
    if entry["d"] == false,
      do: {r, [{:put, item}]},
      else: {%{r | turn_open: true}, [{:put, item}, {:turn, :open}]}
  end

  defp sent(
         r,
         %{"type" => "control_response", "response" => %{"request_id" => rid} = response} = m,
         entry
       ) do
    fields =
      case response["response"] do
        %{"behavior" => "allow", "updatedInput" => %{"answers" => %{} = answers}} ->
          %{status: :answered, answers: answers}

        %{"behavior" => "allow"} ->
          %{status: :allowed}

        %{"behavior" => "deny", "message" => "Replied in a message" <> _} ->
          %{status: :replied}

        %{"behavior" => "deny"} ->
          %{status: :denied}

        _ ->
          %{status: :cancelled}
      end

    # Answered by the shared settings, not by a person (`Loopyard.AgentSettings`).
    fields = if entry["ly"] == "settings", do: Map.put(fields, :by, :settings), else: fields

    r = fly(r, entry, nil, m)
    {%{r | asks: MapSet.delete(r.asks, rid)}, [{:patch, "ask:" <> rid, fields}]}
  end

  defp sent(r, m, entry), do: {fly(r, entry, nil, m), []}

  # Said matter-of-factly while Loopyard sees to it. Red only where a person
  # has something to do.
  defp unexpected(%{"then" => "again"} = entry),
    do:
      {:info,
       "#{how_it_ended(entry)} Loopyard started it again and asked it to pick up its work."}

  defp unexpected(%{"then" => "enough"} = entry),
    do:
      {:error,
       "#{how_it_ended(entry)} It keeps happening, so it was not started again. " <>
         "Send a message to try once more."}

  defp unexpected(%{"status" => status} = entry) when status in [129, 130, 137, 143],
    do: {:info, "#{how_it_ended(entry)} The next message starts it again."}

  defp unexpected(entry), do: {:error, how_it_ended(entry)}

  # Ended by a signal: by something outside it, which is not its own doing.
  defp how_it_ended(%{"status" => status}) when status in [129, 130, 137, 143],
    do: "Something on the machine stopped the agent's process (exit #{status})."

  defp how_it_ended(%{"status" => status}),
    do: "The agent stopped unexpectedly (exit #{status})."

  defp ly("reconnect"), do: "Asked the agent to reconnect its tools."
  defp ly("drain"), do: "Asked the agent for a note of where it is, before moving."
  defp ly("continue"), do: "Asked the agent to continue."
  defp ly("again"), do: "Told the agent it was stopped part-way, and to carry on."
  defp ly("update_drain"), do: "Asked the agent for a note of where it is, before the update."
  defp ly("update_continue"), do: "Told the agent the update is done, and to carry on."
  defp ly("resume"), do: "The limit reset. Asked the agent to go on."
  defp ly("rebuild"), do: "Gave the agent the record of this conversation to continue from."

  defp ly("arrived"),
    do: "Told the agent it is on another machine now, and to check what it needs is there."

  defp ly("rewound"), do: "Told the agent about the rewind, and what was changed after it."
  defp ly("health"), do: "Told the agent how its machine and account are doing."
  defp ly(_), do: "Loopyard sent a message."

  # --- what the agent printed ---

  defp negotiate(r, %{"parent_tool_use_id" => id}) when not is_nil(id), do: r

  defp negotiate(r, m) do
    adapter = Providers.fetch(r.provider)
    # A config snapshot replaces model options but the command catalog has
    # its own update stream. Both expire when the process is grounded.
    caps =
      if is_map(m["capabilities"]) do
        keys = ~w(commands command_digest version)
        Map.merge(Map.drop(m["capabilities"], keys), Map.take(r.capabilities, keys))
      else
        r.capabilities
      end

    caps = Loopyard.Inference.Controls.observe(adapter[:controls], caps, m)
    caps = Loopyard.Inference.Commands.observe(adapter[:commands], caps, m)

    version = StreamJSON.version(m)

    if is_binary(version),
      do: %{r | capabilities: Map.put(caps, "version", version), said_version: version},
      else: %{r | capabilities: caps}
  end

  defp out(r, %{"type" => "system", "subtype" => kind} = m)
       when kind in ~w(available_commands status), do: {negotiate(r, m), []}

  defp out(r, %{"type" => "system", "subtype" => "init", "parent_tool_use_id" => id})
       when not is_nil(id), do: {r, []}

  defp out(r, %{"type" => "system", "subtype" => "init"} = m) do
    r = negotiate(r, m)

    # Keep only the last model's choices across a stop. Runtime permissions
    # and steering still belong exclusively to the running process.
    r =
      case m["capabilities"] do
        %{"efforts" => levels} when is_list(levels) ->
          %{r | last_efforts: {r.provider, r.account, m["model"], levels}}

        _ ->
          r
      end

    {r,
     for(
       {key, value} <- [
         session: m["session_id"],
         model: m["model"],
         version: StreamJSON.version(m)
       ],
       is_binary(value),
       do: {key, value}
     )}
  end

  defp out(r, %{"type" => "system", "subtype" => kind} = message)
       when kind in ~w(task_started task_updated task_progress task_notification background_tasks_changed),
       do: Providers.fetch(r.provider).tasks.read(r, message)

  defp out(
         r,
         %{
           "type" => "stream_event",
           "event" => %{"type" => "content_block_delta", "index" => index} = event
         } = m
       ) do
    with %{"type" => "text_delta", "text" => more} <- event["delta"],
         mid when is_binary(mid) <- m["api_message_id"] do
      # A resumed harness can reuse a message id and start its stream at
      # zero. Never replace a completed block. Replay sees only completed
      # messages, so the live row must use the same next index as block/5.
      index = max(index, Map.get(r.blocks, mid, 0))
      text = Map.get(r.live, {mid, index}, "") <> more

      item = %{
        id: "m:#{mid}:#{index}",
        kind: :text,
        text: text,
        streaming: true,
        parent: m["parent_tool_use_id"],
        child: task_child?(r, m["parent_tool_use_id"])
      }

      {%{r | live: Map.put(r.live, {mid, index}, text)}, [{:put, item}]}
    else
      _ -> {r, []}
    end
  end

  # A limit's refusal comes as a message of Claude's, from the agent and again
  # from each of its sub-agents, and once more as the turn's result. It is
  # said once, as a line of its own; the agent is limited until a reply comes
  # through again (`limited`), which its state shows. Each turn that follows
  # (a message and a note sent together are two) is refused in the same
  # words, and those are not said again.
  defp out(
         r,
         %{"type" => "assistant", "is_api_error_message" => true, "error" => "rate_limit"} = m
       ) do
    r = %{
      r
      | model_out: Usage.model_out(m, text(get_in(m, ["message", "content"]))) || r.model_out
    }

    cond do
      # A sub-agent's: its own card says it stopped.
      m["parent_tool_use_id"] || m["agent_id"] ->
        {r, []}

      true ->
        resets = get_in(m, ["api_error_params", "rate_limit_info", "resetsAt"])
        # A reset known is waited for, and the wait says what else there is.
        text =
          m |> get_in(["message", "content"]) |> text() |> Usage.limit_text(is_integer(resets))

        said? = r.limit_said or match?(%{text: ^text}, r.limited)

        r = %{
          r
          | limited: %{
              text: text,
              resets: if(is_integer(resets), do: resets * 1_000),
              # When it was hit: a wait's bar fills from here.
              at: (r.limited && r.limited[:at]) || r.at
            },
            limit_said: true,
            refusals: r.refusals + 1
        }

        id = "limit:" <> (get_in(m, ["message", "id"]) || "#{r.at}")
        said = if said?, do: [], else: [{:put, note_item(id, :error, text, nil, %{"t" => r.at})}]
        r = if said?, do: r, else: %{r | limit_note: id}
        {r, said ++ api_error(m["error"])}
    end
  end

  defp out(
         r,
         %{"type" => "assistant", "message" => %{"id" => mid, "content" => content} = message} = m
       )
       when is_list(content) do
    parent = m["parent_tool_use_id"]
    # A reply of the agent's own: whatever limit it was at is behind it, and
    # a wait for it is over.
    {r, passed} =
      if parent == nil and m["error"] == nil,
        do: wait_passed(%{r | limited: nil}),
        else: {r, []}

    {r, ops} =
      Enum.reduce(content, {r, []}, fn block, {r, ops} ->
        index = Map.get(r.blocks, mid, 0)

        {r, more} =
          block(%{r | blocks: Map.put(r.blocks, mid, index + 1)}, block, mid, index, parent)

        {r, ops ++ more}
      end)

    {r, passed ++ ops ++ Usage.usage(message["usage"], parent) ++ api_error(m["error"])}
  end

  defp out(r, %{"type" => "user", "message" => %{"content" => content}} = m)
       when is_list(content) do
    Enum.reduce(content, {r, []}, fn
      %{"type" => "tool_result", "tool_use_id" => tool} = block, {r, ops} ->
        output = block["content"] |> text() |> clip()

        fields = %{
          status: if(block["is_error"] == true, do: :error, else: :ok),
          output: output,
          images: images(block["content"])
        }

        fields =
          if block["integration"] == "image",
            do: Map.put(fields, :integration, :image),
            else: fields

        {r, more} = Plans.finish(r, tool, fields)

        {r,
         ops ++
           more ++
           Providers.fetch(r.provider).tasks.writes_to(m["tool_use_result"], tool, output)}

      _other, acc ->
        acc
    end)
  end

  defp out(r, %{"type" => "rate_limit_event", "rate_limit_info" => %{} = info}),
    do: {r, [{:limits, info}]}

  defp out(r, %{"type" => "steer_response", "of" => n, "status" => status}),
    do: Steering.settle(r, n, status)

  defp out(r, %{"type" => "result"} = m) do
    closed? = m["queued_turn_count"] in [nil, 0]

    note =
      cond do
        is_binary(m["terminal_reason"]) and String.starts_with?(m["terminal_reason"], "aborted") ->
          [{:put, note_item("r:#{m["uuid"]}", :info, "Interrupted.", nil, %{})}]

        # Said already, when the limit's message came.
        m["is_error"] == true and r.limit_said and Usage.limit?(m) ->
          []

        m["is_error"] == true and Usage.limit?(m) ->
          [{:put, note_item("r:#{m["uuid"]}", :error, Usage.limit_text(error_text(m)), nil, %{})}]

        m["is_error"] == true ->
          [{:put, note_item("r:#{m["uuid"]}", :error, error_text(m), nil, %{})}]

        true ->
          []
      end

    # A stream that never got its final message is still closed by the turn.
    settle =
      for {{mid, index}, _text} <- r.live, do: {:patch, "m:#{mid}:#{index}", %{streaming: false}}

    r = %{
      r
      | turn_open: not closed?,
        plans: Map.delete(r.plans, nil),
        plan_calls: Map.reject(r.plan_calls, fn {_, {item, _}} -> is_nil(item.parent) end),
        steer_deferred: not closed? and r.steer_deferred,
        live: %{},
        limit_said: false
    }

    {r, settle ++ note ++ Usage.meter(m) ++ if(closed?, do: [{:turn, :closed}], else: [])}
  end

  defp out(r, %{
         "type" => "control_request",
         "request_id" => rid,
         "request" => %{"subtype" => "can_use_tool"} = request
       }) do
    Approvals.read(r, rid, request)
  end

  defp out(r, %{"type" => "control_request", "request_id" => rid}), do: {r, [{:unsupported, rid}]}

  defp out(r, %{"type" => "control_cancel_request", "request_id" => rid}),
    do:
      {%{r | asks: MapSet.delete(r.asks, rid)}, [{:patch, "ask:" <> rid, %{status: :cancelled}}]}

  # A child cannot acknowledge or reconfigure the parent's control channel.
  defp out(r, %{"type" => "control_response", "parent_tool_use_id" => id})
       when not is_nil(id), do: {r, []}

  # A refusal's words and what still holds are beside its subtype, not in a
  # `response` of their own.
  defp out(
         r,
         %{"type" => "control_response", "response" => %{"request_id" => rid} = response} = m
       ) do
    r = negotiate(r, m)

    r =
      case response["response"] do
        %{"models" => models} when is_list(models) -> put_in(r.capabilities["models"], models)
        %{"applied" => %{"effort" => effort}} -> put_in(r.capabilities["effort"], effort)
        _ -> r
      end

    {r,
     [
       {:response, rid, response["subtype"],
        response["response"] || Map.drop(response, ["request_id", "subtype"])}
     ]}
  end

  defp out(r, _other), do: {r, []}

  # One block of an assistant message. Claude prints a message one finished
  # block per line, in order, so the block's place in the message is how its
  # streamed text (keyed by the API's block index) is matched to it.
  defp block(r, %{"type" => "text", "text" => text}, mid, index, parent)
       when is_binary(text) and text != "" do
    {key, r} = settle(r, mid, index, text)

    {r,
     [
       {:put,
        %{
          id: key,
          kind: :text,
          text: text,
          streaming: false,
          parent: parent,
          child: task_child?(r, parent)
        }}
     ]}
  end

  defp block(r, %{"type" => "thinking", "thinking" => text}, mid, index, parent)
       when is_binary(text) and text != "",
       do:
         {r,
          [
            {:put,
             %{
               id: "m:#{mid}:#{index}",
               kind: :thinking,
               text: text,
               parent: parent,
               child: task_child?(r, parent)
             }}
          ]}

  # The question itself arrives as a request and is shown as a card.
  defp block(r, %{"type" => "tool_use", "name" => "AskUserQuestion"}, _mid, _index, _parent),
    do: {r, []}

  defp block(
         r,
         %{"type" => "tool_use", "id" => tool, "name" => name} = block,
         mid,
         _index,
         parent
       ) do
    {name, input} = StreamJSON.tool_display(mid, name, block["input"] || %{})

    item = %{
      id: "t:" <> tool,
      kind: :tool,
      name: name,
      input: input,
      status: :running,
      output: nil,
      images: [],
      parent: parent,
      child: task_child?(r, parent),
      task: nil
    }

    r = if item.child, do: %{r | callers: Map.put(r.callers, tool, parent)}, else: r
    Plans.start(r, tool, item, Providers.fetch(r.provider))
  end

  defp block(r, _block, _mid, _index, _parent), do: {r, []}

  defp task_child?(r, parent) when is_binary(parent),
    do: Enum.any?(r.tasks, fn {_, tool} -> tool == parent end)

  defp task_child?(_, _), do: false

  # The id of the item a finished text block replaces: the streamed one at the
  # same index, or, should the indexes ever disagree, the streamed one of the
  # same message that this text continues.
  defp settle(r, mid, index, text) do
    key =
      cond do
        is_map_key(r.live, {mid, index}) ->
          {mid, index}

        true ->
          Enum.find_value(r.live, fn {{m, _} = key, partial} ->
            m == mid and String.starts_with?(text, partial) and key
          end)
      end

    case key do
      {m, i} -> {"m:#{m}:#{i}", %{r | live: Map.delete(r.live, key)}}
      _ -> {"m:#{mid}:#{index}", r}
    end
  end

  defp api_error(kind) when is_binary(kind), do: [{:api_error, kind}]
  defp api_error(_), do: []

  # A reply came through: any wait is over (the person moved the agent to
  # another model or account), and the next limit starts afresh.
  defp wait_passed(r) do
    ops =
      if r.waiting_until, do: [{:patch, "wait:#{r.waiting_until}", %{status: :passed}}], else: []

    {%{r | waiting_until: nil, wait_tries: 0, resumed: false, wait_stopped: false}, ops}
  end

  defp error_text(m) do
    case m["result"] do
      text when is_binary(text) and text != "" -> text
      _ -> "The turn ended with an error (#{m["subtype"] || "unknown"})."
    end
  end

  # --- what Loopyard itself did or saw ---

  defp note(r, %{"e" => "starting"} = entry) do
    {r, ops} = Tasks.close(r)
    commands = Loopyard.Inference.Commands.unconfirmed(r)
    {r, receipts} = Steering.close(r)
    r = if entry["resume"] == false, do: %{r | cost: 0, totals: []}, else: r

    {%{
       grounded(r)
       | incarnation: entry["i"],
         provider: Providers.recorded(entry),
         usage_model: nil,
         said_version: nil,
         legacy_usage: is_nil(entry["provider"]) and is_nil(entry["harness"]),
         harness: entry["harness"],
         proc: :starting
     }, ops ++ commands ++ receipts}
  end

  defp note(r, %{"e" => "started"} = entry) do
    item =
      note_item("n:#{entry["n"]}", :quiet, "Started", nil, entry)
      |> Map.put(:account, entry["account"])

    ops = if r.moved_to == entry["account"], do: [], else: [{:put, item}]
    {%{r | proc: :started, account: entry["account"], moved_to: nil}, ops}
  end

  # Waiting for a pinned version to be fetched (again) first: nothing has
  # gone wrong, and it starts by itself.
  defp note(r, %{"e" => "start_failed", "wait" => true} = entry),
    do: ended(r, [{:put, note_item("n:#{entry["n"]}", :info, entry["reason"], nil, entry)}])

  defp note(r, %{"e" => "installing"} = entry),
    do:
      {r,
       [
         {:put,
          note_item(
            "n:#{entry["n"]}",
            :info,
            "#{entry["cli"] || "The coding agent"} is not on this machine yet, so Loopyard is installing it. The agent starts when it is there.",
            nil,
            entry
          )}
       ]}

  defp note(r, %{"e" => "start_failed"} = entry),
    do:
      ended(r, [
        {:put,
         note_item("n:#{entry["n"]}", :error, "Could not start: #{entry["reason"]}", nil, entry)}
      ])

  defp note(r, %{"e" => "exited"} = entry) do
    item =
      case entry["why"] do
        "stop" ->
          [{:put, note_item("n:#{entry["n"]}", :quiet, "Stopped.", nil, entry)}]

        "move" ->
          []

        # Ended before its version showed it works, and what happened next
        # (going back, or why not) is the line that follows.
        "handled" ->
          []

        _ ->
          {tone, text} = unexpected(entry)

          [
            {:put,
             "n:#{entry["n"]}"
             |> note_item(tone, text, blank(entry["tail"]), entry)
             |> Map.put(:picked_up, entry["then"] == "again")}
          ]
      end

    ended(r, item)
  end

  # Not an error: nothing is asked of the person, and the next message starts
  # Claude again where the conversation left off.
  defp note(r, %{"e" => "gone"} = entry),
    do:
      ended(r, [
        {:put,
         note_item(
           "n:#{entry["n"]}",
           :info,
           "The agent was no longer running on the machine. The next message starts it again.",
           nil,
           entry
         )}
      ])

  # Refused at a limit that resets at a known time: the agent waits for it,
  # then goes on by itself, unless the person says not to.
  # `try` is 0 for a reset Claude named, and counts the tries after going on
  # was refused again.
  defp note(r, %{"e" => "wait", "until" => until} = entry) when is_integer(until) do
    try = entry["try"] || 0

    item = %{
      id: "wait:#{until}",
      kind: :wait,
      until: until,
      try: try,
      status: :waiting,
      # Which limit, in Claude's words, for the card to say.
      limit: r.limited && r.limited.text,
      since: (r.limited && r.limited[:at]) || entry["t"],
      at: entry["t"]
    }

    # The wait says the limit itself: the line that said it is folded away.
    fold = if r.limit_note, do: [{:patch, r.limit_note, %{folded: true}}], else: []

    {%{r | waiting_until: until, wait_seen: r.refusals, wait_tries: try}, fold ++ [{:put, item}]}
  end

  # The wait is over: `how` is "resumed" (the time came) or "cancelled".
  defp note(r, %{"e" => "wait_over", "until" => until, "how" => how}) do
    status = if how == "resumed", do: :resumed, else: :cancelled
    r = if r.waiting_until == until, do: %{r | waiting_until: nil}, else: r
    r = if how == "resumed", do: %{r | resumed: true}, else: %{r | wait_stopped: true}
    {r, [{:patch, "wait:#{until}", %{status: status}}]}
  end

  # The person picked a model and Claude would not change to it.
  defp note(r, %{"e" => "model_refused"} = entry) do
    why =
      if (entry["why"] || "") =~ ~r/rate limit|429/i,
        do: "its limit is reached",
        else: "the agent could not switch to it"

    item =
      note_item("n:#{entry["n"]}", :error, nil, nil, entry)
      |> Map.merge(%{refused: entry["wanted"], still: entry["now"], why: why})

    {r, [{:put, item}]}
  end

  # The person sent a hand-off Claude asked about to another agent.
  defp note(r, %{"e" => "readdressed", "of" => rid, "to" => to}),
    do: {r, [{:patch, "ask:" <> rid, %{to: to}}]}

  defp note(r, %{"e" => "moved"} = entry) do
    item =
      note_item(
        "n:#{entry["n"]}",
        :ok,
        "Moved to another account.",
        blank(entry["detail"]),
        entry
      )
      |> Map.merge(%{from: entry["from"], to: entry["to"]})

    # Close the old account's wait even if starting the new process fails.
    # This also repairs the displayed state when replaying earlier moves.
    r = %{r | moved_to: entry["to"]}

    {r, ops} =
      wait_passed(%{
        r
        | limited: nil,
          limit_said: false,
          limit_note: nil,
          model_out: nil,
          last_efforts: nil
      })

    {r, ops ++ [{:model, nil}, {:put, item}]}
  end

  # It carries on on another machine: one line, and under it where its
  # folder is now and how its coding agent picks the conversation up.
  defp note(r, %{"e" => "moved_machine"} = entry) do
    item =
      note_item(
        "n:#{entry["n"]}",
        :ok,
        "Continued on #{entry["to_name"]}.",
        blank(entry["detail"]),
        entry
      )
      |> Map.merge(%{machine_from: entry["from"], machine_to: entry["to"]})

    {r, [{:put, item}]}
  end

  # A move that did not happen: said calmly, with what was put back.
  defp note(r, %{"e" => "move_failed"} = entry),
    do: {r, [{:put, note_item("n:#{entry["n"]}", :info, entry["text"], nil, entry)}]}

  # Agents went back to an older version of their CLI, or forward again.
  defp note(r, %{"e" => "rolled_back"} = entry),
    do:
      {r,
       [{:put, note_item("n:#{entry["n"]}", :info, entry["text"], blank(entry["detail"]), entry)}]}

  # About the coding agent's CLI on its machine, said calmly: a version
  # that could not be fetched there, an install that did not finish.
  # Stopped for an update of its machine (`Loopyard.Agents.Pause`).
  defp note(r, %{"e" => "update"} = entry),
    do: {r, [{:put, note_item("n:#{entry["n"]}", :info, entry["text"], nil, entry)}]}

  defp note(r, %{"e" => "harness"} = entry),
    do:
      {r,
       [{:put, note_item("n:#{entry["n"]}", :info, entry["text"], blank(entry["detail"]), entry)}]}

  # An approval that expired was recorded as an error, without what was
  # asked, until 2026-12-27.
  defp note(
         r,
         %{"e" => "error", "text" => "Approval expired. Nothing was authorized." <> _} = entry
       ),
       do: note(r, %{entry | "e" => "expired"})

  defp note(r, %{"e" => "error"} = entry),
    do:
      {r,
       [
         {:put,
          note_item(
            "n:#{entry["n"]}",
            :error,
            entry["text"] || "Something went wrong.",
            blank(entry["detail"]),
            entry
          )
          |> Map.merge(sign_in(entry))}
       ]}

  # A decision the person made on something Claude asked (`Loopyard.Actions`),
  # or one nobody made in time.
  defp note(r, %{"e" => e} = entry) when e in ["decided", "expired"] do
    item = %{
      id: "n:#{entry["n"]}",
      kind: :decision,
      title: entry["title"] || "Approval request",
      rows: for([label, from, to] <- entry["rows"] || [], do: {label, from, to}),
      approved: entry["approved"] == true,
      expired: e == "expired",
      by: entry["by"],
      auto: entry["auto"] == true,
      at: entry["t"]
    }

    {r, [{:put, item}]}
  end

  defp note(r, %{"e" => "attachment", "name" => name, "source" => source, "ref" => ref} = entry) do
    item = note_item("attachment:" <> ref, :ok, "Attached a file", nil, entry)
    file = %{name: name, sha: source["sha"], type: source["media_type"]}

    # A picture is one of the conversation's, as one a tool gave back is.
    images =
      if Loopyard.Artifacts.image?(file.type),
        do: images([%{"type" => "image", "source" => source}]),
        else: []

    {r, [{:put, Map.merge(item, %{attachment: file, images: images})}]}
  end

  defp note(r, _entry), do: {r, []}

  # The process is over: nothing is running, nothing can be answered.
  defp ended(r, ops) do
    tools = for {tool, _name} <- r.running, do: {:patch, "t:" <> tool, %{status: :interrupted}}
    asks = for rid <- r.asks, do: {:patch, "ask:" <> rid, %{status: :cancelled}}

    texts =
      for {{mid, index}, _text} <- r.live, do: {:patch, "m:#{mid}:#{index}", %{streaming: false}}

    {r, tasks} = Tasks.close(r)
    commands = Loopyard.Inference.Commands.unconfirmed(r)
    {r, receipts} = Steering.close(r)

    r = %{
      grounded(r)
      | proc: :none,
        turn_open: false,
        running: %{},
        asks: MapSet.new(),
        live: %{}
    }

    {r, tools ++ asks ++ tasks ++ texts ++ commands ++ receipts ++ ops ++ [{:turn, :closed}]}
  end

  # Its account could not sign in, as it is noted now or was before; `owed`,
  # when it was at work.
  defp sign_in(%{"sign_in" => true} = entry), do: %{sign_in: true, owed: entry["owed"] == true}

  defp sign_in(%{"text" => text}) when is_binary(text) do
    if text =~ "could not sign in with this agent's account",
      do: %{sign_in: true, owed: false},
      else: %{}
  end

  defp sign_in(_entry), do: %{}

  defp note_item(id, tone, text, detail, entry),
    do: %{id: id, kind: :note, tone: tone, text: text, detail: detail, at: entry["t"]}

  defp blank(text) when is_binary(text),
    do: if(String.trim(text) == "", do: nil, else: String.trim(text))

  defp blank(_), do: nil

  # --- content ---

  defp text(content) when is_binary(content), do: content

  defp text(content) when is_list(content) do
    content
    |> Enum.flat_map(fn
      %{"type" => "text", "text" => text} when is_binary(text) ->
        # Where Loopyard kept the attached files is for Claude, not the page.
        # So is the line that says which picture the message is about.
        if Loopyard.Uploads.note?(text) or Loopyard.Inference.About.note?(text),
          do: [],
          else: [text]

      _ ->
        []
    end)
    |> Enum.join("\n")
  end

  defp text(_), do: ""

  # A picture just after the line that says the message is about it
  # (`Loopyard.Inference.About`) is marked so (`about`): the page shows it as
  # what was replied to, not as a picture given.
  defp images(content) when is_list(content) do
    {found, _about} =
      Enum.reduce(content, {[], false}, fn
        %{"type" => "image", "source" => %{"type" => "artifact", "sha" => sha} = source},
        {found, about} ->
          image = %{
            sha: sha,
            media_type: source["media_type"],
            width: source["width"],
            height: source["height"]
          }

          {[if(about, do: Map.put(image, :about, true), else: image) | found], false}

        %{"type" => "text", "text" => text}, {found, _about} ->
          {found, Loopyard.Inference.About.note?(text)}

        _other, {found, _about} ->
          {found, false}
      end)

    Enum.reverse(found)
  end

  defp images(_), do: []

  # Files attached to a message that are not pictures: a PDF kept as a file
  # (it has a `sha` to open it by) or text that went inside the message.
  # A file only saved on the machine (a video, say) is in no block: it is
  # one of the names in the note past the pictures and documents before it.
  defp files(content) when is_list(content) do
    docs =
      for %{"type" => "document"} = block <- content,
          do: %{name: block["title"] || "file", sha: block["source"]["sha"]}

    docs ++ saved_only(content)
  end

  defp files(_), do: []

  defp saved_only(content) do
    {found, _run} =
      Enum.reduce(content, {[], 0}, fn
        %{"type" => "text", "text" => text}, {found, run} when is_binary(text) ->
          if Loopyard.Uploads.note?(text) do
            names =
              text
              |> String.trim_trailing("]")
              |> String.split("\n")
              |> tl()
              |> Enum.drop(run)
              |> Enum.map(&%{name: Path.basename(&1), sha: nil})

            {found ++ names, 0}
          else
            {found, 0}
          end

        %{"type" => kind}, {found, run} when kind in ["image", "document"] ->
          {found, run + 1}

        _other, acc ->
          acc
      end)

    found
  end

  defp clip(text) when byte_size(text) > @output_limit,
    do:
      String.slice(text, 0, @output_limit) <>
        "\n… (#{byte_size(text) - @output_limit} more bytes not shown)"

  defp clip(text), do: text
end
