defmodule LoopyardRunner.Acp.Codex.Checkpoint do
  @moduledoc "A Codex fork must name the exact end of a completed parent turn."
  @behaviour LoopyardRunner.Acp.Checkpoint

  @impl true
  def supported?(%{"agentCapabilities" => %{"sessionCapabilities" => %{"fork" => %{}}}}), do: true
  def supported?(_), do: false

  @impl true
  def cursor(%{"capabilities" => %{"fork" => %{}}, "cursorId" => "after:" <> turn = id})
      when byte_size(turn) > 0 and byte_size(turn) <= 256,
      do: id

  def cursor(_), do: nil

  @impl true
  def fork(%{resume: id, fork_at: "after:" <> turn = cursor}) when is_binary(id) and turn != "",
    do: {"session/fork", %{"sessionId" => id, "cursorId" => cursor}}

  def fork(_), do: :refused
end
