defmodule Loopyard.Inference.Approvals do
  @moduledoc """
  Provider policy decides who must answer. The common log owns the card,
  request identity and response. Replay never sends an automatic response.
  """
  alias Loopyard.Inference.{Protocol, Providers}
  @callback route(map()) :: :person | :internal | :automatic

  def read(r, rid, request) do
    policy = Providers.fetch(r.provider).approvals

    case policy.route(request) do
      :person ->
        asked(r, rid, request)

      :internal ->
        {r, [{:auto_answer, rid, request["input"] || %{}}]}

      :automatic ->
        {r, ops} = asked(r, rid, request)
        {r, ops ++ [{:auto_answer, rid, request["input"] || %{}}]}
    end
  end

  def reply(request_id, item, answer) do
    case {item, answer} do
      {%{status: :open, kind: :permission, input: input} = item, :allow} ->
        # A hand-off the person sent elsewhere goes there.
        Protocol.allow(
          request_id,
          if(item[:to], do: Map.put(input, "to", item[:to]), else: input)
        )

      {%{status: :open, kind: :question, input: input}, {:answers, %{} = answers}} ->
        Protocol.allow(request_id, Map.put(input, "answers", answers))

      {%{status: :open}, :deny} ->
        Protocol.deny(request_id, "The person declined this.")

      _ ->
        nil
    end
  end

  defp asked(r, rid, request) do
    input = request["input"] || %{}

    item =
      case request["tool_name"] do
        "AskUserQuestion" ->
          %{
            id: "ask:" <> rid,
            kind: :question,
            request_id: rid,
            input: input,
            questions: List.wrap(input["questions"]),
            status: :open,
            answers: %{}
          }

        name ->
          %{
            id: "ask:" <> rid,
            kind: :permission,
            request_id: rid,
            tool: name,
            input: input,
            description: request["description"],
            # Claude Code's own word on why it asks, when it gives one (its
            # safety check on an rm it cannot read, a hook): asked even in
            # bypass mode, so the person is told what tripped it.
            reason: request["decision_reason"],
            status: :open
          }
      end

    parent = request["parent_tool_use_id"]

    task =
      if parent,
        do: Enum.find_value(r.open, fn {_, task} -> task.tool == parent && task.description end)

    item = Map.merge(item, %{parent: parent, harness: r.harness || "The agent", task_name: task})
    {%{r | asks: MapSet.put(r.asks, rid)}, [{:put, item}, {:ask, rid}]}
  end
end

defmodule Loopyard.Inference.Approvals.Manual do
  @behaviour Loopyard.Inference.Approvals
  @impl true
  def route(_), do: :person
end

defmodule Loopyard.Claude.Approvals do
  @behaviour Loopyard.Inference.Approvals
  @impl true
  def route(%{"tool_name" => "AskUserQuestion"}), do: :person

  def route(%{"tool_name" => "SendMessage", "input" => %{"recipient_kind" => kind}})
      when kind in ["agent", "main"], do: :internal

  def route(%{"tool_name" => "SendMessage"}), do: :person
  def route(%{"decision_reason_type" => "safetyCheck"}), do: :automatic
  def route(_), do: :person
end
