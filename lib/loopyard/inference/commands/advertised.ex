defmodule Loopyard.Inference.Commands.Advertised do
  @moduledoc "Commands an agent behind the ACP bridge lists for its session."
  @behaviour Loopyard.Inference.Commands
  @impl true
  def catalog(%{"type" => "system", "subtype" => "available_commands", "commands" => commands})
      when is_list(commands), do: commands

  def catalog(_), do: :skip
end
