defmodule Loopyard.Alerts.Rules.Stuck do
  @moduledoc "An agent stopped on an error it did not get past by itself."
  use Loopyard.Alerts.Rule

  @impl true
  def kind, do: "stuck"
  @impl true
  def label, do: "Stopped on an error"
  @impl true
  def about, do: "An agent hit an error it can't get past by itself."

  # Long enough for the tries it makes by itself.
  @impl true
  def wait_ms, do: 60_000

  @impl true
  def open(world) do
    for %{agent: agent, status: %{trouble: words, online: true} = status} <- world.agents,
        is_binary(words) and words != "Can't sign in",
        # What it waits on is the thing to say.
        status[:asks] in [nil, []] and World.stopped?(status) do
      %Alert{
        kind: kind(),
        key: "#{kind()}:#{agent.id}",
        title: agent.name,
        text: words <> ". Open it to try again.",
        path: "/agents/" <> agent.id,
        agents: [agent.id]
      }
    end
  end
end
