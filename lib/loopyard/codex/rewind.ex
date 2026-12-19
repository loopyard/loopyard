defmodule Loopyard.Codex.Rewind do
  @behaviour Loopyard.Inference.Rewind
  alias Loopyard.Inference.Rewind

  # A steer inside a turn has no separate checkpoint.
  def before_message(%{turn_open: true}), do: nil
  def before_message(reader), do: reader.last_uuid

  def restore(agent, %{at: "after:" <> turn} = checkpoint) when turn != "",
    do: Rewind.Fork.restore(agent, checkpoint)

  def restore(agent, checkpoint), do: Rewind.Rebuild.restore(agent, checkpoint)
end
