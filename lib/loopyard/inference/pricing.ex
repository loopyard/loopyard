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

defmodule Loopyard.Codex.Pricing do
  @moduledoc """
  OpenAI standard, short-context USD per million tokens, 2026-12-18.
  https://developers.openai.com/api/docs/pricing

  ACP aggregates multiple requests. The 272k threshold applies to one
  request, so a large turn cannot establish the long-context surcharge.
  ACP also omits service tier and cache retention. Do not guess a write rate.
  """
  @behaviour Loopyard.Inference.Pricing
  @rates %{
    "gpt-6.3-astra" => %{input: 8, cached: 0.40, output: 40},
    "gpt-6.2-sol" => %{input: 2, cached: 0.10, output: 10}
  }

  @impl true
  def estimate(model, usage) do
    with %{input: input, cached: cached, output: output} <- @rates[model],
         0 <- Map.get(usage, "cache_creation_input_tokens", 0),
         i when is_integer(i) and i >= 0 <- usage["input_tokens"],
         c when is_integer(c) and c >= 0 <- Map.get(usage, "cache_read_input_tokens", 0),
         o when is_integer(o) and o >= 0 <- usage["output_tokens"] do
      (i * input + c * cached + o * output) / 1_000_000
    else
      _ -> nil
    end
  end
end
