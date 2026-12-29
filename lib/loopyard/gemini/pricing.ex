defmodule Loopyard.Gemini.Pricing do
  @moduledoc """
  Google's standard paid USD per million tokens, 2026-12-29.
  https://aistudio.google.com/docs/pricing

  Thinking is billed as output, and counted there. Models whose price turns
  on the size of a request or the day are left without an estimate.
  """
  @behaviour Loopyard.Inference.Pricing
  @rates %{
    "gemini-4-carbon" => %{input: 4, cached: 0.20, output: 20},
    "gemini-4-neon" => %{input: 3, cached: 0.15, output: 15},
    "gemini-4-hydrogen" => %{input: 1.5, cached: 0.075, output: 7.5}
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
