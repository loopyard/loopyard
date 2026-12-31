defmodule Loopyard.Alerts.World do
  @moduledoc """
  How everything stands at one moment, for the rules: read once and given
  to each, so they agree with each other and need no server to be tested.

    * `agents`: every agent not archived, with its `status`
      (`Loopyard.Agents.status/1`)
    * `accounts`: by id
    * `machines`: `%{id => %{name:, vitals:}}`
    * `runs`: `%{agent id => %{since:, ended: ms | nil}}`, how long each has
      been at it (`run/3`)
  """
  alias Loopyard.{Accounts, Agents, Machines, Vitals}

  defstruct now: 0, agents: [], accounts: %{}, machines: %{}, runs: %{}
  @type t :: %__MODULE__{}

  # An agent that goes on this soon after stopping is still at the same
  # thing: a sub-agent handed back, a limit passed.
  @same_run_ms 60_000

  def now(runs) do
    now = Loopyard.now()
    agents = for agent <- Agents.list(), do: %{agent: agent, status: Agents.status(agent)}
    runs = Map.new(agents, &{&1.agent.id, run(runs[&1.agent.id], &1.status, now)})

    %__MODULE__{
      now: now,
      agents: agents,
      accounts: Map.new(Accounts.list(), &{&1.id, &1}),
      machines:
        for(
          %{machine: %{id: id, name: name}} <- Machines.list(),
          into: %{},
          do: {id, %{name: name, vitals: Vitals.machine(id)}}
        ),
      runs: runs |> Enum.reject(&(elem(&1, 1) == nil)) |> Map.new()
    }
  end

  @doc """
  An agent's run, brought up to `now`: it begins as the agent starts
  working and ends when neither it nor a sub-agent of its is. A command
  left running is no run: a dev server goes on for days.
  """
  def run(was, status, now) do
    cond do
      # Not known (away, or its process not up yet): as it was.
      status[:online] == false or not is_map_key(status, :asks) -> was
      active?(status) and same?(was, now) -> %{was | ended: nil}
      active?(status) -> %{since: started(status, now), ended: nil}
      was == nil -> nil
      was.ended == nil -> %{was | ended: now}
      true -> was
    end
  end

  defp active?(status), do: status[:phase] == :working or (status[:agents] || 0) > 0

  defp same?(nil, _now), do: false
  defp same?(%{ended: nil}, _now), do: true
  defp same?(%{ended: at}, now), do: now - at < @same_run_ms

  defp started(%{since: at}, _now) when is_integer(at), do: at
  defp started(_status, now), do: now

  @doc "Whether an agent has come to a stop: no turn, and nothing left going."
  def stopped?(status),
    do:
      status[:phase] in [:idle, :ready] and (status[:agents] || 0) == 0 and
        (status[:commands] || 0) == 0

  @doc "Whether an agent's process is up to say how it stands."
  def known?(%{status: status}), do: is_map_key(status, :asks)

  @doc "\"Fix login\", \"Fix login and Docs\", \"Fix login and 3 more\"."
  def names([one]), do: one.agent.name
  def names([one, two]), do: "#{one.agent.name} and #{two.agent.name}"
  def names([one | rest]), do: "#{one.agent.name} and #{length(rest)} more"

  @doc "Where an alert about these agents leads: to the one, or to them all."
  def path([one]), do: "/agents/" <> one.agent.id
  def path(_several), do: "/agents"

  def ids(agents), do: Enum.map(agents, & &1.agent.id)
end
