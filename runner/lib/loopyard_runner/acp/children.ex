defmodule LoopyardRunner.Acp.Children do
  @moduledoc """
  ACP sessions have independent streams and tool namespaces. A child may
  continue past the parent's turn or run again under the same session ID.
  Each run gets a fresh task and a private translator for its stream.
  """
  alias LoopyardRunner.Acp.Translate

  def owner(t, sid) when sid == t.session, do: nil
  def owner(t, sid), do: get_in(t.children, [sid, :key]) || :unknown

  def scope(nil, update), do: update

  def scope(key, %{"toolCallId" => id} = u) when is_binary(id),
    do: %{u | "toolCallId" => key <> "-" <> id}

  def scope(_, u), do: u

  # A descendant can finish after its parent. Trust the relationship
  # established while both were live, never an unknown sender.
  def route(t, sid, %{"sessionUpdate" => "subagent_update", "sessionId" => id} = update) do
    case t.children[id] do
      %{parent_sid: ^sid, key: key, parent: parent} when is_binary(key) ->
        dispatch(t, parent, sid, update)

      _ ->
        route_known(t, sid, update)
    end
  end

  def route(t, sid, update), do: route_known(t, sid, update)

  defp route_known(t, sid, update) do
    case owner(t, sid) do
      :unknown -> {t, []}
      parent -> dispatch(t, parent, sid, update)
    end
  end

  defp dispatch(t, parent, sid, %{"sessionUpdate" => "subagent_update", "sessionId" => id} = u)
       when is_binary(id) and id != t.session and id != sid do
    child =
      t.children[id] ||
        %{
          parent: parent,
          parent_sid: sid,
          cancel: false,
          key: nil,
          title: nil,
          description: nil,
          stream: nil
        }

    state = u["state"] || %{}
    old = child

    cancel =
      case u["capabilities"] do
        %{"cancel" => flag} -> is_map(flag)
        _ -> child.cancel
      end

    child = %{
      child
      | cancel: cancel,
        title: u["title"] || child.title,
        description: u["description"] || child.description
    }

    cond do
      child.parent_sid != sid ->
        {t, []}

      state["state"] == "running" and is_nil(child.key) ->
        key = "acp_" <> Base.url_encode64(:crypto.strong_rand_bytes(15), padding: false)

        child = %{
          child
          | parent: parent,
            key: key,
            stream: %Translate{harness: t.harness, session: key, ready: true}
        }

        input = %{
          "description" => child.title || child.description || t.harness.name,
          "prompt" => child.description,
          "subagent_type" => t.harness.name
        }

        head = %{
          "type" => "assistant",
          "parent_tool_use_id" => parent,
          "message" => %{
            "id" => key,
            "role" => "assistant",
            "content" => [
              %{"type" => "tool_use", "id" => key, "name" => "Agent", "input" => input}
            ]
          }
        }

        start =
          Map.merge(input, %{
            "type" => "system",
            "subtype" => "task_started",
            "task_id" => key,
            "cancel" => cancel,
            "tool_use_id" => key,
            "is_backgrounded" => true
          })

        {put_in(t.children[id], child), [{:loopyard, head}, {:loopyard, start}]}

      state["state"] in ["idle", "unknown"] and is_binary(child.key) ->
        finish(t, id, child, state)

      child != old and is_binary(child.key) ->
        fields = %{
          "cancel" => child.cancel,
          "description" => child.title || child.description,
          "prompt" => child.description
        }

        {put_in(t.children[id], child), [{:loopyard, patch(child.key, fields)}]}

      true ->
        {put_in(t.children[id], child), []}
    end
  end

  defp dispatch(t, _, sid, %{
         "sessionUpdate" => "session_message",
         "recipientSessionId" => dest,
         "content" => blocks
       })
       when is_list(blocks) do
    text = for %{"type" => "text", "text" => s} <- blocks, is_binary(s), into: "", do: s

    case t.children[dest] do
      %{key: key} = child when sid == dest and text != "" ->
        out = if key, do: [{:loopyard, patch(key, %{"prompt" => text})}], else: []
        {put_in(t.children[dest], %{child | description: text}), out}

      _ ->
        {t, []}
    end
  end

  defp dispatch(t, nil, _, u), do: Translate.stream_update(t, u)

  defp dispatch(t, _, _, %{"sessionUpdate" => kind})
       when kind in ~w(config_option_update current_mode_update available_commands_update),
       do: {t, []}

  defp dispatch(t, key, sid, u) do
    {stream, out} = Translate.stream_update(t.children[sid].stream, scope(key, u))
    {put_in(t.children[sid].stream, stream), attach(out, key)}
  end

  def patch(key, fields),
    do: %{"type" => "system", "subtype" => "task_updated", "task_id" => key, "patch" => fields}

  def attach(out, key) do
    Enum.map(out, fn
      {:loopyard, m} -> {:loopyard, Map.put(m, "parent_tool_use_id", key)}
      {:view_image, id, path, nil} -> {:view_image, id, path, key}
      other -> other
    end)
  end

  defp tokens(%{"inputTokens" => i, "outputTokens" => o}) when is_integer(i) and is_integer(o),
    do: i + o

  defp tokens(_), do: nil

  defp finish(t, id, c, state) do
    key = c.key

    status =
      case state["stopReason"] do
        "end_turn" -> "completed"
        "error" -> "failed"
        _ -> "stopped"
      end

    {expired, asks} = Enum.split_with(t.asks, fn {_, {_, _, owner}} -> owner == key end)

    cancels =
      for {rid, _} <- expired,
          do: {:loopyard, %{"type" => "control_cancel_request", "request_id" => rid}}

    usage = state["usage"] || c.stream.usage || %{}

    done = %{
      "type" => "system",
      "subtype" => "task_notification",
      "task_id" => key,
      "status" => status,
      "summary" => get_in(state, ["error", "message"]),
      "usage" => %{
        "total_tokens" => usage["totalTokens"] || usage["total_tokens"] || tokens(usage),
        "tool_uses" => map_size(c.stream.tools)
      }
    }

    result = Translate.user_result(key, "", status != "completed")
    t = %{t | asks: Map.new(asks), children: Map.delete(t.children, id)}

    {t,
     attach(Translate.finish_stream(c.stream), key) ++
       cancels ++ [{:loopyard, result}, {:loopyard, done}]}
  end
end
