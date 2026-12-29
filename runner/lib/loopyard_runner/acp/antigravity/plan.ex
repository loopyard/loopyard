defmodule LoopyardRunner.Acp.Antigravity.Plan do
  @moduledoc "The steps Gemini keeps with `update_steps` are the turn's plan."
  use LoopyardRunner.Acp.Steps
  alias LoopyardRunner.Acp.{Messages, Plan}

  @impl true
  def update(t, %{"name" => "update_steps", "rawInput" => %{"steps" => steps}} = u)
      when is_list(steps) do
    case u["status"] do
      "completed" ->
        {t, flushed} = Messages.flush(t)
        {t, frames} = Plan.update(t, Enum.map(steps, &entry/1))
        {t, flushed ++ frames}

      # Refused (a list too long): shown as the step that failed.
      "failed" ->
        :pass

      _ ->
        {t, []}
    end
  end

  def update(_, _), do: :pass

  defp entry(%{"title" => title, "status" => "done"}), do: entry(title, "completed")

  defp entry(%{"title" => title, "status" => "skipped"}),
    do: entry("#{title} (skipped)", "completed")

  defp entry(%{"title" => title, "status" => "failed"}), do: entry("#{title} (failed)", "pending")
  defp entry(step), do: entry(step["title"], step["status"])
  defp entry(title, status), do: %{"content" => title, "status" => status}
end
