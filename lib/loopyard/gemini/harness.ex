defmodule Loopyard.Gemini.Harness do
  @behaviour Loopyard.Inference.Harness
  alias Loopyard.Inference.{Commands, Delivery, Harness}
  alias Loopyard.Inference.IntegrationHealth.{Images, Tools}

  @impl true
  def registration do
    Harness.compose(
      %{
        kind: "gemini",
        credentials: Loopyard.Gemini.Credentials,
        sign_in: %{
          path: "/accounts/new/gemini",
          renew: "gemini",
          plan: "Google account",
          login_hint: nil,
          hint:
            "Sign in with Google again, or change the key. Your agents and account name stay the same."
        },
        wire: Loopyard.Inference.StreamJSON,
        name: "Gemini",
        cli: "Antigravity",
        icon: %{file: "gemini.svg", compact: false},
        maker: "Google",
        launch: Loopyard.Gemini,
        install: "gemini",
        checks: [Tools, Images]
      },
      [
        Harness.catalog(Loopyard.Gemini.Catalog),
        Harness.tasks(Loopyard.Gemini.Tasks),
        Harness.commands(Commands.Advertised),
        Harness.steering(Delivery.Acknowledged),
        Harness.questions(),
        Harness.agent_messages(),
        Harness.plans(Loopyard.Inference.Plans.Checklist),
        Harness.controls(Loopyard.Gemini.Controls),
        Harness.approvals(Loopyard.Inference.Approvals.Manual),
        Harness.usage(Loopyard.Gemini.Pricing),
        # What `agy` 1.6.5 lists for Neon. A session reports its own model's.
        Harness.effort([], %{
          :default_model => "gemini-4-neon",
          :fallback => ~w(low medium high),
          "gemini-4-neon" => ~w(low medium high xhigh),
          "gemini-4-hydrogen" => ~w(low medium high xhigh)
        })
      ]
    )
  end
end
