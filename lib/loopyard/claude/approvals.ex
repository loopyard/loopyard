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
