defmodule LoopyardRunner.Acp.Antigravity.Tools do
  @moduledoc """
  The CLI names its own tools and says a tool of an MCP server is a command.
  Here each is what it is: a server's tool under the name Claude has for it,
  a picture it reads as the picture, a command that failed as a failure.
  """
  use LoopyardRunner.Acp.Steps
  alias LoopyardRunner.Acp.Tools

  @drawn ~w(image/png image/jpeg image/gif image/webp)

  # Asked as a form (`Questions`), which is the step to show.
  @impl true
  def update(t, %{"name" => "ask_question", "toolCallId" => id, "status" => status})
      when status != "failed" and not is_map_key(t.tools, id),
      do: {t, []}

  def update(t, %{
        "sessionUpdate" => "tool_call_update",
        "name" => "ask_question",
        "toolCallId" => id,
        "status" => "failed"
      })
      when not is_map_key(t.tools, id),
      do: {t, []}

  def update(_, _), do: :pass

  @impl true
  def shape(%{
        "name" => "call_mcp_tool",
        "rawInput" => %{"ServerName" => s, "ToolName" => n} = raw
      })
      when is_binary(s) and is_binary(n),
      do: {"mcp__#{s}__#{n}", if(is_map(raw["Arguments"]), do: raw["Arguments"], else: %{})}

  def shape(%{"name" => "search_web", "rawInput" => %{"query" => _} = raw}),
    do: {"WebSearch", raw}

  def shape(%{"name" => "run_command", "rawInput" => %{"CommandLine" => line} = raw})
      when is_binary(line) do
    {"Bash", %{"command" => line, "description" => raw["toolSummary"] || line}}
  end

  # "Run manage_task" is the CLI's title for a tool it has no words for.
  def shape(%{"name" => name, "kind" => "other", "title" => "Run " <> name} = call),
    do: {name, call["rawInput"] || %{}}

  def shape(_), do: :pass

  # The arguments stay inside: one named "command" is no shell command.
  @impl true
  def ask(
        %{"name" => "call_mcp_tool", "rawInput" => %{"ServerName" => s, "ToolName" => n} = raw},
        _
      )
      when is_binary(s) and is_binary(n),
      do: {"#{s}: #{n}", %{"arguments" => raw["Arguments"]}, nil}

  def ask(_, _), do: :pass

  @impl true
  def result(
        id,
        %{raw: %{"name" => "read_file", "locations" => [%{"path" => path}], "rawOutput" => said}},
        "completed"
      )
      when is_binary(path) and is_binary(said) do
    with [_, type] <- Regex.run(~r/\AShowing binary file of type (\S+)/, said),
         true <- type in @drawn do
      {:view_image, id, path, nil}
    else
      _ -> :pass
    end
  end

  def result(id, %{raw: %{"rawOutput" => %{"exit_code" => code}}} = tool, "completed")
      when is_integer(code) and code != 0,
      do: {:loopyard, Tools.user_result(id, Tools.output(tool), true)}

  def result(_, _, _), do: :pass
end
