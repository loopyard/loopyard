defmodule Loopyard.Inference.Pricing do
  @moduledoc """
  Optional API-equivalent pricing for providers without reported dollar totals.
  Providers quote a turn using its recorded model, never the agent's current one.
  Missing prices stay distinguishable from free turns when accounts are combined.
  """
  alias Loopyard.Inference.Providers

  @callback estimate(String.t() | nil, map()) :: number() | nil

  # Before provider registration, Codex was the only ACP bridge. Restrict
  # this fallback to unlabeled starts and known models, for pricing alone.
  def provider(%{legacy_usage: true}, %{"uuid" => "acp-result-" <> _}), do: "codex"
  def provider(reader, _), do: reader.provider

  def estimate(provider, model, usage) do
    case Providers.fetch(provider)[:pricing] do
      mode when mode in [nil, :usd, :tokens] -> nil
      module -> module.estimate(model, usage)
    end
  end

  def totals(turns) do
    Enum.reduce(turns, %{usd: 0, tokens: 0, unpriced: 0}, fn t, acc ->
      missing = if t[:price] in [:unknown, :pending], do: t.tokens, else: 0
      %{usd: acc.usd + t.usd, tokens: acc.tokens + t.tokens, unpriced: acc.unpriced + missing}
    end)
  end
end
