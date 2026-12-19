defmodule Loopyard.Claude.Harness do
  @behaviour Loopyard.Inference.Harness
  alias Loopyard.Inference.{Harness, Delivery}
  alias Loopyard.Inference.IntegrationHealth.{Tools}

  @models [
    %{value: "opus", title: "Opus 5.5", line: "Best for everyday, complex tasks"},
    %{value: "sonnet", title: "Sonnet 5.5", line: "Efficient for routine tasks"},
    %{
      value: "claude-fable-5-2[1m]",
      title: "Fable 5.2",
      line: "Most capable, for the hardest and longest tasks"
    },
    %{value: "haiku", title: "Haiku 5.5", line: "Fastest for quick answers"}
  ]

  @impl true
  def registration do
    Harness.compose(
      %{
        kind: "claude",
        credentials: Loopyard.Claude.Credentials,
        sign_in: %{
          path: "/accounts/new/claude",
          renew: Loopyard.SignIn,
          plan: "Claude Pro or Max plan",
          login_hint: "Note the email you used to sign in to Claude.",
          hint:
            "If Claude says your sign-in expired, sign in again. Your agents and account name stay the same."
        },
        wire: Loopyard.Claude.Wire,
        account: nil,
        name: "Claude",
        cli: "Claude Code",
        models: @models,
        maker: "Anthropic",
        launch: Loopyard.Claude,
        rewind: Loopyard.Inference.Rewind.Fork,
        checks: [Tools]
      },
      [
        %{messaging: Loopyard.Claude.Messaging},
        Harness.tasks(Loopyard.Claude.Tasks),
        Harness.questions(),
        Harness.agent_messages(),
        Harness.plans(Loopyard.Inference.Plans.Checklist),
        Harness.controls(Loopyard.Claude.Controls),
        Harness.commands(Loopyard.Claude.Commands),
        Harness.recovery(Loopyard.Claude.Recovery),
        Harness.approvals(Loopyard.Claude.Approvals),
        Harness.usage(:usd),
        Harness.effort(~w(low medium high xhigh max)),
        Harness.steering(Delivery.Stream)
      ]
    )
  end
end
