defmodule Loopyard.Claude.Harness do
  @behaviour Loopyard.Inference.Harness
  alias Loopyard.Inference.{Harness, Delivery}
  alias Loopyard.Inference.IntegrationHealth.{Tools}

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
        name: "Claude",
        cli: "Claude Code",
        icon: %{file: "claude.svg", compact: true},
        maker: "Anthropic",
        launch: Loopyard.Claude,
        # The runner's tool that installs and updates its CLI on a machine.
        install: "claude",
        rewind: Loopyard.Inference.Rewind.Fork,
        checks: [Tools]
      },
      [
        Harness.catalog(Loopyard.Claude.Catalog),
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
