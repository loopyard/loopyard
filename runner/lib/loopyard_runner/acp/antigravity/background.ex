defmodule LoopyardRunner.Acp.Antigravity.Background do
  @moduledoc """
  What Gemini leaves going while it works on: sub-agents, workflows, timers
  and long commands, as Loopyard's tasks. The turn stays open until they end.

  - A sub-agent's call is over once it has started. Nothing says when the
    sub-agent itself is done, only that the turn is not over before all are.
  - A command is in the background once Gemini says something while it runs.
  - One marked as a daemon outlives the turn; the CLI says when it ends.
  - Stop ends all of them. There is no way to stop one.
  """
  use LoopyardRunner.Acp.Steps
  alias LoopyardRunner.Acp.{Messages, Tools}

  @starts ~w(invoke_subagent run_workflow schedule)

  @impl true
  def update(t, %{"sessionUpdate" => "tool_call", "name" => name, "toolCallId" => id} = call)
      when name in @starts do
    {t, flushed} = Messages.flush(t)
    {t, frames} = Tools.start(t, id, Map.put(call, "status", "pending"))
    {t, more} = moved(t, id, call)
    {t, flushed ++ frames ++ more}
  end

  def update(t, %{"sessionUpdate" => "tool_call_update", "toolCallId" => id} = u) do
    if is_map_key(t.tools, id) and (u["name"] in @starts or t.tools[id][:task]),
      do: moved(t, id, u),
      else: :pass
  end

  # Gemini has something to say: a command still running is behind it now.
  def update(t, %{"sessionUpdate" => kind} = chunk)
      when kind in ["agent_message_chunk", "agent_thought_chunk"] do
    {t, started} =
      for {id, %{done: false, raw: %{"name" => "run_command", "status" => "in_progress"}} = tool} <-
            t.tools,
          !tool[:task],
          reduce: {t, []} do
        {t, out} ->
          {t, more} = begin(t, id)
          {t, out ++ more}
      end

    if started == [] do
      :pass
    else
      {t, flushed} = Messages.flush(t)
      {t, more} = LoopyardRunner.Acp.Translate.stream_update(t, chunk)
      {t, flushed ++ started ++ more}
    end
  end

  def update(_, _), do: :pass

  defp moved(t, id, %{"status" => status} = u) do
    tool = t.tools[id]
    u = Map.put(u, "sessionUpdate", "tool_call_update")

    cond do
      tool.done ->
        {t, []}

      # Started, and at work from here on: over with the turn.
      status == "completed" and tool.raw["name"] == "invoke_subagent" ->
        begin(t, id)

      status in ["completed", "failed"] ->
        {t, out} = Tools.update(t, u)
        {t, out ++ over(tool, id, if(failed?(u), do: "failed", else: "completed"))}

      status == "in_progress" and tool.raw["name"] in @starts ->
        begin(t, id)

      true ->
        {t, []}
    end
  end

  defp moved(t, _, _), do: {t, []}

  defp failed?(%{"status" => "failed"}), do: true
  defp failed?(%{"rawOutput" => %{"exit_code" => code}}), do: code != 0
  defp failed?(_), do: false

  defp begin(t, id) do
    tool = t.tools[id]

    if tool[:task] do
      {t, []}
    else
      {_, %{} = input} = Tools.shape(t, tool.raw)
      raw = tool.raw["rawInput"] || %{}
      agent = tool.raw["name"] == "invoke_subagent"
      tool = Map.merge(tool, %{task: true, outlives: raw["IsDaemon"] == true})

      start = %{
        "type" => "system",
        "subtype" => "task_started",
        "task_id" => id,
        "tool_use_id" => id,
        "description" => input["description"] || tool.raw["title"],
        "prompt" => input["prompt"],
        "subagent_type" => input["subagent_type"],
        "agent" => agent,
        "cancel" => false,
        "is_backgrounded" => true
      }

      {%{t | tools: Map.put(t.tools, id, tool)}, [{:loopyard, start}]}
    end
  end

  defp over(%{task: true}, id, status) do
    [
      {:loopyard,
       %{
         "type" => "system",
         "subtype" => "task_notification",
         "task_id" => id,
         "status" => status
       }}
    ]
  end

  defp over(_, _, _), do: []

  @impl true
  def ended(t, stopped) do
    Enum.reduce(t.tools, {t, []}, fn
      {_, %{done: true}}, acc ->
        acc

      {id, tool}, {t, out} ->
        cond do
          # A daemon Gemini said nothing after is one all the same.
          not stopped and get_in(tool.raw, ["rawInput", "IsDaemon"]) == true ->
            {t, more} = begin(t, id)
            {t, out ++ more}

          tool[:outlives] ->
            {t, out}

          tool[:task] ->
            status = if stopped, do: "stopped", else: "completed"
            text = if stopped, do: "Stopped.", else: ""
            result = {:loopyard, Tools.user_result(id, text, stopped)}
            {%{t | tools: Map.delete(t.tools, id)}, out ++ [result | over(tool, id, status)]}

          true ->
            {t, out}
        end
    end)
  end

  @impl true
  def shape(%{"name" => "invoke_subagent", "rawInput" => %{} = raw}) do
    {"Agent",
     %{
       "description" => raw["Role"] || raw["TypeName"],
       "prompt" => raw["Prompt"],
       "subagent_type" => raw["TypeName"]
     }}
  end

  def shape(%{"name" => "run_workflow", "rawInput" => %{} = raw}) do
    {"Workflow",
     %{
       "description" => raw["Description"] || "Workflow",
       "script" => raw["Script"] || raw["ScriptPath"]
     }}
  end

  def shape(%{"name" => "schedule", "rawInput" => %{} = raw}) do
    at =
      case raw do
        %{"CronExpression" => cron} when is_binary(cron) and cron != "" ->
          "On the schedule #{cron}"

        %{"DurationSeconds" => s} when is_integer(s) ->
          "In #{span(s)}"

        _ ->
          "Later"
      end

    {"Schedule", %{"description" => "#{at}: #{raw["Prompt"]}"}}
  end

  def shape(_), do: :pass

  defp span(1), do: "a second"
  defp span(s) when s < 120, do: "#{s} seconds"
  defp span(s) when s < 7200, do: "#{div(s, 60)} minutes"
  defp span(s), do: "#{div(s, 3600)} hours"
end
