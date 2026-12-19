defmodule Loopyard.Inference.Providers do
  @moduledoc """
  Registration for launchers and their optional session integrations.
  The original Claude accounts have a nil kind on disk.
  """

  alias Loopyard.Inference.IntegrationHealth.{Images, Tools}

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

  # The same for a Codex account, before Codex has listed its own.
  @codex_models [
    %{value: "gpt-6.3-astra", title: "GPT-6.3 Astra", line: "Most capable, for complex work"},
    %{value: "gpt-6.2-sol", title: "GPT-6.2 Sol", line: "Fast, for everyday coding"}
  ]

  @providers [
    %{
      kind: "claude",
      credentials: Loopyard.Claude.Credentials,
      pricing: :usd,
      sign_in: %{
        path: "/accounts/new/claude",
        renew: Loopyard.SignIn,
        plan: "Claude Pro or Max plan",
        login_hint: "Note the email you used to sign in to Claude.",
        hint:
          "If Claude says your sign-in expired, sign in again. Your agents and account name stay the same."
      },
      approvals: Loopyard.Claude.Approvals,
      tasks: Loopyard.Claude.Tasks,
      wire: Loopyard.Claude.Wire,
      account: nil,
      name: "Claude",
      cli: "Claude Code",
      models: @models,
      initial_efforts: ~w(low medium high xhigh max),
      maker: "Anthropic",
      launch: Loopyard.Claude,
      rewind: :fork,
      checks: [Tools],
      features: [:tasks, :background, :questions, :steer, :usage, :effort]
    },
    %{
      kind: "codex",
      credentials: Loopyard.Codex.Credentials,
      pricing: Loopyard.Codex.Pricing,
      sign_in: %{
        path: "/accounts/new/codex",
        renew: "codex",
        plan: "ChatGPT plan or API key",
        login_hint: nil,
        hint:
          "Codex refreshes your ChatGPT sign-in automatically. If OpenAI ends it, sign in again. Your agents and account name stay the same."
      },
      approvals: Loopyard.Inference.Approvals.Manual,
      tasks: Loopyard.Codex.Tasks,
      wire: Loopyard.Inference.StreamJSON,
      account: "codex",
      name: "Codex",
      cli: "Codex",
      models: @codex_models,
      initial_efforts: [],
      maker: "OpenAI",
      launch: Loopyard.Codex,
      rewind: :rebuild,
      checks: [Tools, Images],
      approval_deadline: LoopyardRunner.Acp.CodexApprovals,
      steering: :acknowledged,
      features: [:tasks, :cancel_task, :questions, :usage, :effort, :steer]
    }
  ]
  @providers @providers ++
               Enum.map(
                 Application.compile_env(:loopyard, :provider_modules, []),
                 & &1.registration()
               )
  def inline_sign_in(account) do
    case for_account(account).sign_in do
      %{renew: module} when is_atom(module) -> module
      _ -> nil
    end
  end

  def interactive, do: Enum.filter(@providers, & &1.sign_in)

  # Older records have only the human label. Never apply Claude policy
  # to a new, unknown provider while reading its history.
  def recorded(%{"provider" => kind}), do: recorded_kind(kind)

  def recorded(%{"harness" => name}) when is_binary(name),
    do: Enum.find_value(@providers, :unknown, fn p -> if p.name == name, do: p.kind end)

  def recorded(_), do: "claude"

  defp recorded_kind(kind), do: if(kind in kinds(), do: kind, else: :unknown)

  def for_account(account), do: fetch(kind(account))
  def all, do: @providers
  def kinds, do: Enum.map(@providers, & &1.kind)
  def choices, do: Enum.map(interactive(), &{&1.account, &1.name, &1.maker})
  def kind(%{kind: kind}) when is_binary(kind), do: kind
  def kind(_), do: "claude"

  def fetch(:unknown),
    do: %{approvals: Loopyard.Inference.Approvals.Manual, tasks: Loopyard.Inference.Tasks.None}

  for provider <- @providers do
    def fetch(unquote(provider.kind)), do: unquote(Macro.escape(provider))
  end
end
