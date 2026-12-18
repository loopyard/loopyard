defmodule Loopyard.Inference.Tasks do
  @moduledoc """
  Task lifetime and transcript ownership. Adapters interpret their own
  background activity, cancellation and output. Historical tasks keep
  their original provider when the active agent changes accounts.
  """
  alias Loopyard.Inference.Providers

  @callback read(map(), map()) :: {map(), list()}
  @callback writes_to(term(), binary(), binary()) :: list()
  @callback related?(map(), map()) :: boolean()
  @callback cancel(binary()) :: {:cancel_task, binary()} | :unsupported

  @doc "What the agent has left running in the background, each in a line."
  def background(%{open: open}),
    do:
      for(
        {_id, %{background: true, description: text}} <- open,
        is_binary(text),
        do: String.slice(text, 0, 200)
      )

  @doc """
  The sub-agents and background commands going on now, each with the id of
  the call that started it: `%{tool: id, description: text, agent: boolean}`.
  """
  def going(%{open: open}) do
    for {_id, %{tool: tool} = task} <- open,
        is_binary(tool),
        task.agent or task.background,
        do: Map.take(task, [:tool, :description, :agent])
  end

  @doc """
  Whether an item belongs on a task's own page: what a sub-agent said and
  did, or a later call about that task (reading a background command's
  output, stopping it). `tool` is the id of the call that started the task.
  """
  def part_of?(%{parent: tool}, tool, _task) when is_binary(tool), do: true

  def part_of?(item, _, task) do
    Providers.fetch(Map.get(task, :provider, "claude")).tasks.related?(item, task)
  end

  def lifecycle(
        r,
        %{
          "type" => "system",
          "subtype" => "task_started",
          "task_id" => task,
          "tool_use_id" => tool
        } = m
      )
      when is_binary(tool) do
    fields = %{
      id: task,
      incarnation: r.incarnation,
      provider: r.provider,
      cancel: m["cancel"] == true,
      description: m["description"],
      type: m["subagent_type"],
      prompt: m["prompt"],
      agent: m["agent"] != false,
      shown: m["agent"] != false or m["is_backgrounded"] == true,
      status: "running",
      summary: nil,
      output_file: nil,
      at: r.at,
      ended: nil,
      usage: nil
    }

    open =
      Map.put(r.open, task, %{
        tool: tool,
        description: fields.description,
        agent: fields.agent,
        background: m["is_backgrounded"] == true
      })

    {%{r | tasks: Map.put(r.tasks, task, tool), open: open},
     [{:patch, "t:" <> tool, %{task: fields}}]}
  end

  def lifecycle(r, %{
        "type" => "system",
        "subtype" => "task_updated",
        "task_id" => task,
        "patch" => patch
      })
      when is_map(patch) do
    fields =
      for key <- [:status, :prompt, :description],
          value = patch[Atom.to_string(key)],
          is_binary(value),
          into: %{},
          do: {key, value}

    fields =
      if is_boolean(patch["cancel"]), do: Map.put(fields, :cancel, patch["cancel"]), else: fields

    task_op(r, task, fields)
  end

  def lifecycle(
        r,
        %{"type" => "system", "subtype" => "task_notification", "task_id" => task} = m
      ),
      do:
        task_op(r, task, %{
          status: m["status"],
          summary: m["summary"],
          usage: m["usage"],
          output_file: m["output_file"]
        })

  def lifecycle(r, _), do: {r, []}

  # A task changed. One that is over is no longer among the open ones, and
  # keeps the time it ended.
  defp task_op(r, task, fields) do
    over? = is_binary(fields[:status]) and fields[:status] not in ["running", "pending"]

    fields =
      if over? and is_map_key(r.open, task), do: Map.put(fields, :ended, r.at), else: fields

    r = if over?, do: %{r | open: Map.delete(r.open, task)}, else: r

    case r.tasks[task] do
      nil ->
        {r, []}

      tool ->
        {r, [{:merge, "t:" <> tool, :task, Map.reject(fields, fn {_k, v} -> is_nil(v) end)}]}
    end
  end

  # The process they ran in is gone, so they are too, whatever was last said.
  def close(r) do
    ops =
      for {_task, %{tool: tool}} <- r.open,
          is_binary(tool),
          do: {:merge, "t:" <> tool, :task, %{status: "stopped", ended: r.at}}

    {%{r | open: %{}, tasks: %{}}, ops}
  end
end

defmodule Loopyard.Inference.Tasks.None do
  @behaviour Loopyard.Inference.Tasks
  def read(r, _), do: {r, []}
  def writes_to(_, _, _), do: []
  def related?(_, _), do: false
  def cancel(_), do: :unsupported
end

defmodule Loopyard.Codex.Tasks do
  @behaviour Loopyard.Inference.Tasks
  alias Loopyard.Inference.Tasks

  def read(r, %{"subtype" => "task_notification"} = m),
    do: Tasks.lifecycle(r, Map.delete(m, "output_file"))

  def read(r, %{"subtype" => "task_started"} = m),
    do: Tasks.lifecycle(r, Map.put(m, "agent", true))

  def read(r, m), do: Tasks.lifecycle(r, m)
  def writes_to(_, _, _), do: []
  def related?(_, _), do: false
  def cancel(id), do: {:cancel_task, id}
end

defmodule Loopyard.Claude.Tasks do
  @behaviour Loopyard.Inference.Tasks
  alias Loopyard.Inference.Tasks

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
           background: true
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
        Map.merge(m, %{"agent" => m["task_type"] != "local_bash", "cancel" => false})
      )

  def read(r, %{"subtype" => "task_updated", "patch" => %{} = patch} = m),
    do: Tasks.lifecycle(r, Map.put(m, "patch", Map.delete(patch, "cancel")))

  def read(r, %{"subtype" => "task_notification"} = m),
    do: Tasks.lifecycle(r, Map.put(m, "output_file", output_file(m["output_file"], m["task_id"])))

  def read(r, m), do: Tasks.lifecycle(r, m)
  def cancel(_), do: :unsupported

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
