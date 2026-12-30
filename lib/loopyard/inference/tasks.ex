defmodule Loopyard.Inference.Tasks do
  @moduledoc """
  Task lifetime and transcript ownership. Adapters interpret their own
  background activity, cancellation and output. Historical tasks keep
  their original provider when the active agent changes accounts.
  """
  alias Loopyard.Inference.Providers

  @doc "A child speaks on its task page. Questions, errors and output files still surface in chat."
  def in_conversation?(%{child: true, kind: kind}) when kind in [:text, :thinking, :plan],
    do: false

  def in_conversation?(%{child: true, kind: :tool, images: [], task: nil, status: status})
      when status in [:running, :ok], do: false

  # Allowed by the shared settings (reading, a rule): nothing to show but
  # the step itself.
  def in_conversation?(%{kind: :permission, by: :settings, status: :allowed}), do: false

  def in_conversation?(_), do: true

  @callback controls() :: [:cancel_task | :background]
  @callback read(map(), map()) :: {map(), list()}
  @callback writes_to(term(), binary(), binary()) :: list()
  @callback related?(map(), map()) :: boolean()
  @callback cancel(binary()) :: {:cancel_task, binary()} | :unsupported

  @doc """
  How the agent has sub-agents (`%{id:, name:}`) that were stopped with its
  process go on from where they were, in words said to it: only for a kind
  that can, in a session it resumed.
  """
  @callback resume([%{id: binary(), name: binary()}]) :: binary()
  @optional_callbacks resume: 1

  @doc "The page and the command handler must agree on the exact task that can be stopped."
  def stoppable?(
        %{cancel: true, provider: provider, incarnation: incarnation, status: "running", id: id},
        %{provider: provider, features: features},
        incarnation
      )
      when is_binary(id) and id != "", do: :cancel_task in features

  def stoppable?(_, _, _), do: false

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
  the call that started it and, when a sub-agent started it, that
  sub-agent's call: `%{tool: id, description: text, agent: boolean, by: id
  or nil}`.
  """
  def going(%{open: open}) do
    for {_id, %{tool: tool} = task} <- open,
        is_binary(tool),
        task.agent or task.background,
        do: Map.merge(%{by: nil}, Map.take(task, [:tool, :description, :agent, :by]))
  end

  @doc """
  The sub-agents and background commands that end if the agent's process
  does, longest running first: `%{id:, name:, agent:, at:, tool:, by:}`,
  `at` when it started (unix ms, or nil when the record does not say).
  """
  def work(%{open: open}) do
    open
    |> Enum.filter(fn {_id, task} -> task.agent or task.background end)
    |> Enum.map(fn {id, task} ->
      %{
        id: id,
        name: String.slice(task[:description] || "a task", 0, 200),
        agent: task.agent == true,
        at: task[:at],
        tool: task[:tool],
        by: task[:by]
      }
    end)
    |> Enum.sort_by(&{&1.at || 0, &1.id})
  end

  @doc "What to say of stopped sub-agents to an agent of `kind`, or nil when it cannot have them go on."
  def resume_words(_kind, []), do: nil

  def resume_words(kind, tasks) do
    module = Providers.fetch(kind).tasks

    if Code.ensure_loaded?(module) and function_exported?(module, :resume, 1),
      do: apply(module, :resume, [tasks])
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
        background: m["is_backgrounded"] == true,
        at: r.at,
        by: Map.get(r.callers, tool)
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

  # What a sub-agent is at right now, and how much it has done so far.
  def lifecycle(r, %{"type" => "system", "subtype" => "task_progress", "task_id" => task} = m)
      when is_map_key(r.open, task) do
    doing = m["description"]

    task_op(r, task, %{
      doing: if(is_binary(doing), do: String.slice(doing, 0, 200)),
      usage: if(is_map(m["usage"]), do: m["usage"])
    })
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

    # A sub-agent over: what it called is no longer asked about.
    r =
      case over? && r.tasks[task] do
        tool when is_binary(tool) ->
          %{r | callers: Map.reject(r.callers, fn {_call, parent} -> parent == tool end)}

        _ ->
          r
      end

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

    {%{r | open: %{}, tasks: %{}, callers: %{}}, ops}
  end
end

defmodule Loopyard.Inference.Tasks.None do
  @behaviour Loopyard.Inference.Tasks
  def controls, do: []
  def read(r, _), do: {r, []}
  def writes_to(_, _, _), do: []
  def related?(_, _), do: false
  def cancel(_), do: :unsupported
end
