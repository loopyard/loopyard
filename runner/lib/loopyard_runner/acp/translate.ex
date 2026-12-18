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
  `{:view_image, tool_id, path, parent}`, `{:agent, map}` and `{:exit, status, why}`.

  The shapes were taken from `@agentclientprotocol/codex-acp` 2.16.0 driving
  Codex (test/fixtures/acp); what an agent sends that is not understood here
  is let go.
  """

  alias LoopyardRunner.Acp.{Children, Form, Steering}

  defstruct children: %{},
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
            # The assistant message being streamed: `%{id:, text:}` or nil.
            msg: nil,
            thought: nil,
            seq: 0,
            tools: %{},
            # Tool calls that are not shown (the agent's own review of a step).
            hidden: MapSet.new(),
            # A permission asked of the person: Loopyard's id => {rpc id, options}.
            asks: %{},
            config: %{},
            efforts: [],
            models: [],
            usage: nil,
            # The agent's own version, as it said when it started.
            version: nil

  @protocol 1

  @doc """
  Begin. `opts`: `cwd` (required), `resume` (a session id), `model`,
  `effort`, `mode`, `brief` (appended to the agent's own system prompt) and
  `mcp` (ACP `mcpServers` entries).
  """
  def start(opts) do
    t = %__MODULE__{opts: Map.new(opts)}

    call(t, "initialize", :initialize, %{
      "protocolVersion" => @protocol,
      "clientCapabilities" => %{
        "fs" => %{"readTextFile" => false, "writeTextFile" => false},
        "subagents" => %{},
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
      {t, flushed} = flush(t)
      params = Steering.params(t.session, prompt_blocks(content))
      {t, out} = call(t, "_session/steering", {:steer, n}, params)
      {t, flushed ++ out}
    else
      {t, [Steering.receipt(n, "deferred")]}
    end
  end

  def from_loopyard(t, %{"type" => "user", "message" => %{"content" => content}}) do
    blocks = prompt_blocks(content)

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
        {%{t | asks: asks}, [{:agent, reply(id, Form.answer(response, fields))}]}

      {{id, options, _}, asks} ->
        outcome = permission_outcome(response, options)
        {%{t | asks: asks}, [{:agent, reply(id, %{"outcome" => outcome})}]}
    end
  end

  def from_loopyard(t, _other), do: {t, []}

  defp prompt(t, blocks) do
    {t, out} =
      call(%{t | cancelled: false}, "session/prompt", :prompt, %{
        "sessionId" => t.session,
        "prompt" => blocks
      })

    {%{t | prompting: t.next - 1}, out}
  end

  # Loopyard's requests to Claude Code, each answered as Claude would.
  defp control(t, rid, %{"subtype" => "initialize"}),
    do: {t, [{:loopyard, success(rid, %{"models" => t.models})}]}

  defp control(t, rid, %{"subtype" => "interrupt"}) do
    out =
      if t.prompting,
        do: [{:agent, notify("session/cancel", %{"sessionId" => t.session})}],
        else: []

    {%{t | cancelled: t.prompting != nil, queue: []}, out ++ [{:loopyard, success(rid, %{})}]}
  end

  defp control(t, rid, %{"subtype" => "set_model", "model" => model}) when is_binary(model),
    do: set_config(t, rid, "model", model)

  defp control(t, rid, %{
         "subtype" => "apply_flag_settings",
         "settings" => %{"effortLevel" => effort}
       })
       when is_binary(effort),
       do: set_config(t, rid, "reasoning_effort", effort)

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
      call(t, "session/set_config_option", {:config, rid, id, value}, %{
        "sessionId" => t.session,
        "configId" => id,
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
      {kind, calls} -> answered(%{t | calls: calls}, kind, m)
    end
  end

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
        case Form.parse(p) do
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
      do: {t, limits(params)}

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
    {name, input} = tool_shape(Map.merge(known[:raw] || %{}, call))

    ask_person(t, id, owner, p["options"] || [], %{
      "subtype" => "can_use_tool",
      "tool_name" => name,
      "display_name" => name,
      "input" => input,
      "description" => call["title"] || known[:title],
      "tool_use_id" => tool_id
    })
  end

  defp ask_person(t, id, owner, options, request) do
    {t, flushed} =
      if owner do
        {sid, child} = Enum.find(t.children, fn {_, child} -> child.key == owner end)
        {stream, out} = flush(child.stream)
        {put_in(t.children[sid].stream, stream), Children.attach(out, owner)}
      else
        flush(t)
      end

    rid = "acp_" <> Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)
    request = Map.put(request, "parent_tool_use_id", owner)

    {%{t | asks: Map.put(t.asks, rid, {id, options, owner})},
     flushed ++
       [{:loopyard, %{"type" => "control_request", "request_id" => rid, "request" => request}}]}
  end

  @doc false
  def finish_stream(t) do
    {t, flushed} = flush(t)
    {_, settled} = settle_tools(t)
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

  defp answered(t, {:steer, n}, reply), do: {t, [Steering.receipt(n, Steering.outcome(reply))]}

  defp answered(t, :initialize, %{"result" => result}) do
    t = %{
      t
      | version: get_in(result, ["agentInfo", "version"]),
        steering: Steering.supported?(result)
    }

    params =
      %{
        "cwd" => t.opts.cwd,
        "mcpServers" => t.opts[:mcp] || []
      }
      |> put_if("systemPrompt", system_prompt(t.opts[:brief]))
      |> put_if("configOptions", initial_config(t.opts))

    case t.opts[:resume] do
      id when is_binary(id) ->
        call(t, "session/resume", :session, Map.put(params, "sessionId", id))

      _ ->
        call(t, "session/new", :session, params)
    end
  end

  defp answered(t, :session, %{"result" => result}) do
    session = result["sessionId"] || t.opts[:resume]
    t = %{t | session: session, ready: true} |> configured(result["configOptions"])

    init = %{
      "type" => "system",
      "subtype" => "init",
      "session_id" => session,
      "model" => t.config["model"],
      "cwd" => t.opts.cwd,
      "capabilities" => capabilities(t),
      "agent_version" => t.version
    }

    {t, out} = replay(%{t | early: []}, t.early)
    {t, [{:loopyard, init} | out]}
  end

  defp answered(t, :session, %{"error" => error}) do
    why =
      if t.opts[:resume],
        do: "No conversation found with session ID #{t.opts[:resume]}: #{message(error)}",
        else: "The agent could not start a session: #{message(error)}"

    {t, [{:exit, 1, why}]}
  end

  defp answered(_t, :initialize, %{"error" => error}),
    do: {%__MODULE__{}, [{:exit, 1, "The agent did not start: #{message(error)}"}]}

  defp answered(t, :prompt, m) do
    {t, flushed} = flush(t)
    {t, settled} = settle_tools(t)

    result =
      case m do
        %{"result" => r} ->
          stop = r["stopReason"]
          cancelled = stop == "cancelled" or t.cancelled

          %{
            "type" => "result",
            "subtype" => "success",
            "is_error" => stop in ["refusal"],
            "result" => if(stop == "refusal", do: "The agent refused this request."),
            "terminal_reason" => if(cancelled, do: "aborted_streaming", else: "completed"),
            "usage" => usage(r["usage"])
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

    t = %{t | seq: t.seq + 1, prompting: nil, cancelled: false}

    result =
      Map.merge(result, %{
        "session_id" => t.session,
        "uuid" => "acp-result-#{t.session}-#{t.seq}",
        "queued_turn_count" => length(t.queue)
      })

    {t, next} =
      case t.queue do
        [blocks | rest] -> prompt(%{t | queue: rest}, blocks)
        [] -> {t, []}
      end

    {t, cancels} = cancel_asks(t, fn {_, _, owner} -> is_nil(owner) end)
    {t, flushed ++ settled ++ cancels ++ [{:loopyard, result}] ++ next}
  end

  defp answered(t, {:config, rid, id, value}, %{"result" => result}) do
    t = configured(%{t | config: Map.put(t.config, id, value)}, result["configOptions"])

    init =
      if id == "model",
        do: [
          {:loopyard,
           %{
             "type" => "system",
             "subtype" => "init",
             "session_id" => t.session,
             "capabilities" => capabilities(t),
             "model" => t.config["model"]
           }}
        ],
        else: []

    {t, [{:loopyard, success(rid, %{})} | init]}
  end

  defp answered(t, {:config, rid, _id, _value}, %{"error" => error}),
    do: {t, [{:loopyard, error(rid, message(error))}]}

  defp answered(t, _kind, _m), do: {t, []}

  defp replay(t, early) do
    Enum.reduce(early, {t, []}, fn m, {t, out} ->
      {t, more} = from_loopyard(t, m)
      {t, out ++ more}
    end)
  end

  # --- session/update ---

  defp update(t, %{
         "sessionUpdate" => "agent_message_chunk",
         "content" => %{"type" => "text", "text" => text}
       }) do
    {t, out} = flush_thought(t)
    {t, id} = message_id(t)
    sofar = if t.msg, do: t.msg.text, else: ""
    {%{t | msg: %{id: id, text: sofar <> text}}, out ++ [{:loopyard, stream(id, text)}]}
  end

  defp update(t, %{
         "sessionUpdate" => "agent_thought_chunk",
         "content" => %{"type" => "text", "text" => text}
       }),
       do: {%{t | thought: (t.thought || "") <> text}, []}

  defp update(t, %{"sessionUpdate" => "tool_call", "toolCallId" => id} = call) do
    if hidden?(call) do
      {%{t | hidden: MapSet.put(t.hidden, id)}, []}
    else
      {t, flushed} = flush(t)
      tool = %{raw: call, title: call["title"], out: [], done: false}
      t = %{t | tools: Map.put(t.tools, id, tool)}
      {t, done} = maybe_done(t, id, call)
      {t, flushed ++ [{:loopyard, tool_use(id, call)}] ++ done}
    end
  end

  defp update(t, %{"sessionUpdate" => "tool_call_update", "toolCallId" => id} = u) do
    cond do
      MapSet.member?(t.hidden, id) ->
        {t, []}

      # A late duplicate must not put megabytes of discarded output back.
      match?(%{done: true}, t.tools[id]) ->
        {t, []}

      tool = t.tools[id] ->
        raw = Map.merge(tool.raw, Map.drop(u, ["sessionUpdate", "_meta"]))
        delta = get_in(u, ["_meta", "terminal_output_delta", "data"])
        out = if is_binary(delta), do: [tool.out, delta], else: tool.out
        # A step whose input arrives after it began (an edit's diff) is said again.
        again =
          if Map.has_key?(u, "rawInput") or diff?(u["content"]),
            do: [{:loopyard, tool_use(id, raw)}],
            else: []

        t = %{t | tools: Map.put(t.tools, id, %{tool | raw: raw, out: out})}
        {t, done} = maybe_done(t, id, u)
        {t, again ++ done}

      true ->
        {t, []}
    end
  end

  defp update(t, %{"sessionUpdate" => "plan", "entries" => entries}) when is_list(entries) do
    {t, flushed} = flush(t)
    {t, id} = {%{t | seq: t.seq + 1}, "acp-plan-#{t.session}-#{t.seq + 1}"}

    todos =
      for e <- entries,
          do: %{
            "content" => e["content"],
            "activeForm" => e["content"],
            "status" => plan_status(e["status"])
          }

    use = %{
      "type" => "assistant",
      "parent_tool_use_id" => nil,
      "message" => %{
        "id" => "acp-msg-" <> id,
        "role" => "assistant",
        "content" => [
          %{
            "type" => "tool_use",
            "id" => id,
            "name" => "TodoWrite",
            "input" => %{"todos" => todos}
          }
        ]
      }
    }

    done = user_result(id, "Plan updated.", false)
    {t, flushed ++ [{:loopyard, use}, {:loopyard, done}]}
  end

  defp update(t, %{"sessionUpdate" => "usage_update"} = u),
    do: {%{t | usage: Map.take(u, ["used", "size"])}, []}

  defp update(t, %{"sessionUpdate" => "config_option_update", "configOptions" => options}),
    do: config_update(configured(t, options))

  defp update(t, _other), do: {t, []}

  # Done: the step's result goes to Loopyard as a tool_result, once.
  defp maybe_done(t, id, %{"status" => status}) when status in ["completed", "failed"] do
    case t.tools[id] do
      %{done: false} = tool ->
        # A generation can include megabytes of PNG data twice. Keep only
        # the completion marker once the result has been emitted.
        done = %{tool | done: true, raw: %{}, out: []}
        {%{t | tools: Map.put(t.tools, id, done)}, [completed(id, tool, status)]}

      _ ->
        {t, []}
    end
  end

  defp maybe_done(t, _id, _u), do: {t, []}

  # The resource link and location must agree with the native image tool.
  # Ordinary reads, failed calls and third-party resource links stay text.
  defp completed(
         id,
         %{
           raw: %{
             "name" => "view_image",
             "kind" => "read",
             "rawInput" => %{"path" => path},
             "locations" => [%{"path" => path}],
             "content" => [
               %{"type" => "content", "content" => %{"type" => "resource_link", "uri" => path}}
             ]
           }
         },
         "completed"
       )
       when is_binary(path) and path != "", do: {:view_image, id, path, nil}

  # Never guess a file from incomplete metadata or report silent success.
  defp completed(id, %{raw: %{"name" => "view_image"}}, "completed"),
    do: {:loopyard, image_result(id, "Image preview unavailable.")}

  defp completed(
         id,
         %{raw: %{"kind" => "other", "title" => "Image generation"} = raw} = tool,
         "completed"
       ) do
    {:loopyard, image_result(id, LoopyardRunner.Acp.Image.generated(raw, output(tool)))}
  end

  defp completed(id, tool, status),
    do: {:loopyard, user_result(id, output(tool), status == "failed")}

  # Steps still open when the turn ends (it was stopped) end with it.
  defp settle_tools(t) do
    out =
      for {id, %{done: false} = tool} <- t.tools,
          do: {:loopyard, user_result(id, blank_or(output(tool), "Stopped."), true)}

    {%{t | tools: %{}}, out}
  end

  # --- the assistant message being streamed ---

  defp message_id(%{msg: %{id: id}} = t), do: {t, id}

  defp message_id(t) do
    seq = t.seq + 1
    {%{t | seq: seq}, "acp-msg-#{t.session}-#{seq}"}
  end

  defp stream(id, text),
    do: %{
      "type" => "stream_event",
      "api_message_id" => id,
      "parent_tool_use_id" => nil,
      "event" => %{
        "type" => "content_block_delta",
        "index" => 0,
        "delta" => %{"type" => "text_delta", "text" => text}
      }
    }

  defp flush(t) do
    {t, thought} = flush_thought(t)

    case t.msg do
      %{id: id, text: text} when text != "" ->
        {%{t | msg: nil},
         thought ++ [{:loopyard, assistant(id, [%{"type" => "text", "text" => text}])}]}

      _ ->
        {%{t | msg: nil}, thought}
    end
  end

  defp flush_thought(%{thought: text} = t) when is_binary(text) and text != "" do
    seq = t.seq + 1
    id = "acp-thought-#{t.session}-#{seq}"

    {%{t | thought: nil, seq: seq},
     [{:loopyard, assistant(id, [%{"type" => "thinking", "thinking" => text}])}]}
  end

  defp flush_thought(t), do: {%{t | thought: nil}, []}

  defp assistant(id, content),
    do: %{
      "type" => "assistant",
      "parent_tool_use_id" => nil,
      "message" => %{"id" => id, "role" => "assistant", "content" => content}
    }

  @doc false
  def user_result(id, text, error?),
    do: %{
      "type" => "user",
      "parent_tool_use_id" => nil,
      "message" => %{
        "role" => "user",
        "content" => [
          %{"type" => "tool_result", "tool_use_id" => id, "content" => text, "is_error" => error?}
        ]
      }
    }

  @doc false
  def image_result(id, content) do
    result =
      user_result(id, blank_or(content, "Image preview unavailable."), not is_list(content))

    put_in(result, ["message", "content", Access.at(0), "integration"], "image")
  end

  defp tool_use(id, call) do
    {name, input} = tool_shape(call)

    %{
      "type" => "assistant",
      "parent_tool_use_id" => nil,
      "message" => %{
        "id" => "acp-tool-" <> id,
        "role" => "assistant",
        "content" => [%{"type" => "tool_use", "id" => id, "name" => name, "input" => input}]
      }
    }
  end

  @doc """
  An ACP tool call as one of Claude Code's tools, so it is shown the way the
  same step of Claude's is: a command as Bash, a change to a file as Edit,
  and so on. Anything else keeps the agent's own title.
  """
  def tool_shape(call) do
    raw = if is_map(call["rawInput"]), do: call["rawInput"], else: %{}
    path = first_path(call)

    case call["kind"] do
      "execute" ->
        {"Bash",
         %{"command" => command(raw["command"]) || call["title"], "description" => call["title"]}}

      "edit" ->
        case diff(call["content"]) do
          %{"path" => p, "oldText" => old, "newText" => new} when is_binary(old) ->
            {"Edit", %{"file_path" => p, "old_string" => old, "new_string" => new}}

          %{"path" => p, "newText" => new} ->
            {"Write", %{"file_path" => p, "content" => new}}

          _ ->
            {"Edit", Map.merge(raw, %{"file_path" => path || call["title"]})}
        end

      "read" ->
        {"Read", %{"file_path" => path || call["title"]}}

      "search" ->
        {"Grep", Map.merge(%{"pattern" => call["title"]}, raw)}

      "fetch" ->
        {"WebFetch", Map.merge(%{"url" => call["title"]}, raw)}

      _ ->
        {call["title"] || call["name"] || "Tool", raw}
    end
  end

  defp command(list) when is_list(list), do: Enum.join(list, " ")
  defp command(text) when is_binary(text), do: text
  defp command(_), do: nil

  defp first_path(%{"locations" => [%{"path" => p} | _]}) when is_binary(p), do: p
  defp first_path(_), do: nil

  defp diff(content) when is_list(content),
    do: Enum.find(content, &match?(%{"type" => "diff"}, &1))

  defp diff(_), do: nil

  defp diff?(content), do: diff(content) != nil

  # The agent's review of its own step before it runs: not a step of its own.
  defp hidden?(%{"kind" => "think", "toolCallId" => "guardian_assessment:" <> _}), do: true
  defp hidden?(_), do: false

  defp output(tool) do
    terminal = IO.iodata_to_binary(tool.out)

    content =
      for %{"type" => "content", "content" => %{"type" => "text", "text" => text}} <-
            List.wrap(tool.raw["content"]),
          do: text

    raw_out =
      case tool.raw["rawOutput"] do
        %{"output" => text} when is_binary(text) -> text
        %{"stdout" => text} when is_binary(text) -> text
        text when is_binary(text) -> text
        _ -> ""
      end

    [terminal, Enum.join(content, "\n"), if(terminal == "", do: raw_out, else: "")]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  defp blank_or("", other), do: other
  defp blank_or(text, _), do: text

  defp plan_status("in_progress"), do: "in_progress"
  defp plan_status("completed"), do: "completed"
  defp plan_status(_), do: "pending"

  # --- a person's message ---

  @doc "Claude message content as ACP prompt blocks."
  def prompt_blocks(text) when is_binary(text), do: [%{"type" => "text", "text" => text}]

  def prompt_blocks(content) when is_list(content) do
    Enum.flat_map(content, fn
      %{"type" => "text", "text" => text} ->
        [%{"type" => "text", "text" => text}]

      %{
        "type" => "image",
        "source" => %{"type" => "base64", "media_type" => type, "data" => data}
      } ->
        [%{"type" => "image", "mimeType" => type, "data" => data}]

      %{"type" => "document", "source" => %{"media_type" => type}} = doc ->
        [
          %{
            "type" => "text",
            "text" => "(A #{type} file#{named(doc)} was attached; it is saved on this machine.)"
          }
        ]

      _ ->
        []
    end)
  end

  defp named(%{"title" => t}) when is_binary(t), do: " \"#{t}\""
  defp named(_), do: ""

  defp permission_outcome(response, options) do
    behaviour = get_in(response, ["response", "behavior"])

    kinds =
      if behaviour == "allow",
        do: ["allow_once", "allow_always"],
        else: ["reject_once", "reject_always"]

    case Enum.find(kinds, fn k -> Enum.find(options, &(&1["kind"] == k)) end) do
      nil ->
        %{"outcome" => "cancelled"}

      kind ->
        %{
          "outcome" => "selected",
          "optionId" => Enum.find(options, &(&1["kind"] == kind))["optionId"]
        }
    end
  end

  # --- limits, as Claude reports them ---

  defp limits(%{"pools" => pools}) when is_list(pools) do
    windows =
      for %{"poolId" => "codex", "meters" => meters} <- pools,
          %{"usedPercent" => used} = meter <- meters,
          is_number(used),
          into: %{} do
        {window_name(meter["window"]),
         %{
           "utilization" => used / 100,
           "resetsAt" => unix(meter["resetsAt"]),
           "status" => if(used >= 100, do: "rejected", else: "allowed")
         }}
      end

    case Enum.max_by(windows, fn {_, w} -> w["utilization"] end, fn -> nil end) do
      nil ->
        []

      {name, top} ->
        info = %{
          "status" => top["status"],
          "resetsAt" => top["resetsAt"],
          "rateLimitType" => name,
          "unifiedWindows" => windows
        }

        [{:loopyard, %{"type" => "rate_limit_event", "rate_limit_info" => info}}]
    end
  end

  defp limits(_), do: []

  defp window_name("P7D"), do: "seven_day"
  defp window_name("PT5H"), do: "five_hour"
  defp window_name(other) when is_binary(other), do: String.downcase(other)
  defp window_name(_), do: "window"

  defp unix(iso) when is_binary(iso) do
    case DateTime.from_iso8601(iso) do
      {:ok, at, _} -> DateTime.to_unix(at)
      _ -> nil
    end
  end

  defp unix(_), do: nil

  # --- config ---

  defp capabilities(t),
    do: %{
      "efforts" => t.efforts,
      "models" => t.models,
      "effort" => t.config["reasoning_effort"],
      "steering" => t.steering
    }

  defp config_update(t) do
    {t,
     [
       {:loopyard,
        %{
          "type" => "system",
          "subtype" => "init",
          "model" => t.config["model"],
          "capabilities" => capabilities(t)
        }}
     ]}
  end

  defp configured(t, options) when is_list(options) do
    config = Map.new(for %{"id" => id, "currentValue" => v} <- options, do: {id, v})

    models =
      case Enum.find(options, &(&1["id"] == "model")) do
        %{"options" => list} when is_list(list) ->
          for o <- list,
              do: %{
                "value" => o["value"],
                "displayName" => o["name"],
                # As Claude says its own: "Name · what it is for".
                "description" =>
                  Enum.join(Enum.reject([o["name"], o["description"]], &is_nil/1), " · ")
              }

        _ ->
          t.models
      end

    efforts =
      case Enum.find(options, &(&1["id"] == "reasoning_effort")) do
        %{"options" => choices} when is_list(choices) ->
          for %{"value" => v} <- choices, is_binary(v), do: v

        _ ->
          []
      end

    %{t | config: Map.merge(t.config, config), models: models, efforts: efforts}
  end

  defp configured(t, _), do: t

  defp initial_config(opts) do
    for {key, id} <- [model: "model", effort: "reasoning_effort", mode: "mode"],
        value = opts[key],
        is_binary(value) and value != "",
        do: %{"configId" => id, "value" => value}
  end

  defp system_prompt(text) when is_binary(text) and text != "",
    do: %{"mode" => "append", "content" => [%{"type" => "text", "text" => text}]}

  defp system_prompt(_), do: nil

  # --- JSON-RPC ---

  defp call(t, method, kind, params) do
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

  defp put_if(map, _key, nil), do: map
  defp put_if(map, _key, []), do: map
  defp put_if(map, key, value), do: Map.put(map, key, value)

  # A turn's tokens, in the names Claude Code gives them, so Loopyard counts
  # them as it counts Claude's. ACP reports no price: what a turn cost is
  # left unsaid rather than guessed.
  defp usage(%{} = u) do
    %{
      "input_tokens" => u["inputTokens"] || 0,
      "output_tokens" => (u["outputTokens"] || 0) + (u["thoughtTokens"] || 0),
      "cache_read_input_tokens" => u["cachedReadTokens"] || 0,
      "cache_creation_input_tokens" => u["cachedWriteTokens"] || 0
    }
  end

  defp usage(_), do: nil
end
