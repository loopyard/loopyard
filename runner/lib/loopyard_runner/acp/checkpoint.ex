defmodule LoopyardRunner.Acp.Checkpoint do
  @moduledoc """
  A Codex fork must name the exact end of a completed parent turn.
  A plain resume would bring back the very messages a rewind removed.
  """
  def supported?(%{"agentCapabilities" => %{"sessionCapabilities" => %{"fork" => %{}}}}), do: true
  def supported?(_), do: false

  def cursor(%{"capabilities" => %{"fork" => %{}}, "cursorId" => "after:" <> turn = id})
      when byte_size(turn) > 0 and byte_size(turn) <= 256, do: id

  def cursor(_), do: nil

  def open(%{resume: id, fork_at: "after:" <> turn = cursor}, true)
      when is_binary(id) and turn != "",
      do: {"session/fork", %{"sessionId" => id, "cursorId" => cursor}}

  def open(%{fork_at: _}, _), do: :refused
  def open(%{resume: id}, _) when is_binary(id), do: {"session/resume", %{"sessionId" => id}}
  def open(_, _), do: {"session/new", %{}}
end
