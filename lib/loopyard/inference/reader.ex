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
    * `{:turn, :open | :closed}` — Claude started or finished working
    * `{:session, id}` / `{:model, name}` — from Claude's `init`
    * `{:limits, info}` — the account's limit windows, as Claude reported them
    * `{:meter, map}` — context tokens in use, the window, the running cost
    * `{:ask, request_id}` — Claude is waiting for an answer (a question or a
      permission); the item was put just before
    * `{:response, request_id, subtype, body}` — the answer to one of
      Loopyard's own requests
    * `{:unsupported, request_id}` — a request from the CLI Loopyard has no
      answer for and must refuse so the CLI does not wait
    * `{:api_error, kind}` — the API refused the turn (`"rate_limit"`, …)
  """

  defstruct incarnation: nil,
            harness: nil,
            capabilities: %{},
            blocks: %{},
            live: %{},
            running: %{},
            asks: MapSet.new(),
            tasks: %{},
            # Every task not yet over (a sub-agent or a command): task =>
            # `%{tool: id or nil, description: text, agent: boolean,
            # background: boolean}`. One in the background outlives its turn.
            open: %{},
            # When the entry being read was written.
            at: nil,
            turn_open: false,
            proc: :none,
            # A person's messages not yet handed to any process: entry => message.
            pending: %{},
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
  def read(%__MODULE__{} = r, %{"k" => "out", "m" => %{} = m} = entry),
    do: out(%{r | at: entry["t"]} |> up() |> spend(m, entry["t"]) |> last_said(m), m)

  # The person took back message `of` and all after it. The conversation goes
  # back to before it; the session to the point recorded with it.
  def read(%__MODULE__{} = r, %{"k" => "rewind", "of" => n} = entry) do
    {%{
       r
       | last_uuid: entry["at"],
         session: entry["session"],
         open: %{},
         running: %{},
         turn_open: false
     }, [{:rewind, "u:#{n}", note_item("rewind:#{n}", :info, nil, nil, entry)}]}
  end

  def read(%__MODULE__{} = r, %{"k" => "raw"}), do: {up(r), []}
  def read(%__MODULE__{} = r, %{"k" => "in", "m" => %{} = m} = entry), do: sent(r, m, entry)

  # What was waiting is handed over, all of it as one message: `of` is the
  # messages it is made of (one number in logs from before they were batched).
  def read(%__MODULE__{} = r, %{"k" => "sent", "of" => of} = entry) do
    pairs = for n <- List.wrap(of), m = r.pending[n], do: {n, m}
    r = fly(r, entry, pairs, together(Enum.map(pairs, &elem(&1, 1))))

    ops =
      Enum.flat_map(pairs, fn {n, _} ->
        [{:patch, "u:#{n}", %{waiting: false}}, {:move, "u:#{n}"}]
      end)

    {%{r | pending: Map.drop(r.pending, List.wrap(of)), turn_open: true}, ops ++ [{:turn, :open}]}
  end

  # A message that was waiting was taken back before it was sent.
  def read(%__MODULE__{} = r, %{"k" => "drop", "of" => n}),
    do:
      {%{r | pending: Map.delete(r.pending, n)},
       [{:patch, "u:#{n}", %{waiting: false, gone: true}}]}

  # The runner wrote the process's input up to line `x`.
  def read(%__MODULE__{} = r, %{"k" => "taken", "x" => x}) when is_integer(x),
    do: {%{r | flying: Map.reject(r.flying, fn {n, _} -> n <= x end)}, []}

  def read(%__MODULE__{} = r, %{"k" => "note"} = entry), do: note(%{r | at: entry["t"]}, entry)
  def read(%__MODULE__{} = r, _entry), do: {r, []}

  # A line handed to the process that is up stays here until the runner says
  # it wrote it. Lines from before input was numbered carry no number.
  defp fly(r, %{"x" => x}, back, %{} = m) when is_integer(x),
    do: %{r | input: x, flying: Map.put(r.flying, x, {back, m})}

  defp fly(r, _entry, _back, _m), do: r

  # The process is over, or another is starting. What a person said and the
  # process never took goes to the next one; anything else it was owed (an
  # answer, an interrupt, Loopyard's own asides) meant something only to it.
  defp grounded(r) do
    back = for {_x, {back, m}} <- r.flying, pair <- owed(back, m), into: %{}, do: pair
    %{r | capabilities: %{}, flying: %{}, input: 0, pending: Map.merge(r.pending, back)}
  end

  @doc "Several messages from the person as the one message Claude is given."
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
  defp owed(pairs, _m) when is_list(pairs), do: pairs
  defp owed(n, m), do: [{n, m}]

  # A process is up once it has printed a line.
  defp up(%__MODULE__{proc: proc} = r) when proc in [:starting, :started],
    do: %{r | proc: :running}

  defp up(r), do: r

  @doc "What Claude has left running in the background, each in a line."
  def background(%__MODULE__{open: open}),
    do: for({_id, %{background: true, description: text}} <- open, do: String.slice(text, 0, 200))

  @doc """
  The sub-agents and background commands going on now, each with the id of
  the call that started it: `%{tool: id, description: text, agent: boolean}`.
  """
  def going(%__MODULE__{open: open}) do
    for {_id, %{tool: tool} = task} <- open,
        is_binary(tool),
        task.agent or task.background,
        do: Map.take(task, [:tool, :description, :agent])
  end

  @doc """
  Whether an item belongs on a task's own page: what a sub-agent said and
  did, or a later call about that task (reading a background command's
  output, stopping it). `tool` is the id of the call that started the task.
  """
  def part_of?(%{parent: tool}, tool, _task) when is_binary(tool), do: true

  def part_of?(%{kind: :tool, input: %{} = input}, _tool, %{id: id}) when is_binary(id),
    do: id in [input["task_id"], input["bash_id"], input["shell_id"]]

  def part_of?(_item, _tool, _task), do: false

  # --- what it cost ---

  # Claude reports one running total for a session, at API prices. The total
  # carries on through a resume, onto another account too, and into the fork
  # a rewind starts (a new session id, the same total); it starts again from
  # nothing only when Loopyard starts Claude afresh. So what one turn cost is
  # the step up from the total before it. A resume can bring the total back
  # down, to where the transcript last recorded it (a rewind, or a process
  # that went before its total was written): the step is then from the
  # highest total seen at or under the new one, never the whole total.
  defp spend(r, %{"type" => "system", "subtype" => "init", "session_id" => id}, _at)
       when is_binary(id),
       do: %{r | session: id}

  defp spend(r, %{"type" => "result", "total_cost_usd" => total} = m, at) when is_number(total) do
    base = if total >= r.cost, do: r.cost, else: floor_total(r.totals, total)
    turn = %{at: at, account: r.account, usd: total - base, tokens: tokens(m["usage"])}
    %{r | cost: total, totals: [total | r.totals], spent: [turn | r.spent], turn_tokens: %{}}
  end

  # A coding agent that reports no price (Codex, over ACP): the turn is
  # counted by its tokens alone.
  defp spend(r, %{"type" => "result", "usage" => %{} = usage} = m, at)
       when not is_map_key(m, "total_cost_usd") do
    turn = %{at: at, account: r.account, usd: 0, tokens: tokens(usage)}
    %{r | spent: [turn | r.spent], turn_tokens: %{}}
  end

  defp spend(r, %{"type" => "assistant", "message" => %{"id" => id, "usage" => %{} = usage}}, _at)
       when is_binary(id),
       do: %{r | turn_tokens: Map.put(r.turn_tokens, id, tokens(usage))}

  defp spend(r, _m, _at), do: r

  defp floor_total(totals, total),
    do: totals |> Enum.filter(&(&1 <= total)) |> Enum.max(fn -> 0 end)

  # Everything the turn read and wrote, cached or not.
  @doc "Tokens the turn going now has used so far (0 between turns)."
  def live_tokens(%__MODULE__{turn_tokens: t}), do: t |> Map.values() |> Enum.sum()

  defp tokens(%{} = usage) do
    Enum.sum(
      for key <-
            ~w(input_tokens output_tokens cache_read_input_tokens cache_creation_input_tokens),
          n = usage[key],
          is_integer(n),
          do: n
    )
  end

  defp tokens(_), do: 0

  # --- what Loopyard wrote to Claude ---

  defp last_said(r, %{"type" => "assistant", "uuid" => uuid} = m) when is_binary(uuid),
    do: if(m["parent_tool_use_id"], do: r, else: %{r | last_uuid: uuid})

  defp last_said(r, _m), do: r

  defp sent(r, %{"type" => "user", "message" => %{"content" => content}} = m, entry) do
    n = entry["n"]
    r = if entry["d"] == false, do: %{r | pending: Map.put(r.pending, n, m)}, else: r
    r = fly(r, entry, if(entry["ly"], do: nil, else: n), m)

    item =
      case entry["ly"] do
        nil ->
          %{
            id: "u:#{n}",
            kind: :user,
            text: text(content),
            images: images(content),
            files: files(content),
            by: entry["by"],
            at: entry["t"],
            n: n,
            waiting: entry["d"] == false,
            # Where Claude's session stood just before it: a rewind to this
            # message resumes there.
            before: %{session: r.session, at: r.last_uuid}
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

    r = fly(r, entry, nil, m)
    {%{r | asks: MapSet.delete(r.asks, rid)}, [{:patch, "ask:" <> rid, fields}]}
  end

  defp sent(r, m, entry), do: {fly(r, entry, nil, m), []}

  defp ly("drain"), do: "Asked the agent for a note of where it is, before moving."
  defp ly("continue"), do: "Asked the agent to continue."
  defp ly("resume"), do: "The limit reset. Asked the agent to go on."
  defp ly("rebuild"), do: "Gave the agent the record of this conversation to continue from."
  defp ly("rewound"), do: "Told the agent about the rewind, and what was changed after it."
  defp ly("health"), do: "Told the agent how its machine and account are doing."
  defp ly(_), do: "Loopyard sent a message."

  # --- what Claude printed ---

  defp out(r, %{"type" => "system", "subtype" => "init"} = m) do
    r = if is_map(m["capabilities"]), do: %{r | capabilities: m["capabilities"]}, else: r

    {r,
     for(
       {key, value} <- [
         session: m["session_id"],
         model: m["model"],
         version: m["claude_code_version"] || m["agent_version"]
       ],
       is_binary(value),
       do: {key, value}
     )}
  end

  defp out(
         r,
         %{
           "type" => "system",
           "subtype" => "task_started",
           "task_id" => task,
           "tool_use_id" => tool
         } = m
       )
       when is_binary(tool) do
    fields = %{
      id: task,
      incarnation: r.incarnation,
      cancel: m["cancel"] == true,
      description: m["description"],
      type: m["subagent_type"],
      prompt: m["prompt"],
      # A sub-agent, or a command Claude left running in the background. An
      # ordinary command is a task too, and says nothing its row does not.
      agent: m["task_type"] != "local_bash",
      shown: m["task_type"] != "local_bash" or m["is_backgrounded"] == true,
      status: "running",
      summary: nil,
      output_file: nil,
      at: r.at,
      ended: nil,
      usage: nil
    }

    open =
      Map.put(r.open, task, %{
        tool: tool,
        description: fields.description,
        agent: fields.agent,
        background: m["is_backgrounded"] == true
      })

    {%{r | tasks: Map.put(r.tasks, task, tool), open: open},
     [{:patch, "t:" <> tool, %{task: fields}}]}
  end

  defp out(r, %{
         "type" => "system",
         "subtype" => "task_updated",
         "task_id" => task,
         "patch" => patch
       })
       when is_map(patch) do
    fields =
      for key <- [:status, :prompt, :description],
          value = patch[Atom.to_string(key)],
          is_binary(value),
          into: %{},
          do: {key, value}

    fields =
      if is_boolean(patch["cancel"]), do: Map.put(fields, :cancel, patch["cancel"]), else: fields

    task_op(r, task, fields)
  end

  defp out(r, %{"type" => "system", "subtype" => "task_notification", "task_id" => task} = m),
    do:
      task_op(r, task, %{
        status: m["status"],
        summary: m["summary"],
        usage: m["usage"],
        output_file: output_file(m["output_file"], task)
      })

  # The whole list of what Claude has left running in the background, sent
  # whenever it changes. A turn can end with these still going: the process
  # looks idle and is not.
  defp out(r, %{"type" => "system", "subtype" => "background_tasks_changed", "tasks" => tasks})
       when is_list(tasks) do
    listed = Map.new(for %{"task_id" => id} = task <- tasks, do: {id, task})

    known =
      Map.new(r.open, fn {id, task} -> {id, %{task | background: is_map_key(listed, id)}} end)

    open =
      for {id, task} <- listed, not is_map_key(known, id), into: known do
        {id,
         %{
           tool: r.tasks[id],
           description: task["description"] || "a background task",
           agent: task["task_type"] != "local_bash",
           background: true
         }}
      end

    # A command that went to the background after it started has something
    # to say under its row from now on.
    shown =
      for {id, %{tool: tool, background: true}} <- open,
          is_binary(tool),
          not match?(%{background: true}, r.open[id]),
          do: {:merge, "t:" <> tool, :task, %{shown: true}}

    {%{r | open: open}, shown}
  end

  defp out(
         r,
         %{
           "type" => "stream_event",
           "event" => %{"type" => "content_block_delta", "index" => index} = event
         } = m
       ) do
    with %{"type" => "text_delta", "text" => more} <- event["delta"],
         mid when is_binary(mid) <- m["api_message_id"] do
      text = Map.get(r.live, {mid, index}, "") <> more

      item = %{
        id: "m:#{mid}:#{index}",
        kind: :text,
        text: text,
        streaming: true,
        parent: m["parent_tool_use_id"]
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
    r = %{r | model_out: model_out(m) || r.model_out}

    cond do
      # A sub-agent's: its own card says it stopped.
      m["parent_tool_use_id"] || m["agent_id"] ->
        {r, []}

      true ->
        resets = get_in(m, ["api_error_params", "rate_limit_info", "resetsAt"])
        # A reset known is waited for, and the wait says what else there is.
        text = m |> get_in(["message", "content"]) |> text() |> limit_text(is_integer(resets))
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

    {r, passed ++ ops ++ usage(message["usage"], parent) ++ api_error(m["error"])}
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

        {%{r | running: Map.delete(r.running, tool)},
         ops ++ [{:patch, "t:" <> tool, fields}] ++ writes_to(m["tool_use_result"], tool, output)}

      _other, acc ->
        acc
    end)
  end

  defp out(r, %{"type" => "rate_limit_event", "rate_limit_info" => %{} = info}),
    do: {r, [{:limits, info}]}

  defp out(r, %{"type" => "result"} = m) do
    closed? = m["queued_turn_count"] in [nil, 0]

    note =
      cond do
        is_binary(m["terminal_reason"]) and String.starts_with?(m["terminal_reason"], "aborted") ->
          [{:put, note_item("r:#{m["uuid"]}", :info, "Interrupted.", nil, %{})}]

        # Said already, when the limit's message came.
        m["is_error"] == true and r.limit_said and limit?(m) ->
          []

        m["is_error"] == true and limit?(m) ->
          [{:put, note_item("r:#{m["uuid"]}", :error, limit_text(error_text(m)), nil, %{})}]

        m["is_error"] == true ->
          [{:put, note_item("r:#{m["uuid"]}", :error, error_text(m), nil, %{})}]

        true ->
          []
      end

    # A stream that never got its final message is still closed by the turn.
    settle =
      for {{mid, index}, _text} <- r.live, do: {:patch, "m:#{mid}:#{index}", %{streaming: false}}

    r = %{r | turn_open: not closed?, live: %{}, limit_said: false}
    {r, settle ++ note ++ meter(m) ++ if(closed?, do: [{:turn, :closed}], else: [])}
  end

  defp out(r, %{
         "type" => "control_request",
         "request_id" => rid,
         "request" => %{"subtype" => "can_use_tool"} = request
       }) do
    # A message to its own sub-agent is not a question for anyone: the
    # agent's server answers it, and no card is made.
    if Loopyard.Inference.Protocol.own?(request), do: {r, []}, else: asked(r, rid, request)
  end

  defp out(r, %{"type" => "control_request", "request_id" => rid}), do: {r, [{:unsupported, rid}]}

  defp out(r, %{"type" => "control_cancel_request", "request_id" => rid}),
    do:
      {%{r | asks: MapSet.delete(r.asks, rid)}, [{:patch, "ask:" <> rid, %{status: :cancelled}}]}

  # A refusal's words and what still holds are beside its subtype, not in a
  # `response` of their own.
  defp out(r, %{"type" => "control_response", "response" => %{"request_id" => rid} = response}) do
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

  defp asked(r, rid, request) do
    input = request["input"] || %{}

    item =
      case request["tool_name"] do
        "AskUserQuestion" ->
          %{
            id: "ask:" <> rid,
            kind: :question,
            request_id: rid,
            input: input,
            questions: List.wrap(input["questions"]),
            status: :open,
            answers: %{}
          }

        name ->
          %{
            id: "ask:" <> rid,
            kind: :permission,
            request_id: rid,
            tool: name,
            input: input,
            description: request["description"],
            # Claude Code's own word on why it asks, when it gives one (its
            # safety check on an rm it cannot read, a hook): asked even in
            # bypass mode, so the person is told what tripped it.
            reason: request["decision_reason"],
            status: :open
          }
      end

    parent = request["parent_tool_use_id"]

    task =
      if parent,
        do: Enum.find_value(r.open, fn {_, task} -> task.tool == parent && task.description end)

    item = Map.merge(item, %{parent: parent, harness: r.harness || "The agent", task_name: task})
    {%{r | asks: MapSet.put(r.asks, rid)}, [{:put, item}, {:ask, rid}]}
  end

  # One block of an assistant message. Claude prints a message one finished
  # block per line, in order, so the block's place in the message is how its
  # streamed text (keyed by the API's block index) is matched to it.
  defp block(r, %{"type" => "text", "text" => text}, mid, index, parent)
       when is_binary(text) and text != "" do
    {key, r} = settle(r, mid, index, text)
    {r, [{:put, %{id: key, kind: :text, text: text, streaming: false, parent: parent}}]}
  end

  defp block(r, %{"type" => "thinking", "thinking" => text}, mid, index, parent)
       when is_binary(text) and text != "",
       do: {r, [{:put, %{id: "m:#{mid}:#{index}", kind: :thinking, text: text, parent: parent}}]}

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
    {name, input} = tool_display(mid, name, block["input"] || %{})

    item = %{
      id: "t:" <> tool,
      kind: :tool,
      name: name,
      input: input,
      status: :running,
      output: nil,
      images: [],
      parent: parent,
      task: nil
    }

    {if(parent == nil, do: %{r | running: Map.put(r.running, tool, name)}, else: r),
     [{:put, item}]}
  end

  defp block(r, _block, _mid, _index, _parent), do: {r, []}

  # Codex reports MCP calls as execute steps with the title in both fields.
  # Normalize on replay too, without reclassifying a shell command with a title.
  defp tool_display(
         "acp-tool-" <> _,
         "Bash",
         %{"command" => title, "description" => title} = input
       )
       when is_binary(title) do
    case Regex.run(~r/\A([a-zA-Z0-9_-]+): ([a-zA-Z0-9_-]+)\z/, title) do
      [_, server, tool] ->
        {"mcp__#{server}__#{tool}", Map.drop(input, ["command", "description"])}

      _ ->
        {"Bash", input}
    end
  end

  defp tool_display(_, name, input), do: {name, input}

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

  # Claude Code says where a command it put in the background writes its
  # output, in the words it hands the model. Only its own words are read, and
  # only for a result it marks as a background task.
  defp writes_to(%{"backgroundTaskId" => task}, tool, output) when is_binary(task) do
    with [_, path] <- Regex.run(~r/Output is being written to: (\/\S+\.output)/, output),
         path when is_binary(path) <- output_file(path, task) do
      [{:merge, "t:" <> tool, :task, %{output_file: path}}]
    else
      _ -> []
    end
  end

  # A sub-agent's results come without Claude Code's own fields, only its
  # words: those are read when they open as it opens them.
  defp writes_to(nil, tool, output) when is_binary(output) do
    case Regex.run(~r/\ACommand running in background with ID: ([A-Za-z0-9_-]+)\./, output) do
      [_, task] -> writes_to(%{"backgroundTaskId" => task}, tool, output)
      _ -> []
    end
  end

  defp writes_to(_result, _tool, _output), do: []

  # A task's output file is `…/tasks/<task>.output`; anything else is not one.
  defp output_file(path, task) when is_binary(path) and is_binary(task) do
    if Path.type(path) == :absolute and Path.basename(path) == task <> ".output" and
         Path.basename(Path.dirname(path)) == "tasks",
       do: path
  end

  defp output_file(_path, _task), do: nil

  # A task changed. One that is over is no longer among the open ones, and
  # keeps the time it ended.
  defp task_op(r, task, fields) do
    over? = is_binary(fields[:status]) and fields[:status] not in ["running", "pending"]

    fields =
      if over? and is_map_key(r.open, task), do: Map.put(fields, :ended, r.at), else: fields

    r = if over?, do: %{r | open: Map.delete(r.open, task)}, else: r

    case r.tasks[task] do
      nil ->
        {r, []}

      tool ->
        {r, [{:merge, "t:" <> tool, :task, Map.reject(fields, fn {_k, v} -> is_nil(v) end)}]}
    end
  end

  # The process they ran in is gone, so they are too, whatever was last said.
  defp close_tasks(r) do
    ops =
      for {_task, %{tool: tool}} <- r.open,
          is_binary(tool),
          do: {:merge, "t:" <> tool, :task, %{status: "stopped", ended: r.at}}

    {%{r | open: %{}}, ops}
  end

  defp usage(%{} = usage, nil) do
    context =
      Enum.sum(
        for key <- ~w(input_tokens cache_read_input_tokens cache_creation_input_tokens),
            n = usage[key],
            is_integer(n),
            do: n
      )

    if context > 0, do: [{:meter, %{context: context}}], else: []
  end

  defp usage(_usage, _parent), do: []

  defp api_error(kind) when is_binary(kind), do: [{:api_error, kind}]
  defp api_error(_), do: []

  defp meter(m) do
    window =
      case m["modelUsage"] do
        %{} = models ->
          models
          |> Map.values()
          |> Enum.map(& &1["contextWindow"])
          |> Enum.filter(&is_integer/1)
          |> Enum.max(fn -> nil end)

        _ ->
          nil
      end

    fields = Map.reject(%{window: window, cost: m["total_cost_usd"]}, fn {_k, v} -> is_nil(v) end)
    if fields == %{}, do: [], else: [{:meter, fields}]
  end

  # A reply came through: any wait is over (the person moved the agent to
  # another model or account), and the next limit starts afresh.
  defp wait_passed(r) do
    ops =
      if r.waiting_until, do: [{:patch, "wait:#{r.waiting_until}", %{status: :passed}}], else: []

    {%{r | waiting_until: nil, wait_tries: 0, resumed: false, wait_stopped: false}, ops}
  end

  # A limit of a model's own ("You've hit your Fable limit"), not the
  # account's (5-hour, weekly), with when it resets.
  defp model_out(m) do
    text = m |> get_in(["message", "content"]) |> text()
    resets = get_in(m, ["api_error_params", "rate_limit_info", "resetsAt"])

    with true <- is_binary(text) and is_integer(resets),
         [_, word] <- Regex.run(~r/hit your ([A-Za-z]+) limit/, text),
         false <- String.downcase(word) in ~w(weekly daily session usage plan) do
      {String.downcase(word), resets * 1_000}
    else
      _ -> nil
    end
  end

  defp limit?(m),
    do: m["api_error_type"] == "rate_limit_error" or m["api_error"] == "usage_limit_reached"

  # Claude's words for a limit, without the way to buy more or the time zone:
  # "You've hit your Fable limit · resets Dec 12 at 6am." and what to do here.
  defp limit_text(text, waits? \\ false)

  defp limit_text(text, waits?) when is_binary(text) do
    said =
      text
      |> String.split(~r/\.\s+(Switch|Upgrade|Manage|Wait|Try)\b/, parts: 2)
      |> hd()
      |> String.replace(~r/\s*\([A-Za-z_]+\/[A-Za-z_\/]+\)/, "")
      |> String.trim_trailing(".")

    if waits?, do: said <> ".", else: said <> ". Pick another model or account to go on now."
  end

  defp limit_text(_, _),
    do: "The account reached its limit. Pick another model or account to go on now."

  defp error_text(m) do
    case m["result"] do
      text when is_binary(text) and text != "" -> text
      _ -> "The turn ended with an error (#{m["subtype"] || "unknown"})."
    end
  end

  # --- what Loopyard itself did or saw ---

  defp note(r, %{"e" => "starting"} = entry) do
    {r, ops} = close_tasks(r)
    r = if entry["resume"] == false, do: %{r | cost: 0, totals: []}, else: r
    {%{grounded(r) | incarnation: entry["i"], harness: entry["harness"], proc: :starting}, ops}
  end

  defp note(r, %{"e" => "started"} = entry) do
    item =
      note_item("n:#{entry["n"]}", :quiet, "Started", nil, entry)
      |> Map.put(:account, entry["account"])

    {%{r | proc: :started, account: entry["account"]}, [{:put, item}]}
  end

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

        _ ->
          [
            {:put,
             note_item(
               "n:#{entry["n"]}",
               :error,
               "The agent stopped unexpectedly (exit #{entry["status"]}).",
               blank(entry["tail"]),
               entry
             )}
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
    {r, ops} =
      wait_passed(%{r | limited: nil, limit_said: false, limit_note: nil, model_out: nil})

    {r, ops ++ [{:model, nil}, {:put, item}]}
  end

  # Agents went back to an older version of their CLI, or forward again.
  defp note(r, %{"e" => "rolled_back"} = entry),
    do: {r, [{:put, note_item("n:#{entry["n"]}", :info, entry["text"], nil, entry)}]}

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
          )}
       ]}

  # A decision the person made on something Claude asked (`Loopyard.Actions`).
  defp note(r, %{"e" => "decided"} = entry) do
    item = %{
      id: "n:#{entry["n"]}",
      kind: :decision,
      title: entry["title"],
      rows: for([label, from, to] <- entry["rows"] || [], do: {label, from, to}),
      approved: entry["approved"] == true,
      by: entry["by"],
      auto: entry["auto"] == true,
      at: entry["t"]
    }

    {r, [{:put, item}]}
  end

  defp note(r, %{"e" => "attachment", "name" => name, "source" => source, "ref" => ref} = entry) do
    item = note_item("attachment:" <> ref, :ok, "Attached a file", nil, entry)
    file = %{name: name, sha: source["sha"], type: source["media_type"]}
    {r, [{:put, Map.put(item, :attachment, file)}]}
  end

  defp note(r, _entry), do: {r, []}

  # The process is over: nothing is running, nothing can be answered.
  defp ended(r, ops) do
    tools = for {tool, _name} <- r.running, do: {:patch, "t:" <> tool, %{status: :interrupted}}
    asks = for rid <- r.asks, do: {:patch, "ask:" <> rid, %{status: :cancelled}}

    texts =
      for {{mid, index}, _text} <- r.live, do: {:patch, "m:#{mid}:#{index}", %{streaming: false}}

    {r, tasks} = close_tasks(r)

    r = %{
      grounded(r)
      | proc: :none,
        turn_open: false,
        running: %{},
        asks: MapSet.new(),
        live: %{}
    }

    {r, tools ++ asks ++ tasks ++ texts ++ ops ++ [{:turn, :closed}]}
  end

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
        if Loopyard.Uploads.note?(text), do: [], else: [text]

      _ ->
        []
    end)
    |> Enum.join("\n")
  end

  defp text(_), do: ""

  defp images(content) when is_list(content) do
    for %{"type" => "image", "source" => %{"type" => "artifact", "sha" => sha} = source} <-
          content,
        do: %{
          sha: sha,
          media_type: source["media_type"],
          width: source["width"],
          height: source["height"]
        }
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
