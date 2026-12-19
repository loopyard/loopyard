defmodule Loopyard.Inference.Messaging do
  @moduledoc """
  A hand-off belongs to the sending harness. Only sessions sharing its
  addressing scheme and machine are candidates for a new destination.
  """
  alias Loopyard.{Accounts, Agents, Inference.Providers}

  @callback handoff?(map()) :: boolean()
  @callback addressed(binary()) :: binary() | nil
  @callback session_name(%Loopyard.Agent{}) :: binary()

  def legacy, do: Providers.for_account(nil).messaging

  def for_request(provider, request) do
    module = Providers.fetch(provider)[:messaging]
    if module && module.handoff?(request), do: module
  end

  def recipient?(%{messaging: module} = item, from, address)
      when is_atom(module) and not is_nil(module) do
    address == item.input["to"] or
      Enum.any?(choices(module, from), fn {_, candidate} -> address == candidate end)
  end

  def recipient?(_, _, _), do: false

  def choices(module, from) do
    accounts =
      for account <- Accounts.list(),
          Providers.for_account(account)[:messaging] == module,
          into: MapSet.new(),
          do: account.id

    for agent <- Agents.list(),
        agent.id != from.id,
        agent.machine_id == from.machine_id,
        agent.account_id in accounts,
        is_binary(agent.name) and agent.name != "",
        do: {agent.name, module.session_name(agent)}
  end
end
