defmodule LoopyardRunner.Acp.Tools do
  @moduledoc "Tool identity, incremental output, image delivery and completion."
  def start(t, id, call) do
    tool = %{raw: call, title: call["title"], out: [], done: false}
    t = %{t | tools: Map.put(t.tools, id, tool)}
    {t, done} = maybe_done(t, id, call)
    {t, [{:loopyard, tool_use(id, call)}] ++ done}
  end

  def update(t, %{"sessionUpdate" => "tool_call_update", "toolCallId" => id} = u) do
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
  def settle(t) do
    out =
      for {id, %{done: false} = tool} <- t.tools,
          do: {:loopyard, user_result(id, blank_or(output(tool), "Stopped."), true)}

    {%{t | tools: %{}}, out}
  end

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
         %{
           "command" => command(raw["command"] || raw["CommandLine"]) || call["title"],
           "description" => call["title"]
         }}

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
  def hidden?(%{"kind" => "think", "toolCallId" => "guardian_assessment:" <> _}), do: true
  def hidden?(_), do: false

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

    # Antigravity says a command's output in both places.
    [terminal, Enum.join(content, "\n"), if(terminal == "", do: raw_out, else: "")]
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
    |> Enum.join("\n")
  end

  defp blank_or("", other), do: other
  defp blank_or(text, _), do: text
end
