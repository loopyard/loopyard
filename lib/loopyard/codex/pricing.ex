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
