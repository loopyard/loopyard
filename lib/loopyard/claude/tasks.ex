defmodule Loopyard.Claude.Tasks do
  @behaviour Loopyard.Inference.Tasks
  alias Loopyard.Inference.Tasks
  def controls, do: [:cancel_task, :background]

  # The whole list of what Claude has left running in the background, sent
  # whenever it changes. A turn can end with these still going: the process
  # looks idle and is not.
  def read(r, %{"type" => "system", "subtype" => "background_tasks_changed", "tasks" => tasks})
      when is_list(tasks) do
    listed = Map.new(for %{"task_id" => id} = task <- tasks, do: {id, task})

    known =
      Map.new(r.open, fn {id, task} -> {id, %{task | background: is_map_key(listed, id)}} end)

    open =
      for {id, task} <- listed, not is_map_key(known, id), into: known do
        {id,
         %{
           tool: r.tasks[id],
           description: task["description"] || "a background task",
           agent: task["task_type"] != "local_bash",
           background: true,
           at: r.at
         }}
      end

    # A command that went to the background after it started has something
    # to say under its row from now on.
    shown =
      for {id, %{tool: tool, background: true}} <- open,
          is_binary(tool),
          not match?(%{background: true}, r.open[id]),
          do: {:merge, "t:" <> tool, :task, %{shown: true}}

    {%{r | open: open}, shown}
  end

  def read(r, %{"subtype" => "task_started"} = m),
    do:
      Tasks.lifecycle(
        r,
        Map.merge(m, %{
          "agent" => m["task_type"] != "local_bash",
          "cancel" => m["task_type"] in ["local_agent", "local_bash"] and m["cancel"] != false
        })
      )

  def read(r, %{"subtype" => "task_updated", "patch" => %{} = patch} = m),
    do:
      Tasks.lifecycle(
        r,
        Map.put(
          m,
          "patch",
          if(patch["cancel"] == false, do: patch, else: Map.delete(patch, "cancel"))
        )
      )

  def read(r, %{"subtype" => "task_notification"} = m),
    do: Tasks.lifecycle(r, Map.put(m, "output_file", output_file(m["output_file"], m["task_id"])))

  def read(r, m), do: Tasks.lifecycle(r, m)
  def cancel(id) when is_binary(id), do: {:cancel_task, id}

  # Claude Code keeps a sub-agent's own transcript with the session, so in a
  # session resumed by a new process a message to its id has it go on.
  def resume(tasks) do
    "These sub-agents can go on from where they were: " <>
      Enum.map_join(tasks, "; ", &"#{&1.name} (agent id #{&1.id})") <>
      ". For each the work still needs, call SendMessage with its agent id as `to`, and ask it " <>
      "to check where it was and carry on, rather than starting a new one."
  end

  def related?(%{kind: :tool, input: %{} = input}, %{id: id}) when is_binary(id),
    do: id in [input["task_id"], input["bash_id"], input["shell_id"]]

  def related?(_, _), do: false

  # Claude Code says where a command it put in the background writes its
  # output, in the words it hands the model. Only its own words are read, and
  # only for a result it marks as a background task.
  def writes_to(%{"backgroundTaskId" => task}, tool, output) when is_binary(task) do
    with [_, path] <- Regex.run(~r/Output is being written to: (\/\S+\.output)/, output),
         path when is_binary(path) <- output_file(path, task) do
      [{:merge, "t:" <> tool, :task, %{output_file: path}}]
    else
      _ -> []
    end
  end

  # A sub-agent's results come without Claude Code's own fields, only its
  # words: those are read when they open as it opens them.
  def writes_to(nil, tool, output) when is_binary(output) do
    case Regex.run(~r/\ACommand running in background with ID: ([A-Za-z0-9_-]+)\./, output) do
      [_, task] -> writes_to(%{"backgroundTaskId" => task}, tool, output)
      _ -> []
    end
  end

  def writes_to(_result, _tool, _output), do: []

  # A task's output file is `…/tasks/<task>.output`; anything else is not one.
  defp output_file(path, task) when is_binary(path) and is_binary(task) do
    if Path.type(path) == :absolute and Path.basename(path) == task <> ".output" and
         Path.basename(Path.dirname(path)) == "tasks",
       do: path
  end

  defp output_file(_path, _task), do: nil
end
