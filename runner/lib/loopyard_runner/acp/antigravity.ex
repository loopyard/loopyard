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

  @parts [
    Harness.launch(Antigravity.Launch),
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
  ]

  # With a key in its environment it opens no session until told to use it.
  @harness Harness.compose(%{name: "Gemini"}, [Harness.sign_in("gemini-api-key") | @parts])

  # A Google sign-in in its folder is used by itself. Asked to sign in, it
  # would open a browser on this machine when that one no longer works.
  @google Harness.compose(%{name: "Gemini"}, @parts)

  @impl true
  def harness, do: @harness
  def google, do: @google
end
