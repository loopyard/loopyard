defmodule Loopyard.Codex.Harness do
  @behaviour Loopyard.Inference.Harness
  alias Loopyard.Inference.{Harness, Delivery}
  alias Loopyard.Inference.IntegrationHealth.{Tools, Images}

  @codex_models [
    %{value: "gpt-6.3-astra", title: "GPT-6.3 Astra", line: "Most capable, for complex work"},
    %{value: "gpt-6.2-sol", title: "GPT-6.2 Sol", line: "Fast, for everyday coding"}
  ]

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
            "Codex refreshes your ChatGPT sign-in automatically. If OpenAI ends it, sign in again. Your agents and account name stay the same."
        },
        wire: Loopyard.Inference.StreamJSON,
        account: "codex",
        name: "Codex",
        cli: "Codex",
        models: @codex_models,
        maker: "OpenAI",
        launch: Loopyard.Codex,
        launch_efforts: ~w(low medium high xhigh),
        rewind: Loopyard.Codex.Rewind,
        checks: [Tools, Images],
        approval_deadline: LoopyardRunner.Acp.CodexApprovals
      },
      [
        Harness.tasks(Loopyard.Codex.Tasks),
        Harness.questions(),
        Harness.approvals(Loopyard.Inference.Approvals.Manual),
        Harness.usage(Loopyard.Codex.Pricing),
        Harness.effort([]),
        Harness.steering(Delivery.Acknowledged)
      ]
    )
  end
end
