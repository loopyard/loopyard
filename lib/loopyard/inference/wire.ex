defmodule Loopyard.Inference.Wire do
  @moduledoc "Translate one runner line to or from the durable conversation envelope."
  @callback decode(binary()) :: {:ok, map()} | {:error, term()}
  @callback encode(map()) :: binary()
  @type operation ::
          :interrupt
          | :settings
          | :context
          | {:model, binary() | nil}
          | {:effort, binary() | nil}
          | {:cancel_task, binary()}
  @callback request(operation()) :: {binary(), map()}
  @callback initialize() :: {binary(), map()}
end

defmodule Loopyard.Inference.StreamJSON do
  @moduledoc "The line format shared by the ACP bridge and Claude Code."
  @behaviour Loopyard.Inference.Wire
  @impl true
  def decode(line), do: Jason.decode(line)
  @impl true
  def encode(message), do: Jason.encode!(message)
  @impl true
  def initialize, do: Loopyard.Inference.Protocol.request("initialize")

  alias Loopyard.Inference.Protocol
  @impl true
  def request(:interrupt), do: Protocol.request("interrupt")
  def request(:settings), do: Protocol.request("get_settings")
  def request(:context), do: Protocol.request("get_context_usage")
  def request({:model, model}), do: Protocol.request("set_model", %{"model" => model})

  def request({:effort, effort}),
    do: Protocol.request("apply_flag_settings", %{"settings" => %{"effortLevel" => effort}})

  def request({:cancel_task, id}), do: Protocol.request("stop_task", %{"task_id" => id})

  # Compatibility with saved stream-json from before ACP support.
  def version(m), do: m["claude_code_version"] || m["agent_version"]

  # Codex reports MCP calls as execute steps with the title in both fields.
  # Normalize on replay too, without reclassifying a shell command with a title.
  def tool_display(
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

  def tool_display(_, name, input), do: {name, input}
end

defmodule Loopyard.Claude.Wire do
  @behaviour Loopyard.Inference.Wire
  alias Loopyard.Inference.{Protocol, StreamJSON}
  @impl true
  defdelegate decode(line), to: StreamJSON
  @impl true
  defdelegate encode(message), to: StreamJSON
  @impl true
  def initialize, do: Protocol.request("initialize", %{"hooks" => nil})
  @impl true
  defdelegate request(operation), to: StreamJSON
end
