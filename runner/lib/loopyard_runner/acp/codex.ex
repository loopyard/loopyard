defmodule LoopyardRunner.Acp.Codex do
  @moduledoc """
  OpenAI's Codex behind the bridge, through `codex-acp`. Recorded from
  2.16.0 (test/fixtures/acp/codex.jsonl).
  """
  @behaviour LoopyardRunner.Acp.Harness
  alias LoopyardRunner.Acp.{Codex, Harness}

  @harness Harness.compose(%{name: "Codex"}, [
             Harness.launch(Codex.Launch),
             Harness.steering(Codex.Steering),
             Harness.steps([Codex.Review, Codex.Images, Codex.McpTools]),
             Harness.questions(Codex.Questions),
             Harness.checkpoints(Codex.Checkpoint),
             Harness.limits(Codex.Limits)
           ])

  @impl true
  def harness, do: @harness
end
