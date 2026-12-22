defmodule Loopyard.Inference.Approvals do
  @moduledoc """
  Provider policy decides who must answer. The common log owns the card,
  request identity and response. Replay never sends an automatic response.
  """
  alias Loopyard.Inference.{Protocol, Providers}
  @callback route(map(), map()) :: :person | :internal | :automatic

  def read(r, rid, request) do
    policy = Providers.fetch(r.provider).approvals

    case policy.route(request, r.capabilities) do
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
          if(item[:messaging] && item[:to], do: Map.put(input, "to", item[:to]), else: input)
        )

      {%{status: :open, kind: :question, input: input}, {:answers, %{} = answers}} ->
        Loopyard.Inference.Questions.reply(request_id, input, answers)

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
          Loopyard.Inference.Questions.item(rid, input)

        name ->
          %{
            id: "ask:" <> rid,
            kind: :permission,
            messaging: Loopyard.Inference.Messaging.for_request(r.provider, request),
            request_id: rid,
            tool: name,
            input: input,
            description: request["description"],
            # Claude Code's own word on why it asks, when it gives one (its
            # safety check on an rm it cannot read, a hook): asked even in
            # bypass mode, so the person is told what tripped it.
            reason: request["decision_reason"],
            # Claude Code's own safety check stopped it: never answered by
            # the shared settings (`Loopyard.AgentSettings`).
            safety: request["decision_reason_type"] == "safetyCheck",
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
  def route(_, _), do: :person
end
