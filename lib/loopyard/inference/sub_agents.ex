defmodule Loopyard.Inference.SubAgents do
  @moduledoc """
  The sub-agents of a conversation, as who started whom and when each
  worked. Read from the conversation's own items (`Loopyard.Inference.Tasks`
  keeps each one's state on the call that started it); nothing is stored for
  it.

  A `run` is one stretch of a sub-agent's work, light enough to send to a
  page for hundreds of them. A sub-agent sent on again later has the same id
  and another run.
  """

  # An agent sends sub-agents out in batches: ones it started within this of
  # each other, and no more than so many. Each batch is drawn on a clock of
  # its own; on one for the whole day, every bar is a dot.
  @together_ms 2 * 60_000
  @batch 12

  @doc "The run an item stands for, or nil for anything but a sub-agent."
  def run(%{task: %{agent: true, at: at} = task, id: "t:" <> tool} = item) when is_integer(at) do
    usage = task[:usage] || %{}
    going? = task[:status] in ["running", "pending"]

    %{
      tool: tool,
      id: task[:id] || tool,
      by: item[:parent],
      name: name(task),
      type: task[:type],
      status: task[:status],
      going: going?,
      at: at,
      ended: if(going?, do: nil, else: max(task[:ended] || at, at)),
      doing: if(going?, do: task[:doing]),
      tools: whole(usage["tool_uses"]),
      tokens: whole(usage["total_tokens"])
    }
  end

  def run(_item), do: nil

  defp whole(n) when is_integer(n) and n > 0, do: n
  defp whole(_), do: nil

  defp name(%{description: text}) when is_binary(text) and text != "",
    do: text |> String.split("\n") |> hd() |> String.slice(0, 120)

  defp name(_), do: "Sub-agent"

  @doc "The runs in a list of items, by the call that started each."
  def runs(items), do: for(item <- items, run = run(item), into: %{}, do: {run.tool, run})

  @doc "The runs with whatever changed items say of them; the same map when they say nothing."
  def changed(runs, items), do: Map.merge(runs, runs(items))

  @doc "Working ones first, longest running first, then the rest, last ended first: `n` of them, each sub-agent once."
  def top(runs, n) do
    runs
    |> Map.values()
    |> Enum.sort_by(&{!&1.going, if(&1.going, do: &1.at, else: -&1.ended)})
    |> Enum.uniq_by(& &1.id)
    |> Enum.take(n)
  end

  @doc "How many sub-agents there are, and how many of them are working."
  def counts(runs) do
    all = Map.values(runs)
    of = fn runs -> runs |> Enum.uniq_by(& &1.id) |> length() end
    %{all: of.(all), going: of.(Enum.filter(all, & &1.going))}
  end

  @doc """
  The batches sub-agents were sent out in, newest first. Each is `%{from:,
  to:, going:, most:, count:, rows:}`: `to` is `now` while one still works,
  `most` how many worked at once, and `rows` its sub-agents in the order they
  began, each under the one that started it (`depth`, and `under`, that one's
  place among the rows, or nil for the agent itself), with its `runs`.
  """
  def batches(runs, now) do
    runs
    |> Map.values()
    |> Enum.sort_by(&{&1.at, &1.tool})
    |> Enum.reduce({[], %{}, nil}, &batch/2)
    |> elem(0)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort(:desc)
    |> Enum.map(fn {_n, together} ->
      together = Enum.reverse(together)
      rows = rows(together)

      %{
        from: hd(together).at,
        to: together |> Enum.map(&(&1.ended || max(now, &1.at))) |> Enum.max(),
        going: Enum.count(together, & &1.going),
        most: most(together),
        count: length(rows),
        rows: rows
      }
    end)
  end

  # Which batch a run is of: its starter's, or, started by the agent itself,
  # the one before it while that is new and small.
  defp batch(run, {placed, whose, last}) do
    case {whose[run.by], last} do
      {n, _} when is_integer(n) ->
        {[{n, run} | placed], Map.put(whose, run.tool, n), last}

      {nil, {n, at, size}} when run.at - at <= @together_ms and size < @batch ->
        {[{n, run} | placed], Map.put(whose, run.tool, n), {n, run.at, size + 1}}

      _ ->
        n = if last, do: elem(last, 0) + 1, else: 0
        {[{n, run} | placed], Map.put(whose, run.tool, n), {n, run.at, 1}}
    end
  end

  @doc """
  The first `n` rows of the batches, and how many are left out. A row is
  always after the one it is under, so none is cut off from its starter.
  """
  def first(batches, n) do
    {kept, left} =
      Enum.flat_map_reduce(batches, n, fn
        _batch, 0 -> {[], 0}
        b, left -> {[%{b | rows: Enum.take(b.rows, left)}], max(left - b.count, 0)}
      end)

    all = Enum.sum_by(batches, & &1.count)
    {kept, max(all - (n - left), 0)}
  end

  # The most at once: a start counts one up, an end one down, and an end at
  # the same moment as a start goes first.
  defp most(runs) do
    runs
    |> Enum.flat_map(&[{&1.at, 1}, {&1.ended || :going, -1}])
    |> Enum.reject(fn {at, _} -> at == :going end)
    |> Enum.sort()
    |> Enum.scan(0, fn {_at, step}, n -> n + step end)
    |> Enum.max(fn -> 0 end)
    |> max(1)
  end

  defp rows(runs) do
    agents =
      runs
      |> Enum.group_by(& &1.id)
      |> Enum.map(fn {id, runs} -> %{id: id, by: hd(runs).by, runs: runs} end)
      |> Enum.sort_by(&{hd(&1.runs).at, &1.id})

    whose = for agent <- agents, run <- agent.runs, into: %{}, do: {run.tool, agent.id}

    under =
      Enum.group_by(agents, fn agent ->
        case whose[agent.by] do
          id when id != agent.id -> id
          _ -> nil
        end
      end)

    under |> walk(nil, nil, 0, []) |> Enum.reverse()
  end

  # Depth first, so a sub-agent's own come right after it. One is only ever
  # reached from whoever started it, and that one began first, so a ring
  # cannot be walked into.
  defp walk(under, id, place, depth, rows) do
    under
    |> Map.get(id, [])
    |> Enum.reduce(rows, fn agent, rows ->
      here = length(rows)
      row = agent |> Map.take([:id, :runs]) |> Map.merge(%{depth: depth, under: place})
      walk(under, agent.id, here, depth + 1, [row | rows])
    end)
  end
end
