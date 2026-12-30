defmodule Loopyard.Codex.Harness do
  @behaviour Loopyard.Inference.Harness
  alias Loopyard.Inference.{Harness, Delivery}
  alias Loopyard.Inference.IntegrationHealth.{Tools, Images}

  @impl true
  def registration do
    Harness.compose(
      %{
        kind: "codex",
        credentials: Loopyard.Codex.Credentials,
        sign_in: %{
          path: "/accounts/new/codex",
          renew: "codex",
          plan: "ChatGPT plan or API key",
          login_hint: nil,
          hint:
            "Loopyard renews your ChatGPT sign-in and gives every machine the same one. If OpenAI ends it, sign in again. Your agents and account name stay the same."
        },
        wire: Loopyard.Inference.StreamJSON,
        name: "Codex",
        cli: "Codex",
        icon: %{file: "openai.svg", compact: false},
        maker: "OpenAI",
        launch: Loopyard.Codex,
        # The runner's tool that installs and updates its CLI on a machine.
        install: "codex",
        rewind: Loopyard.Codex.Rewind,
        checks: [Tools, Images],
        approval_deadline: LoopyardRunner.Acp.CodexApprovals
      },
      [
        Harness.catalog(Loopyard.Codex.Catalog),
        Harness.tasks(Loopyard.Codex.Tasks),
        Harness.questions(),
        Harness.agent_messages(),
        Harness.plans(Loopyard.Inference.Plans.Checklist),
        Harness.controls(Loopyard.Codex.Controls),
        Harness.commands(Loopyard.Inference.Commands.Advertised),
        Harness.recovery(Loopyard.Codex.Recovery),
        Harness.approvals(Loopyard.Inference.Approvals.Manual),
        Harness.usage(Loopyard.Codex.Pricing),
        # The default Astra session in runner/test/fixtures/acp/codex.jsonl.
        # Other models must report their own extended levels.
        Harness.effort([], %{
          :default_model => "gpt-6.3-astra",
          :fallback => ~w(low medium high xhigh),
          "gpt-6.3-astra" => ~w(low medium high xhigh max ultra persistent)
        }),
        Harness.steering(Delivery.Acknowledged)
      ]
    )
  end
end
