defmodule LoopyardRunner.Acp.Codex.Review do
  @moduledoc "Codex's review of its own step before it runs is not a step of its own."
  use LoopyardRunner.Acp.Steps

  @impl true
  def update(t, %{
        "sessionUpdate" => "tool_call",
        "kind" => "think",
        "toolCallId" => "guardian_assessment:" <> _ = id
      }),
      do: {%{t | hidden: MapSet.put(t.hidden, id)}, []}

  # A child's calls are under the child's own name.
  def update(t, %{"sessionUpdate" => "tool_call", "kind" => "think", "toolCallId" => id}) do
    if String.contains?(id, "-guardian_assessment:"),
      do: {%{t | hidden: MapSet.put(t.hidden, id)}, []},
      else: :pass
  end

  def update(_, _), do: :pass
end
