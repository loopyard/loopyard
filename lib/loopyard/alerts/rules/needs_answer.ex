defmodule Loopyard.Alerts.Rules.NeedsAnswer do
  @moduledoc "An agent asked a question, or for an approval, and waits."
  use Loopyard.Alerts.Rule

  @impl true
  def kind, do: "needs_answer"
  @impl true
  def label, do: "Needs an answer"
  @impl true
  def about, do: "An agent asked you something and is waiting."

  # The oldest it waits on: answering that one and leaving another open is
  # told again, after its own wait.
  @impl true
  def open(world) do
    for %{agent: agent, status: %{asks: [ask | more]}} <- world.agents do
      %Alert{
        kind: kind(),
        key: "#{kind()}:#{agent.id}:#{ask.id}",
        title: agent.name,
        text: ask.text <> and_more(more),
        path: "/agents/" <> agent.id,
        agents: [agent.id]
      }
    end
  end

  defp and_more([]), do: ""
  defp and_more(more), do: " (and #{length(more)} more)"
end
