defmodule Loopyard.Claude.Messaging do
  @behaviour Loopyard.Inference.Messaging
  alias Loopyard.Agent
  def handoff?(%{"tool_name" => "SendMessage"}), do: true
  def handoff?(_), do: false

  @doc """
  What an agent's Claude session is called on its machine: the agent's name,
  so another agent finds it under the name the person knows (ListAgents),
  then its id in brackets. The id is what holds: it is this agent's alone on
  any Loopyard on the machine, and the same after a restart or a new name,
  so a message addressed to it reaches this agent and no other.
  """
  def session_name(%Agent{id: id, name: name}) when is_binary(name) and name != "",
    do: "#{name} (#{id})"

  def session_name(%Agent{id: id}), do: "(#{id})"

  @doc """
  The agent id in what a message was addressed to (`session_name/1`, with
  or without the `[ref]` Claude Code adds to tell two sessions apart), or
  nil when it is not addressed that way.
  """
  def addressed(to) when is_binary(to) do
    case Regex.run(~r/\(([a-z0-9]+)\)(?: \[[0-9a-f]+\])?\z/, to) do
      [_, id] -> id
      _ -> nil
    end
  end

  def addressed(_to), do: nil
end
