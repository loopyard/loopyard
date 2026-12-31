defmodule Loopyard.Alerts.Rules.SignedOut do
  @moduledoc """
  An account's sign-in no longer works and it stopped agents: one alert for
  the account, however many it stopped.
  """
  use Loopyard.Alerts.Rule
  alias Loopyard.Accounts

  @impl true
  def kind, do: "signed_out"
  @impl true
  def label, do: "An account is signed out"
  @impl true
  def about, do: "Agents on it stay stopped until someone signs in again."

  @impl true
  def open(world) do
    for {id, account} <- world.accounts,
        Accounts.refused?(account),
        [_ | _] = agents <- [Enum.filter(world.agents, &stopped?(&1, id))] do
      %Alert{
        kind: kind(),
        key: "#{kind()}:#{id}",
        title: "#{account.name} is signed out",
        text: "#{World.names(agents)} stopped. Sign in once and work goes on.",
        path: "/accounts/" <> id,
        agents: World.ids(agents)
      }
    end
  end

  defp stopped?(%{agent: agent, status: status}, account) do
    agent.account_id == account and World.stopped?(status) and
      (status[:trouble] == "Can't sign in" or (status[:queued] || 0) > 0)
  end
end
