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
      account: nil,
      name: "Claude",
      cli: "Claude Code",
      models: @models,
      maker: "Anthropic",
      launch: Loopyard.Claude,
      rewind: :fork,
      checks: [Tools],
      features: [:tasks, :background, :questions, :steer, :usage, :effort]
    },
    %{
      kind: "codex",
      account: "codex",
      name: "Codex",
      cli: "Codex",
      models: @codex_models,
      maker: "OpenAI",
      launch: Loopyard.Codex,
      rewind: :rebuild,
      checks: [Tools, Images],
      features: [:tasks, :cancel_task, :questions, :usage, :effort]
    }
  ]
  def for_account(account), do: fetch(kind(account))
  def kinds, do: Enum.map(@providers, & &1.kind)
  def choices, do: Enum.map(@providers, &{&1.account, &1.name, &1.maker})
  def kind(%{kind: kind}) when is_binary(kind), do: kind
  def kind(_), do: "claude"

  for provider <- @providers do
    def fetch(unquote(provider.kind)), do: unquote(Macro.escape(provider))
  end
end
