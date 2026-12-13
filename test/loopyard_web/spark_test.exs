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

  describe "a timeline" do
    defp timeline(bars, more \\ []) do
      render_component(
        &Graph.timeline/1,
        [
          bars: Enum.with_index(bars, &%{h: &1, title: "bar #{&2}"}),
          peak: "$9.00",
          from: "7 days ago",
          every: 4,
          label: "Spent over the last 7 days"
        ] ++ more
      )
    end

    test "draws a bar for each reading that went somewhere, the rest the hairline alone" do
      html = timeline([0, 0.25, 0, 1, 0, 0, 0, 0])
      assert length(Regex.scan(~r/title="bar \d"/, html)) == 8
      assert length(Regex.scan(~r/height: max\(2px/, html)) == 2
      assert html =~ "height: max(2px, 25.0%)"
      assert html =~ "height: max(2px, 100.0%)"
    end

    test "writes the tallest's figure over it, kept inside the chart" do
      # In the left half: from its left edge.
      left = timeline([0, 1, 0, 0, 0, 0, 0, 0])

      assert left =~
               ~r/justify-start[^>]*padding-left: calc\(\(100% \+ 2px\) \* 0.125\)[^>]*>\s*\$9.00/

      # In the right half: to its right edge.
      right = timeline([0, 0, 0, 0, 0, 0, 1, 0])

      assert right =~
               ~r/justify-end[^>]*padding-right: calc\(\(100% \+ 2px\) \* 0.125\)[^>]*>\s*\$9.00/
    end

    test "a stretch of nothing has no figure and no bars" do
      html = timeline([0, 0, 0, 0])
      refute html =~ "$9.00"
      refute html =~ "height:"
    end

    test "says when it starts and that it ends now, with a tick between days" do
      html = timeline(List.duplicate(0.5, 12))
      assert html =~ ~r/<span>7 days ago<\/span><span>Now<\/span>/
      # Ticks a day apart, counted back from now: after the 8th and the 4th bar.
      assert length(Regex.scan(~r/left: calc/, html)) == 2
      assert html =~ ~s(aria-label="Spent over the last 7 days")
    end
  end
end
