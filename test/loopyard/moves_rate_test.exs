defmodule Loopyard.MovesRateTest do
  use ExUnit.Case, async: true
  alias Loopyard.Moves.Rate

  # `{ms from now, bytes}`, the first first.
  defp rate(steps),
    do: steps |> Enum.reduce([], fn {at, n}, r -> Rate.at(r, at, n) end) |> Rate.per_second()

  test "a steady stream is what it is, from the second second on, in small pieces or large" do
    for every <- [250, 1_000, 2_000], secs <- [2, 9, 60, 300] do
      steps = for ms <- 0..(secs * 1_000)//every, do: {ms - 1_000_000, ms * 5_000}
      assert_in_delta rate(steps), 5_000_000, 50_000, "every #{every} ms, #{secs} s"
    end
  end

  test "it follows a change within ten seconds, and goes to nothing while nothing comes" do
    slow = for ms <- 0..20_000//250, do: {ms, ms * 1_000}
    fast = for ms <- 250..10_000//250, do: {20_000 + ms, 20_000_000 + ms * 8_000}
    assert_in_delta rate(slow ++ fast), 8_000_000, 300_000
    none = for ms <- 1_000..10_000//1_000, do: {20_000 + ms, 20_000_000}
    assert rate(slow ++ none) == 0
  end

  test "nothing is said of a first piece, and one that went down is counted from there" do
    assert rate([{0, 0}, {300, 9_000_000}]) == 0
    assert rate([{0, 90_000_000}, {2_000, 1_000_000}, {4_000, 3_000_000}]) == 1_000_000
  end
end
