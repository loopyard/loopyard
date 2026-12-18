defmodule Loopyard.Inference.PricingTest do
  use ExUnit.Case, async: true
  alias Loopyard.Inference.{Pricing, Reader}
  alias LoopyardWeb.UI.Words

  @usage %{
    "input_tokens" => 100_000,
    "cache_read_input_tokens" => 500_000,
    "output_tokens" => 10_000
  }

  test "aggregate turns are priced per category at standard rates even over the request threshold" do
    assert Pricing.estimate("codex", "gpt-6.3-astra", @usage) == 1.4
    assert Pricing.estimate("codex", "gpt-6.2-sol", @usage) == 0.35

    assert Pricing.estimate("codex", "gpt-6.2-sol", %{"input_tokens" => 1, "output_tokens" => 0}) ==
             0.000002
  end

  test "unrecognized, incomplete or ambiguous usage is never quoted as free" do
    for {kind, model, usage} <- [
          {"codex", "future", @usage},
          {"claude", "gpt-6.3-astra", @usage},
          {:unknown, "gpt-6.3-astra", @usage},
          {"codex", "gpt-6.3-astra", %{}},
          {"codex", "gpt-6.3-astra", Map.put(@usage, "cache_creation_input_tokens", 1)}
        ] do
      assert is_nil(Pricing.estimate(kind, model, usage))
    end

    assert Words.spent_text(%{spent: %{day: 0, tokens_day: 20, unpriced_day: 20}}, :day) ==
             "20 tokens"
  end

  test "an older ACP result can be priced without overriding explicit providers" do
    for {start, expected} <- [
          {%{}, :estimated},
          {%{"provider" => "claude"}, :unknown},
          {%{"provider" => "future"}, :unknown}
        ] do
      entries = [
        Map.merge(start, %{"k" => "note", "e" => "starting"}),
        %{
          "k" => "out",
          "m" => %{"type" => "system", "subtype" => "init", "model" => "gpt-6.3-astra"}
        },
        %{
          "k" => "out",
          "m" => %{"type" => "result", "uuid" => "acp-result-session-1", "usage" => @usage}
        }
      ]

      r = Enum.reduce(entries, %Reader{}, fn e, r -> elem(Reader.read(r, e), 0) end)
      assert [%{price: ^expected}] = r.spent
    end
  end

  test "replay keeps each model's estimate and clears it on restart" do
    init = fn model ->
      %{"k" => "out", "m" => %{"type" => "system", "subtype" => "init", "model" => model}}
    end

    result = %{"k" => "out", "m" => %{"type" => "result", "usage" => @usage}}
    start = %{"k" => "note", "e" => "starting", "provider" => "codex"}

    r =
      Enum.reduce(
        [start, init.("gpt-6.3-astra"), result, init.("gpt-6.2-sol"), result, start, result],
        %Reader{},
        fn e, r -> elem(Reader.read(r, e), 0) end
      )

    assert [%{price: :unknown}, %{usd: 0.35}, %{usd: 1.4}] = r.spent
    totals = Pricing.totals(r.spent)
    assert totals.tokens == 1_830_000
    assert Words.api_cost(totals.usd, totals.unpriced, totals.tokens) == "≈$1.75 (partial)"
  end
end
