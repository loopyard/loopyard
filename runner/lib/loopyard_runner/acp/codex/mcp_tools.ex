defmodule LoopyardRunner.Acp.Codex.McpTools do
  @moduledoc "A permission for a tool of an MCP server says the server and the tool."
  use LoopyardRunner.Acp.Steps

  @impl true
  def ask(%{"rawInput" => %{"server" => server, "tool" => tool} = raw} = call, meta)
      when is_binary(server) and is_binary(tool) do
    if match?(%{"is_mcp_tool_approval" => true}, meta) or
         match?(%{"_meta" => %{"is_mcp_tool_call" => true}}, call) do
      # Keep the arguments inside the permission. A field named "command"
      # here is a tool parameter, not a shell invocation.
      {"#{server}: #{tool}", %{"arguments" => raw["arguments"]}, nil}
    else
      :pass
    end
  end

  def ask(%{"rawInput" => %{"serverName" => server} = raw}, %{"is_mcp_tool_approval" => true})
      when is_binary(server),
      do: {server, Map.take(raw, ["description"]), nil}

  def ask(_, _), do: :pass
end
