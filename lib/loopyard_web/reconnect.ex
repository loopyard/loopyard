defmodule LoopyardWeb.Reconnect do
  @moduledoc """
  Signing an account in again from an agent that could not
  (`Loopyard.Inference.Providers.reconnect_path/2`): each account page takes
  the agent it was come from (`?agent=`), and goes back to it once done.
  """
  use LoopyardWeb, :verified_routes

  @doc "The agent the page was opened from, when it is one."
  def agent(%{"agent" => id}) do
    if Loopyard.id?(id) && Loopyard.Agents.get(id), do: id
  end

  def agent(_params), do: nil

  def back(nil, account), do: ~p"/accounts/#{account}"
  def back(agent, _account), do: ~p"/agents/#{agent}"

  def done, do: "Signed in again, on every machine. Agents that stopped for it go on."
end
