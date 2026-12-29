defmodule LoopyardRunner.Acp.Antigravity do
  @moduledoc """
  Google's Antigravity CLI (`agy acp`), which runs Gemini, behind the bridge.
  Recorded from 1.6.5 against a stand-in for Gemini's API
  (test/fixtures/acp/antigravity.jsonl and antigravity/).

  Beside what every ACP agent does it keeps a list of steps, starts
  sub-agents, workflows, timers and commands that go on in the background,
  speaks when one of those ends, takes documents, and lets a message into a
  running turn. Each is a part of its own here.
  """
  @behaviour LoopyardRunner.Acp.Harness
  alias LoopyardRunner.Acp.{Antigravity, Harness}

  @harness Harness.compose(%{name: "Gemini"}, [
             Harness.launch(Antigravity.Launch),
             # It opens no session until told which sign-in to use, also
             # when the key is in its environment.
             Harness.sign_in("gemini-api-key"),
             Harness.opening(Antigravity.Opening),
             Harness.options(Antigravity.Options),
             Harness.steering(Antigravity.Takeover),
             Harness.steps([
               Antigravity.Unprompted,
               Antigravity.Plan,
               Antigravity.Background,
               Antigravity.Tools
             ]),
             Harness.questions(Antigravity.Questions),
             Harness.tokens(Antigravity.Tokens),
             Harness.failures(Antigravity.Failures),
             Harness.media(Antigravity.Media)
           ])

  @impl true
  def harness, do: @harness
end
