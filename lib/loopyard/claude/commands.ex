defmodule Loopyard.Claude.Commands do
  @behaviour Loopyard.Inference.Commands
  @impl true
  def catalog(%{
        "type" => "control_response",
        "response" => %{"subtype" => "success", "response" => %{"commands" => commands}}
      })
      when is_list(commands) do
    for %{"name" => _} = cmd <- commands,
        do: Map.put(cmd, "hint", cmd["argumentHint"])
  end

  # Some stream-json releases only list names at the start of a turn.
  def catalog(%{"type" => "system", "subtype" => "init", "slash_commands" => commands} = m)
      when is_list(commands) do
    skills = if is_list(m["skills"]), do: m["skills"], else: []
    {:names, for(name <- commands ++ skills, is_binary(name), do: %{"name" => name})}
  end

  def catalog(_), do: :skip
end
