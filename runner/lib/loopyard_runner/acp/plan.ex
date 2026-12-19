defmodule LoopyardRunner.Acp.Plan do
  @moduledoc "Convert plan updates to shared checklist steps."
  def update(t, entries) do
    {t, id} = {%{t | seq: t.seq + 1}, "acp-plan-#{t.session}-#{t.seq + 1}"}

    todos =
      for e <- entries,
          do: %{
            "content" => e["content"],
            "activeForm" => e["content"],
            "status" => plan_status(e["status"])
          }

    use = %{
      "type" => "assistant",
      "parent_tool_use_id" => nil,
      "message" => %{
        "id" => "acp-msg-" <> id,
        "role" => "assistant",
        "content" => [
          %{
            "type" => "tool_use",
            "id" => id,
            "name" => "TodoWrite",
            "input" => %{"todos" => todos}
          }
        ]
      }
    }

    done = LoopyardRunner.Acp.Tools.user_result(id, "Plan updated.", false)
    {t, [{:loopyard, use}, {:loopyard, done}]}
  end

  defp plan_status("in_progress"), do: "in_progress"
  defp plan_status("completed"), do: "completed"
  defp plan_status(_), do: "pending"
end
