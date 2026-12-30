defmodule Loopyard.SubAgentsTest do
  use ExUnit.Case, async: true

  alias Loopyard.Inference.SubAgents

  @min 60_000

  # A call that started a sub-agent, as the conversation keeps it; times in minutes.
  defp item(tool, at, ended, extra \\ []) do
    task = %{
      id: extra[:id] || "task-" <> tool,
      agent: Keyword.get(extra, :agent, true),
      description: extra[:name] || tool,
      type: "Explore",
      status: extra[:status] || if(ended, do: "completed", else: "running"),
      at: at * @min,
      ended: ended && ended * @min,
      doing: extra[:doing],
      usage: extra[:usage]
    }

    %{id: "t:" <> tool, kind: :tool, parent: extra[:by], task: task}
  end

  defp shape(%{rows: rows}), do: Enum.map(rows, &{hd(&1.runs).tool, &1.depth, &1.under})

  test "only sub-agents are runs; a background command and plain words are not" do
    runs =
      SubAgents.runs([
        item("a", 0, 3, usage: %{"tool_uses" => 4, "total_tokens" => 900}),
        item("cmd", 0, nil, agent: false),
        %{id: "m:1", kind: :text, text: "hello"},
        %{id: "t:read", kind: :tool, task: nil}
      ])

    assert Map.keys(runs) == ["a"]
    assert %{tools: 4, tokens: 900, going: false, ended: 180_000} = runs["a"]
  end

  test "each comes under the one that started it, right after it" do
    runs =
      SubAgents.runs([
        item("a", 0, 9),
        item("b", 1, 8),
        item("a1", 2, 5, by: "a"),
        item("a2", 3, 6, by: "a"),
        item("a1x", 4, 5, by: "a1")
      ])

    assert [batch] = SubAgents.batches(runs, 10 * @min)

    assert shape(batch) == [
             {"a", 0, nil},
             {"a1", 1, 0},
             {"a1x", 2, 1},
             {"a2", 1, 0},
             {"b", 0, nil}
           ]

    # A few of them: none without the one it is under, and the rest counted.
    assert {[%{rows: [_, _, _], count: 5}], 2} = SubAgents.first([batch], 3)
    assert {[_, %{rows: [_]}], 4} = SubAgents.first([batch, batch], 6)
    assert {[_, _], 0} = SubAgents.first([batch, batch], 40)

    assert batch.most == 5
    assert batch.to == 9 * @min
  end

  test "each batch sent out is drawn apart, the newest first; one still going lasts until now" do
    runs =
      SubAgents.runs([
        item("on", 60, nil),
        item("new", 61, 62),
        item("old", 0, 2),
        # Started by one of a batch long after it: still of that batch.
        item("of", 90, 95, by: "on"),
        # While "on" goes on, the agent sends out another.
        item("next", 80, 81)
      ])

    assert [next, now, before] = SubAgents.batches(runs, 200 * @min)
    assert %{going: 0, count: 1, rows: [%{runs: [%{tool: "next"}]}]} = next
    assert %{from: from, to: to, going: 1, most: 2, count: 3} = now
    assert {from, to} == {60 * @min, 200 * @min}
    assert shape(now) == [{"on", 0, nil}, {"of", 1, 0}, {"new", 0, nil}]
    assert %{going: 0, most: 1} = before
  end

  test "a steady stream of them is cut into batches" do
    runs = SubAgents.runs(for n <- 1..30, do: item("a#{n}", n, n + 1))
    assert [%{count: 6}, %{count: 12}, %{count: 12}] = SubAgents.batches(runs, 99 * @min)
  end

  test "one after another is not two at once" do
    runs = SubAgents.runs([item("a", 0, 2), item("b", 2, 4)])
    assert [%{most: 1}] = SubAgents.batches(runs, 9 * @min)
  end

  test "a sub-agent sent on again is one row of two runs, and counted once" do
    runs = SubAgents.runs([item("a", 0, 2, id: "same"), item("again", 2, 6, id: "same")])
    assert [%{rows: [%{runs: [%{tool: "a"}, %{tool: "again"}]}]}] = SubAgents.batches(runs, 9)
    assert SubAgents.counts(runs) == %{all: 1, going: 0}
    assert [%{tool: "again"}] = SubAgents.top(runs, 3)
  end

  test "one whose starter is not known hangs from the agent, and none is lost" do
    runs = SubAgents.runs([item("b", 100, 101, by: "gone"), item("self", 100, 101, by: "self")])
    assert [batch] = SubAgents.batches(runs, 200 * @min)
    assert shape(batch) == [{"b", 0, nil}, {"self", 0, nil}]
  end

  test "the working ones come first, longest first, then the last to finish" do
    runs =
      SubAgents.runs([
        item("done", 0, 2),
        item("later", 0, 5),
        item("on2", 4, nil),
        item("on1", 3, nil)
      ])

    assert Enum.map(SubAgents.top(runs, 3), & &1.tool) == ["on1", "on2", "later"]
    assert SubAgents.counts(runs) == %{all: 4, going: 2}
  end

  test "hundreds of them are laid out at once" do
    runs =
      SubAgents.runs(
        for n <- 1..2_000, do: item("a#{n}", n, n + 3, by: rem(n, 5) > 0 && "a#{n - 1}")
      )

    {took, batches} = :timer.tc(fn -> SubAgents.batches(runs, 9_000 * @min) end)
    assert Enum.sum_by(batches, & &1.count) == 2_000
    assert took < 1_000_000
  end
end
