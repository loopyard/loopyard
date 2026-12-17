defmodule Loopyard.Inference.Session do
  @moduledoc """
  Selects the integrations used by one agent process. The runner's process
  ID already includes the incarnation and survives a server reconnect.
  Only the adapter can resume its own session or interpret its checkpoints.
  """
  alias Loopyard.{Accounts, AgentVersions, Claude, Codex}

  @providers %{
    "claude" => %{launch: Claude, rewind: :fork},
    "codex" => %{launch: Codex, rewind: :rebuild}
  }

  def integrations(kind), do: Map.fetch!(@providers, kind)

  def move(agent, destination_id) do
    from = Accounts.get(agent.account_id)
    to = Accounts.get(destination_id)
    agent = %{agent | account_id: destination_id}

    if from && to && AgentVersions.kind(from) == AgentVersions.kind(to) do
      agent
    else
      %{agent | session_id: nil, resume_at: nil, model: nil, effort: nil}
    end
  end

  def rewind(agent, kind, checkpoint) do
    if integrations(kind).rewind == :fork and is_binary(checkpoint.session) and
         checkpoint.session == agent.session_id and
         is_binary(checkpoint.at) do
      %{agent | session_id: checkpoint.session, resume_at: checkpoint.at}
    else
      %{agent | session_id: nil, resume_at: nil}
    end
  end
end
