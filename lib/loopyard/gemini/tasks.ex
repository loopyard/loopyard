defmodule Loopyard.Gemini.Tasks do
  @moduledoc """
  Gemini's sub-agents, workflows, timers and background commands, as the
  runner's bridge tells them (`LoopyardRunner.Acp.Antigravity.Background`).
  The Antigravity CLI has no way to stop one of them: Stop ends the turn and
  all of them with it.
  """
  @behaviour Loopyard.Inference.Tasks
  alias Loopyard.Inference.Tasks

  def controls, do: []
  def read(r, m), do: Tasks.lifecycle(r, m)
  def writes_to(_, _, _), do: []
  def related?(_, _), do: false
  def cancel(_), do: :unsupported
end
