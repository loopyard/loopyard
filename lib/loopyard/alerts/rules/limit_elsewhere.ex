defmodule Loopyard.Alerts.Rules.LimitElsewhere do
  @moduledoc """
  Agents stopped at their account's limit while another account of the same
  provider has room: moving them gets them going now. With nowhere to move
  them there is nothing to do but wait, and nobody is told.
  """
  use Loopyard.Alerts.Rule
  alias Loopyard.Accounts
  alias Loopyard.Inference.Providers

  # An account nearly used up is no place to send work.
  @room 0.9

  @impl true
  def kind, do: "limit_elsewhere"
  @impl true
  def label, do: "A limit you can move away from"
  @impl true
  def about, do: "Agents hit their account's limit while another account has room."

  @impl true
  def open(world) do
    world.agents
    |> Enum.filter(&limited?/1)
    |> Enum.group_by(& &1.agent.account_id)
    |> Enum.flat_map(fn {id, agents} ->
      account = world.accounts[id]

      case account && roomy(world, account) do
        %{} = other ->
          [
            %Alert{
              kind: kind(),
              key: "#{kind()}:#{id}",
              title: "#{account.name} is at its limit",
              text: "#{World.names(agents)} stopped. #{other.name} has room to go on now.",
              path: path(agents),
              agents: World.ids(agents)
            }
          ]

        _ ->
          []
      end
    end)
  end

  defp limited?(%{status: %{limited: %{}} = status}),
    do: status[:online] and World.stopped?(status)

  defp limited?(_agent), do: false

  defp roomy(world, account) do
    world.accounts
    |> Map.values()
    |> Enum.filter(fn other ->
      other.id != account.id and Providers.kind(other) == Providers.kind(account) and
        not Accounts.refused?(other) and not Accounts.out?(other) and used(other) < @room
    end)
    |> Enum.min_by(&{used(&1), &1.id}, fn -> nil end)
  end

  defp used(account) do
    case Accounts.windows(account) do
      [fullest | _] -> fullest.used
      [] -> 0.0
    end
  end

  defp path([one]), do: "/agents/#{one.agent.id}/account"
  defp path(several), do: World.path(several)
end
