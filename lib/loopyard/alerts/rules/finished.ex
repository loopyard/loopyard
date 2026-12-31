defmodule Loopyard.Alerts.Rules.Finished do
  @moduledoc """
  An agent finished something long and has nothing to do: over as it is
  given more, or after an hour.
  """
  use Loopyard.Alerts.Rule

  @long_ms 10 * 60_000
  @news_ms 60 * 60_000

  @impl true
  def kind, do: "finished"
  @impl true
  def label, do: "Finished something long"
  @impl true
  def about, do: "An agent worked for ten minutes or more and is ready for the next thing."

  @impl true
  def open(world) do
    for %{agent: agent, status: %{phase: :ready} = status} <- world.agents,
        %{since: since, ended: ended} when is_integer(ended) <- [world.runs[agent.id]],
        ended - since >= @long_ms and world.now - ended < @news_ms,
        # Anything else that stopped it says so itself.
        status[:asks] == [] and status[:trouble] == nil and status[:limited] == nil,
        (status[:queued] || 0) == 0 do
      %Alert{
        kind: kind(),
        key: "#{kind()}:#{agent.id}:#{ended}",
        title: agent.name,
        text: "Finished after #{lasted(ended - since)}.",
        path: "/agents/" <> agent.id,
        agents: [agent.id]
      }
    end
  end

  defp lasted(ms) do
    minutes = div(ms, 60_000)

    if minutes < 60,
      do: "#{minutes} minutes",
      else: "#{div(minutes, 60)}h #{rem(minutes, 60)}m"
  end
end
