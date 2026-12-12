defmodule LoopyardWeb.SparkTest do
  # Time runs left to right, as in every spark line: the oldest reading at
  # the left, now at the right, where a live one breathes.
  use ExUnit.Case, async: true

  import Phoenix.LiveViewTest

  alias LoopyardWeb.UI.Graph

  defp heights(html), do: Regex.scan(~r/max\([^,]+, ([\d.]+)%\)/, html, capture: :all_but_first)

  test "a spark draws its readings oldest first, now at the right" do
    html = render_component(&Graph.spark/1, bars: [0.1, 0.5, 0.9], live: true)
    assert heights(html) == [["10.0"], ["50.0"], ["90.0"]]
    # The breathing bar is the last one: now.
    bars = Regex.scan(~r/<span[^>]*style="height[^"]*"/, html) |> List.flatten()
    assert List.last(bars) =~ "activity-now"
    refute hd(bars) =~ "activity-now"
  end

  test "the stacked spark keeps the same order" do
    html =
      render_component(&Graph.stack_spark/1,
        series: [[1, 0, 0], [0, 0, 2]],
        names: ["A", "B"],
        label: "week"
      )

    a = :binary.match(html, ~s(title="A")) |> elem(0)
    b = :binary.match(html, ~s(title="B")) |> elem(0)
    assert a < b
  end
end
