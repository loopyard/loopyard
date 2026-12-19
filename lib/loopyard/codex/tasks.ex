defmodule Loopyard.Codex.Tasks do
  @behaviour Loopyard.Inference.Tasks
  alias Loopyard.Inference.Tasks
  def controls, do: [:cancel_task]

  def read(r, %{"subtype" => "task_notification"} = m),
    do: Tasks.lifecycle(r, Map.delete(m, "output_file"))

  def read(r, %{"subtype" => "task_started"} = m),
    do: Tasks.lifecycle(r, Map.put(m, "agent", true))

  def read(r, m), do: Tasks.lifecycle(r, m)
  def writes_to(_, _, _), do: []
  def related?(_, _), do: false
  def cancel(id), do: {:cancel_task, id}
end
