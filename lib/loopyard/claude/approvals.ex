defmodule Loopyard.Claude.Approvals do
  @behaviour Loopyard.Inference.Approvals
  @impl true
  def route(%{"decision_reason_type" => "safetyCheck"}, %{"permission" => mode})
      when mode in ~w(default plan acceptEdits), do: :person

  def route(request, _), do: route(request)

  defp route(%{"tool_name" => "AskUserQuestion"}), do: :person

  defp route(%{"tool_name" => "SendMessage", "input" => %{"recipient_kind" => kind}})
       when kind in ["agent", "main"], do: :internal

  defp route(%{"tool_name" => "SendMessage"}), do: :person
  defp route(%{"decision_reason_type" => "safetyCheck"}), do: :automatic
  defp route(_), do: :person
end
