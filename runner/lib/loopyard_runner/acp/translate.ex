defmodule LoopyardRunner.Acp.Translate do
  @moduledoc """
  Between Loopyard and an agent that speaks the Agent Client Protocol (ACP):
  a pure state machine, so it can be run against recorded traffic.

  Loopyard speaks to every agent the way it speaks to Claude Code: lines of
  stream-json in (a person's message, a control request) and out (`init`,
  streamed text, assistant and user messages, `result`, `can_use_tool`). An
  ACP agent speaks JSON-RPC: `initialize`, `session/new` or
  `session/resume`, `session/prompt`, and `session/update` notifications
  back. This turns each side's lines into the other's, so the mothership
  reads a Codex agent with the reader it reads Claude with.

  `start/1` gives the first state and the lines for the agent;
  `from_loopyard/2` and `from_agent/2` take one decoded message and answer
  `{state, out}`, where `out` is a list of `{:loopyard, map}`,
  `{:view_image, tool_id, path, parent}`, `{:agent, map}`, `{:quiet, ms, ref}`
  (say `quiet/2` with it after that long) and `{:exit, status, why}`.

  This keeps the session: its order, its turns and its requests. What an
  agent does in its own way is asked of its parts (`LoopyardRunner.Acp.Harness`),
  and never which agent it is. What is not understood is let go.
  """

  alias LoopyardRunner.Acp.{
    Children,
    Harness,
    Messages,
    Form,
    Steering,
    Tools,
    Settings,
    Plan,
    Prompt,
    Permission,
    Usage
  }

  alias LoopyardRunner.Acp.Checkpoint

  defstruct harness: nil,
            fork: false,
            cursor: nil,
            children: %{},
            opts: %{},
            next: 1,
            calls: %{},
            session: nil,
            ready: false,
            # What Loopyard sent before the session was there: replayed in order.
            early: [],
            # Messages from the person waiting for the turn going now.
            queue: [],
            steering: false,
            prompting: nil,
            cancelled: false,
            # The current ACP message for this session.
            msg: nil,
            seq: 0,
            tools: %{},
            # Tool calls that are not shown (the agent's own review of a step).
            hidden: MapSet.new(),
            # A permission asked of the person: Loopyard's id => {rpc id, options}.
            asks: %{},
            config: %{},
            controls: %{},
            legacy_mode: false,
            revision: 0,
            early_commands: nil,
            efforts: [],
            models: [],
            usage: nil,
            # What the agent said went wrong in the turn going now, when it says
            # so in its text (`Harness.failures/1`).
            failed: nil,
            # Tokens of this turn counted under a prompt that is over.
            carried: nil,
            # A turn the agent began by itself, while it has one.
            own: nil,
            # The answer to the opened session, until what was asked for is set.
            opening: nil,
            # The agent's own version, as it said when it started.
            version: nil

  @protocol 1

  @doc """
  Begin. `opts`: `cwd` (required), `resume` (a session id), `model`,
  `effort`, `mode`, `brief` (appended to the agent's own system prompt) and
  `mcp` (ACP `mcpServers` entries).
  """
  @not_signed_in 77

  def start(opts) do
    opts = Map.new(opts)
    t = %__MODULE__{opts: opts, harness: Harness.for(opts)}

    call(t, "initialize", :initialize, %{
      "protocolVersion" => @protocol,
      "clientCapabilities" => %{
        "fs" => %{"readTextFile" => false, "writeTextFile" => false},
        "subagents" => %{},
        "session" => %{"cursors" => %{}},
        "elicitation" => %{"form" => %{}},
        "terminal" => false
      },
      "clientInfo" => %{"name" => "loopyard", "title" => "Loopyard"}
    })
  end

  # --- what Loopyard says ---

  def from_loopyard(%__MODULE__{ready: false} = t, m), do: {%{t | early: t.early ++ [m]}, []}

  # Only tagged follow-ups are steers. A normal prompt (including a
  # handoff or a deliberate queue flush) must still start its own turn.
  def from_loopyard(t, %{"type" => "user", "steer_id" => n, "message" => %{"content" => content}})
      when is_integer(n) do
    if t.steering and t.prompting != nil and not t.cancelled do
      t.harness.steering.send(t, n, prompt_blocks(content, t.harness.media))
    else
      {t, [Steering.receipt(n, "deferred")]}
    end
  end

  def from_loopyard(t, %{"type" => "user", "message" => %{"content" => content}}) do
    blocks = prompt_blocks(content, t.harness.media)

    if t.prompting,
      do: {%{t | queue: t.queue ++ [blocks]}, []},
      else: prompt(t, blocks)
  end

  def from_loopyard(t, %{"type" => "control_request", "request_id" => rid, "request" => req}),
    do: control(t, rid, req)

  def from_loopyard(t, %{
        "type" => "control_response",
        "response" => %{"request_id" => rid} = response
      }) do
    case Map.pop(t.asks, rid) do
      {nil, _} ->
        {t, []}

      {{id, {:form, fields}, _}, asks} ->
        {%{t | asks: asks},
         [{:agent, reply(id, Form.answer(response, fields, t.harness.questions))}]}

      {{id, options, _}, asks} ->
        outcome = Permission.outcome(response, options)
        {%{t | asks: asks}, [{:agent, reply(id, %{"outcome" => outcome})}]}
    end
  end

  def from_loopyard(t, _other), do: {t, []}

  defp prompt(t, blocks) do
    {t, out} =
      call(%{joined(t) | cancelled: false, cursor: nil}, "session/prompt", :prompt, %{
        "sessionId" => t.session,
        "prompt" => blocks
      })

    {%{t | prompting: t.next - 1}, out}
  end

  # The agent was in a turn of its own: the person's goes on from it.
  defp joined(%{own: nil} = t), do: t

  defp joined(%{own: own} = t),
    do: %{t | own: nil, carried: Usage.add(t.carried, t.harness.tokens.tokens(own.usage))}

  # Loopyard's requests to Claude Code, each answered as Claude would.
  defp control(t, rid, %{"subtype" => "initialize"}),
    do: {t, [{:loopyard, success(rid, %{"models" => t.models})}]}

  defp control(t, rid, %{"subtype" => "interrupt"}) do
    cancel = {:agent, notify("session/cancel", %{"sessionId" => t.session})}

    {t, out} =
      cond do
        t.prompting ->
          {t, [cancel]}

        # Nothing answers the end of one that no prompt began.
        t.own ->
          ref = make_ref()
          {put_in(t.own.ref, ref), [cancel, {:quiet, 500, ref}]}

        true ->
          {t, []}
      end

    {%{t | cancelled: out != [], queue: []}, out ++ [{:loopyard, success(rid, %{})}]}
  end

  defp control(t, rid, %{"subtype" => "set_model", "model" => model}) when is_binary(model),
    do: set_config(t, rid, "model", model)

  defp control(t, rid, %{
         "subtype" => "apply_flag_settings",
         "settings" => %{"effortLevel" => effort}
       })
       when is_binary(effort),
       do: set_config(t, rid, "reasoning_effort", effort)

  defp control(t, rid, %{"subtype" => "set_session_option", "key" => key, "value" => value}) do
    case Settings.option(t, key, value) do
      :config ->
        set_config(t, rid, key, value)

      :mode ->
        call(t, "session/set_mode", {:config, rid, key, value, t.revision}, %{
          "sessionId" => t.session,
          "modeId" => value
        })

      :unsupported ->
        {t, [{:loopyard, error(rid, "This option is no longer available.")}]}
    end
  end

  defp control(t, rid, %{"subtype" => "get_settings"}),
    do:
      {t,
       [{:loopyard, success(rid, %{"applied" => %{"effort" => t.config["reasoning_effort"]}})}]}

  defp control(t, rid, %{"subtype" => "get_context_usage"}) do
    body =
      case t.usage do
        %{"used" => used, "size" => size} -> %{"totalTokens" => used, "maxTokens" => size}
        _ -> %{}
      end

    {t, [{:loopyard, success(rid, body)}]}
  end

  defp control(t, rid, %{"subtype" => "stop_task", "task_id" => key}) when is_binary(key) do
    case Enum.find(t.children, fn {_, child} -> child.key == key and child.cancel end) do
      nil ->
        {t, [{:loopyard, error(rid, "The task is no longer cancellable.")}]}

      {sid, child} ->
        {put_in(t.children[sid].cancel, false),
         [
           {:agent, notify("session/cancel", %{"sessionId" => sid})},
           {:loopyard, Children.patch(child.key, %{"cancel" => false})},
           {:loopyard, success(rid, %{})}
         ]}
    end
  end

  defp control(t, rid, _req),
    do: {t, [{:loopyard, error(rid, "Not something this agent does.")}]}

  defp set_config(t, rid, id, value) do
    if Map.has_key?(t.config, id) do
      call(t, "session/set_config_option", {:config, rid, id, value, t.revision}, %{
        "sessionId" => t.session,
        "configId" => t.harness.options.wire_id(id),
        "value" => value
      })
    else
      {t, [{:loopyard, error(rid, "This agent has no #{id} to set.")}]}
    end
  end

  # --- what the agent says ---

  # The answer to one of ours.
  def from_agent(t, %{"id" => id} = m) when not is_map_key(m, "method") do
    case Map.pop(t.calls, id) do
      {nil, _} -> {t, []}
      {kind, calls} -> settled(%{t | calls: calls}, kind, m)
    end
  end

  # Some adapters announce commands just before replying to session/new.
  # Do not accept them until the root's identity is known.
  def from_agent(%{ready: false} = t, %{
        "method" => "session/update",
        "params" => %{
          "sessionId" => sid,
          "update" => %{
            "sessionUpdate" => "available_commands_update",
            "availableCommands" => commands
          }
        }
      })
      when is_binary(sid) and is_list(commands),
      do: {%{t | early_commands: {sid, Settings.commands(commands)}}, []}

  def from_agent(t, %{"method" => "session/update", "params" => %{"update" => update} = p}),
    do: Children.route(t, p["sessionId"] || t.session, update)

  def from_agent(t, %{"method" => method, "id" => id, "params" => p})
      when method in ["session/request_permission", "elicitation/create"] do
    sid = p["sessionId"] || t.session
    owner = Children.owner(t, sid)

    cond do
      owner == :unknown ->
        {t,
         [
           {:agent,
            reply(
              id,
              if(method == "elicitation/create",
                do: %{"action" => "cancel"},
                else: %{"outcome" => %{"outcome" => "cancelled"}}
              )
            )}
         ]}

      method == "elicitation/create" ->
        case Form.parse(p, t.harness.questions) do
          :unsupported ->
            {t, [{:agent, reply(id, %{"action" => "cancel"})}]}

          {questions, fields} ->
            ask_person(t, id, owner, {:form, fields}, %{
              "subtype" => "can_use_tool",
              "tool_name" => "AskUserQuestion",
              "input" => %{"questions" => questions}
            })
        end

      true ->
        permission(t, id, p, owner, sid)
    end
  end

  def from_agent(t, %{"method" => "$/cancelRequest", "params" => %{"id" => id}}),
    do: cancel_asks(t, fn {rpc, _, _} -> rpc == id end)

  def from_agent(t, %{"method" => method, "params" => params})
      when method in ["quota/status_update", "_quota/status_update"],
      do: {t, t.harness.limits.limits(params)}

  # A request this client does not serve (files, terminals): refused, so the
  # agent does not wait on it.
  def from_agent(t, %{"method" => _, "id" => id}),
    do: {t, [{:agent, %{"jsonrpc" => "2.0", "id" => id, "error" => not_here()}}]}

  def from_agent(t, _other), do: {t, []}

  defp cancel_asks(t, match) do
    {expired, asks} = Enum.split_with(t.asks, fn {_, ask} -> match.(ask) end)

    out =
      for {rid, _} <- expired,
          do: {:loopyard, %{"type" => "control_cancel_request", "request_id" => rid}}

    {%{t | asks: Map.new(asks)}, out}
  end

  defp permission(t, id, p, owner, sid) do
    call = Children.scope(owner, p["toolCall"] || %{})
    tool_id = call["toolCallId"]
    stream = if owner, do: t.children[sid].stream, else: t
    known = stream.tools[tool_id] || %{}
    options = p["options"]

    if Permission.can_ask?(options) do
      request = Permission.request(t, Map.merge(known[:raw] || %{}, call), p["_meta"])
      ask_person(t, id, owner, options, request)
    else
      {t, [{:agent, reply(id, %{"outcome" => %{"outcome" => "cancelled"}})}]}
    end
  end

  defp ask_person(t, id, owner, options, request) do
    {t, flushed} =
      if owner do
        {sid, child} = Enum.find(t.children, fn {_, child} -> child.key == owner end)
        {stream, out} = Messages.flush(child.stream)
        {put_in(t.children[sid].stream, stream), Children.attach(out, owner)}
      else
        Messages.flush(t)
      end

    rid = "acp_" <> Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
    request = Map.put(request, "parent_tool_use_id", owner)

    {%{t | asks: Map.put(t.asks, rid, {id, options, owner})},
     flushed ++
       [{:loopyard, %{"type" => "control_request", "request_id" => rid, "request" => request}}]}
  end

  @doc false
  def finish_stream(t) do
    {t, flushed} = Messages.flush(t)
    {_, settled} = Tools.settle(t)
    flushed ++ settled
  end

  @doc false
  def stream_update(t, u), do: update(t, u)

  def steering_timeout(t, id) do
    case t.calls[id] do
      {:steer, n} -> {%{t | calls: Map.delete(t.calls, id)}, [Steering.receipt(n, "unknown")]}
      _ -> {t, []}
    end
  end

  @doc """
  Nothing has come for a while since the agent asked to be told so
  (`{:quiet, ms, ref}`): the turn it began by itself is over.
  """
  def quiet(%{own: %{ref: ref} = own, prompting: nil} = t, ref) when is_reference(ref) do
    open? = Enum.any?(t.tools, fn {_, tool} -> not tool.done and tool[:outlives] != true end)

    if open? and not t.cancelled,
      do: {t, []},
      else: turn_over(%{t | own: nil}, %{"result" => %{"usage" => own.usage}})
  end

  def quiet(t, _), do: {t, []}

  # A message sent into the turn may be what this answers.
  defp settled(t, kind, m) do
    case t.harness.steering.reply(t, kind, m) do
      {:halt, t, out} ->
        {t, out}

      {:cont, t, before} ->
        {t, out} = answered(t, kind, m)
        {t, before ++ out}
    end
  end

  defp answered(t, :initialize, %{"result" => result}) do
    t = %{
      t
      | version: get_in(result, ["agentInfo", "version"]),
        steering: t.harness.steering.supported?(result),
        fork: t.harness.checkpoints.supported?(result)
    }

    if method = t.harness.sign_in,
      do: call(t, "authenticate", :authenticate, %{"methodId" => method}),
      else: open_session(t)
  end

  defp answered(t, :authenticate, %{"result" => _}), do: open_session(t)
  defp answered(t, :authenticate, m), do: answered(t, :session, m)

  # What was asked for, one after another; one it does not have is let go,
  # and the session says what it runs with instead.
  defp answered(t, {:opening, rest}, m) do
    options = get_in(m, ["result", "configOptions"])

    opening = if options, do: Map.put(t.opening, "configOptions", options), else: t.opening
    set_first(%{t | opening: opening}, rest)
  end

  defp answered(%{opts: %{fork_at: _, resume: original}} = t, :session, %{"result" => result})
       when not is_map_key(result, "sessionId") or
              not is_binary(:erlang.map_get("sessionId", result)) or
              :erlang.map_get("sessionId", result) in ["", original] do
    answered(t, :session, %{"error" => "The fork did not return a new session."})
  end

  defp answered(t, :session, %{"result" => result}),
    do: set_first(%{t | opening: result}, t.harness.opening.after_open(t.opts))

  # The account, not the agent: it started, and could not sign in. Said
  # with its own status (77, as sysexits' "no permission"), so going back
  # to an older version is not what Loopyard does about it.
  defp answered(t, :session, %{"error" => error}) when is_map(error) do
    if sign_in?(error) do
      {t, [{:exit, @not_signed_in, "The agent could not sign in: #{message(error)}"}]}
    else
      session_failed(t, error)
    end
  end

  defp answered(t, :session, %{"error" => error}), do: session_failed(t, error)

  defp answered(_t, :initialize, %{"error" => error}),
    do: {%__MODULE__{}, [{:exit, 1, "The agent did not start: #{message(error)}"}]}

  defp answered(t, :prompt, m), do: turn_over(t, m)

  defp answered(t, {:config, rid, id, value, rev}, %{"result" => result}) do
    # If a notification has taken this setting away, a late response
    # cannot restore it or overwrite the newly advertised selection.
    t = if rev == t.revision, do: Settings.applied(t, id, value, result["configOptions"]), else: t

    init =
      if id != "reasoning_effort" or result["configOptions"] != nil,
        do: [
          {:loopyard,
           %{
             "type" => "system",
             "subtype" => "init",
             "session_id" => t.session,
             "capabilities" => Settings.capabilities(t),
             "model" => t.config["model"]
           }}
        ],
        else: []

    response =
      if t.config[id] == value,
        do: success(rid, %{}),
        else: error(rid, "The setting changed. Check the current selection.")

    {t, [{:loopyard, response} | init]}
  end

  defp answered(t, {:config, rid, _id, _value, _rev}, %{"error" => error}),
    do: {t, [{:loopyard, error(rid, message(error))}]}

  defp answered(t, _kind, _m), do: {t, []}

  # The turn is over, whoever began it.
  defp turn_over(t, m) do
    {t, flushed} = Messages.flush(t)
    stopped = t.cancelled or get_in(m, ["result", "stopReason"]) == "cancelled"

    {t, ended} =
      Enum.reduce(t.harness.steps, {t, []}, fn step, {t, out} ->
        {t, more} = step.ended(t, stopped)
        {t, out ++ more}
      end)

    {t, settled} = Tools.settle(t)

    result =
      case failed(t, m) do
        %{"result" => r} ->
          stop = r["stopReason"]
          cancelled = stop == "cancelled" or t.cancelled

          %{
            "type" => "result",
            "subtype" => "success",
            "is_error" => stop in ["refusal"],
            "result" => if(stop == "refusal", do: "The agent refused this request."),
            "terminal_reason" => if(cancelled, do: "aborted_streaming", else: "completed"),
            "usage" => Usage.add(t.carried, t.harness.tokens.tokens(r["usage"]))
          }

        %{"error" => error} ->
          %{
            "type" => "result",
            "subtype" => "error_during_execution",
            "is_error" => true,
            "result" => message(error),
            "terminal_reason" => if(t.cancelled, do: "aborted_streaming", else: "error")
          }
      end

    t = %{t | seq: t.seq + 1, prompting: nil, cancelled: false, failed: nil, carried: nil}

    result =
      Map.merge(result, %{
        "session_id" => t.session,
        "uuid" => "acp-result-#{t.session}-#{t.seq}",
        "checkpoint" => t.cursor,
        "queued_turn_count" => length(t.queue)
      })

    {t, next} =
      case t.queue do
        [blocks | rest] -> prompt(%{t | queue: rest}, blocks)
        [] -> {t, []}
      end

    {t, cancels} = cancel_asks(t, fn {_, _, owner} -> is_nil(owner) end)
    {t, flushed ++ ended ++ settled ++ cancels ++ [{:loopyard, result}] ++ next}
  end

  defp open_session(t) do
    params =
      %{
        "cwd" => t.opts.cwd,
        "mcpServers" => t.opts[:mcp] || []
      }
      |> Map.merge(t.harness.opening.params(t.opts))

    case Checkpoint.open(t.opts, t.harness.checkpoints, t.fork) do
      :refused -> answered(t, :session, %{"error" => "Fork unavailable"})
      {method, fields} -> call(t, method, :session, Map.merge(params, fields))
    end
  end

  defp set_first(t, [%{"configId" => id, "value" => value} | rest]) do
    call(t, "session/set_config_option", {:opening, rest}, %{
      "sessionId" => t.opening["sessionId"] || t.opts[:resume],
      "configId" => t.harness.options.wire_id(id),
      "value" => value
    })
  end

  defp set_first(t, []), do: opened(%{t | opening: nil}, t.opening)

  defp opened(t, result) do
    session = result["sessionId"] || t.opts[:resume]
    t = %{t | session: session, ready: true} |> Settings.open(result)

    init = %{
      "type" => "system",
      "subtype" => "init",
      "session_id" => session,
      "model" => t.config["model"],
      "cwd" => t.opts.cwd,
      "capabilities" => Settings.capabilities(t),
      "agent_version" => t.version
    }

    before =
      case t.early_commands do
        {^session, commands} -> [commands_frame(commands)]
        _ -> []
      end

    {t, out} = replay(%{t | early: [], early_commands: nil}, t.early)
    {t, [{:loopyard, init} | before ++ out]}
  end

  defp replay(t, early) do
    Enum.reduce(early, {t, []}, fn m, {t, out} ->
      {t, more} = from_loopyard(t, m)
      {t, out ++ more}
    end)
  end

  # --- session/update ---

  # What the harness has parts for goes to them first.
  defp update(t, u) do
    with :pass <- Harness.first(t, :update, [t, u]), do: ordinary(t, u)
  end

  defp ordinary(t, %{"sessionUpdate" => "agent_message_chunk"} = chunk) do
    case t.harness.failures.said(chunk) do
      nil -> Messages.chunk(t, "text", chunk)
      why -> {%{t | failed: why}, []}
    end
  end

  defp ordinary(t, %{"sessionUpdate" => "agent_thought_chunk"} = chunk),
    do: Messages.chunk(t, "thinking", chunk)

  defp ordinary(t, %{"sessionUpdate" => "tool_call", "toolCallId" => id} = call) do
    {t, flushed} = Messages.flush(t)
    {t, frames} = Tools.start(t, id, call)
    {t, flushed ++ frames}
  end

  defp ordinary(t, %{"sessionUpdate" => "tool_call_update", "toolCallId" => _} = update),
    do: Tools.update(t, update)

  defp ordinary(t, %{"sessionUpdate" => "plan", "entries" => entries}) when is_list(entries) do
    {t, flushed} = Messages.flush(t)
    {t, frames} = Plan.update(t, entries)
    {t, flushed ++ frames}
  end

  defp ordinary(t, %{"sessionUpdate" => "usage_update"} = u),
    do: {%{t | usage: Map.take(u, ["used", "size"])}, []}

  defp ordinary(t, %{
         "sessionUpdate" => "available_commands_update",
         "availableCommands" => commands
       })
       when is_list(commands),
       do: {t, [commands_frame(Settings.commands(commands))]}

  defp ordinary(t, %{"sessionUpdate" => "current_mode_update", "currentModeId" => mode})
       when is_binary(mode),
       do: Settings.config_update(Settings.mode_changed(t, mode))

  defp ordinary(t, %{"sessionUpdate" => "config_option_update", "configOptions" => options}),
    do: Settings.config_update(Settings.configured(t, options))

  defp ordinary(%{fork: true, prompting: id} = t, %{"sessionUpdate" => "cursor_update"} = update)
       when not is_nil(id), do: {%{t | cursor: t.harness.checkpoints.cursor(update)}, []}

  defp ordinary(t, _other), do: {t, []}

  defp commands_frame(commands),
    do:
      {:loopyard,
       %{"type" => "system", "subtype" => "available_commands", "commands" => commands}}

  defdelegate user_result(id, text, error?), to: Tools
  defdelegate image_result(id, content), to: Tools
  defdelegate prompt_blocks(content, media \\ Prompt), to: Prompt

  # --- JSON-RPC ---

  @doc "A request to the agent; its answer comes back as `kind`."
  def call(t, method, kind, params) do
    id = t.next

    {%{t | next: id + 1, calls: Map.put(t.calls, id, kind)},
     [{:agent, %{"jsonrpc" => "2.0", "id" => id, "method" => method, "params" => params}}]}
  end

  defp notify(method, params), do: %{"jsonrpc" => "2.0", "method" => method, "params" => params}
  defp reply(id, result), do: %{"jsonrpc" => "2.0", "id" => id, "result" => result}
  defp not_here, do: %{"code" => -32601, "message" => "Loopyard does not provide this."}

  defp success(rid, body),
    do: %{
      "type" => "control_response",
      "response" => %{"subtype" => "success", "request_id" => rid, "response" => body}
    }

  defp error(rid, text),
    do: %{
      "type" => "control_response",
      "response" => %{"subtype" => "error", "request_id" => rid, "error" => text}
    }

  defp message(%{"data" => %{"message" => text}}) when is_binary(text), do: text
  defp message(%{"message" => text}) when is_binary(text), do: text
  defp message(other), do: inspect(other)

  defp session_failed(t, error) do
    why =
      if t.opts[:resume],
        do: "No conversation found with session ID #{t.opts[:resume]}: #{message(error)}",
        else: "The agent could not start a session: #{message(error)}"

    {t, [{:exit, 1, why}]}
  end

  @doc "The exit status for an agent that could not sign in."
  def not_signed_in, do: @not_signed_in

  # ACP's "authentication required" (-32000), or words that say the same.
  defp sign_in?(%{"code" => -32000}), do: true

  defp sign_in?(error),
    do:
      message(error) =~
        ~r/auth(entication|orization)? required|not (logged|signed) in|unauthori[sz]ed|\b401\b|invalid api key|log ?in/i

  defp failed(%{failed: why, cancelled: false}, _) when is_binary(why),
    do: %{"error" => %{"message" => why}}

  defp failed(_, m), do: m
end
