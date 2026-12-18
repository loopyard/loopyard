defmodule Loopyard.Inference.Session do
  @moduledoc """
  Selects the integrations used by one agent process. The runner's process
  ID already includes the incarnation and survives a server reconnect.
  Only the adapter can resume its own session or interpret its checkpoints.
  """
  alias Loopyard.{Accounts, AgentVersions, Agents, Inference.Providers}

  defdelegate integrations(kind), to: Providers, as: :fetch

  def snapshot(state) do
    agent = state.agent
    adapter = integrations(state.kind)
    model = agent.model || state.model_now
    negotiated = state.reader.capabilities
    selected = model && Enum.find(state.models, &(&1.value == model or &1.resolved == model))

    compose(
      adapter,
      negotiated,
      selected,
      {Agents.proc_id(agent), state.proc, agent.account_id, model,
       Enum.map(state.models, & &1.value)},
      state.move != nil or state.phase == :stopping
    )
  end

  def compose(adapter, negotiated, selected, identity, draining) do
    features = if draining, do: [], else: adapter.features

    efforts =
      cond do
        :effort not in features ->
          []

        is_list(negotiated["efforts"]) and is_list(selected[:efforts]) ->
          Enum.filter(negotiated["efforts"], &(&1 in selected.efforts))

        is_list(negotiated["efforts"]) ->
          negotiated["efforts"]

        selected && selected[:efforts] != nil ->
          selected.efforts

        true ->
          Agents.efforts()
      end

    efforts = Enum.filter(efforts, &is_binary/1)
    features = if efforts == [], do: List.delete(features, :effort), else: features

    token =
      {identity, features, efforts, draining}
      |> :erlang.term_to_binary()
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.url_encode64(padding: false)

    %{
      name: adapter[:name] || "Agent",
      token: token,
      features: features,
      efforts: efforts,
      draining: draining
    }
  end

  # Keep wire ids inside the process boundary. Logs and browser replies
  # address the incarnation, even if a CLI restarts its request counter.
  def incoming(%{"type" => type, "request_id" => id} = m, proc)
      when type in ["control_request", "control_cancel_request"] and is_binary(id),
      do: %{m | "request_id" => prefix(proc) <> Base.url_encode64(id, padding: false)}

  def incoming(m, _), do: m

  def outgoing(%{"type" => "control_response", "response" => %{"request_id" => id}} = m, proc)
      when is_binary(id),
      do: put_in(m, ["response", "request_id"], wire_id(id, proc))

  def outgoing(m, _), do: m

  # These IDs also appear in fragment links, CSS selectors and form IDs.
  defp prefix(proc), do: "ly_" <> Base.url_encode64(proc, padding: false) <> "_"

  defp wire_id(id, proc) do
    prefix = prefix(proc)
    size = byte_size(prefix)

    case id do
      <<^prefix::binary-size(^size), encoded::binary>> ->
        Base.url_decode64!(encoded, padding: false)

      # A question from a process that started before the upgrade.
      _ ->
        id
    end
  end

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
