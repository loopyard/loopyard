defmodule Loopyard.Inference.Plans do
  @moduledoc """
  A plan has one position per task and turn. A rejected edit does not
  replace the last accepted checklist. Keep its error as a normal tool step.
  """
  @callback steps(binary(), map()) :: [{binary(), binary()}] | nil

  def start(r, tool, item, adapter) do
    steps = adapter[:plans] && adapter.plans.steps(item.name, item.input)

    if is_list(steps) do
      {%{r | plan_calls: Map.put(r.plan_calls, tool, {item, steps})}, []}
    else
      r = if is_nil(item.parent), do: %{r | running: Map.put(r.running, tool, item.name)}, else: r
      {r, [{:put, item}]}
    end
  end

  def finish(r, tool, fields) do
    case Map.pop(r.plan_calls, tool) do
      {nil, _} ->
        {%{r | running: Map.delete(r.running, tool)}, [{:patch, "t:" <> tool, fields}]}

      {{item, steps}, calls} when fields.status == :ok ->
        id = r.plans[item.parent] || "p:#{r.incarnation}:#{tool}"

        card = %{
          kind: :plan,
          id: id,
          steps: steps,
          parent: item.parent,
          child: item.child,
          folded: steps == []
        }

        {%{r | plans: Map.put(r.plans, item.parent, id), plan_calls: calls}, [{:put, card}]}

      {{item, _}, calls} ->
        {%{r | plan_calls: calls}, [{:put, Map.merge(item, fields)}]}
    end
  end
end

defmodule Loopyard.Inference.Plans.Checklist do
  @behaviour Loopyard.Inference.Plans
  @impl true
  def steps("TodoWrite", %{"todos" => entries}), do: normalize(entries, "content")

  def steps(name, %{"plan" => entries}) when name in ["update_plan", "UpdatePlan"],
    do: normalize(entries, "step")

  def steps(_, _), do: nil

  defp normalize(entries, key) when is_list(entries) do
    rows =
      for %{^key => text} = entry <- entries, is_binary(text), text != "" do
        status =
          if entry["status"] in ["in_progress", "completed"], do: entry["status"], else: "pending"

        {text, status}
      end

    if length(rows) == length(entries), do: rows
  end

  defp normalize(_, _), do: nil
end
