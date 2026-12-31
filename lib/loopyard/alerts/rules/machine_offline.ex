defmodule Loopyard.Alerts.Rules.MachineOffline do
  @moduledoc """
  A machine went away with agents at work or with work waiting, and has not
  come back. A laptop shut with nothing going is not one.
  """
  use Loopyard.Alerts.Rule

  @impl true
  def kind, do: "machine_offline"
  @impl true
  def label, do: "A machine is offline"
  @impl true
  def about, do: "It went away for a few minutes with agents at work on it."

  # A restart, or another network, is over by then.
  @impl true
  def wait_ms, do: 3 * 60_000

  @impl true
  def open(world) do
    for {id, machine} <- world.machines,
        [_ | _] = agents <- [Enum.filter(world.agents, &cut_off?(&1, id))] do
      %Alert{
        kind: kind(),
        key: "#{kind()}:#{id}",
        title: "#{machine.name} is offline",
        text: "#{World.names(agents)} can't go on until it is back.",
        path: "/machines/" <> id,
        agents: World.ids(agents)
      }
    end
  end

  defp cut_off?(%{agent: agent, status: status}, machine) do
    agent.machine_id == machine and status[:online] == false and
      (status[:phase] == :working or (status[:queued] || 0) > 0)
  end
end
