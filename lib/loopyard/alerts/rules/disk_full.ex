defmodule Loopyard.Alerts.Rules.DiskFull do
  @moduledoc """
  A machine is nearly out of disk (`Loopyard.Vitals.disk_tone/1`): agents,
  builds and the server's own writes stop when it is.
  """
  use Loopyard.Alerts.Rule
  alias Loopyard.Vitals

  @impl true
  def kind, do: "disk_full"
  @impl true
  def label, do: "A disk is nearly full"
  @impl true
  def about, do: "Agents on a machine stop when its disk runs out."

  @impl true
  def wait_ms, do: 2 * 60_000

  # A disk at the edge comes and goes all day.
  @impl true
  def rest_ms, do: 12 * 3_600_000

  @impl true
  def open(world) do
    for {id, %{vitals: %{} = vitals} = machine} <- world.machines,
        Vitals.disk_tone(vitals) == :bad,
        [_ | _] = agents <- [Enum.filter(world.agents, &(&1.agent.machine_id == id))] do
      %Alert{
        kind: kind(),
        key: "#{kind()}:#{id}",
        cause: id,
        title: "#{machine.name} is nearly out of disk",
        text:
          "#{div(vitals.disk_free_kb, 1_048_576)} GB left. Agents there stop when it is full.",
        path: "/machines/#{id}/disk",
        agents: World.ids(agents)
      }
    end
  end
end
