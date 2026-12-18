defmodule Loopyard.Inference.Session do
  @moduledoc """
  Selects the integrations used by one agent process. The runner's process
  ID already includes the incarnation and survives a server reconnect.
  Only the adapter can resume its own session or interpret its checkpoints.
  """
  alias Loopyard.{Accounts, AgentVersions, Agents, Inference.Providers}

  defdelegate integrations(kind), to: Providers, as: :fetch

  def decode(kind, line), do: integrations(kind).wire.decode(line)
  def encode(kind, message, proc), do: integrations(kind).wire.encode(outgoing(message, proc))
  def request(kind, operation), do: integrations(kind).wire.request(operation)
  def initialize(kind), do: integrations(kind).wire.initialize()

  def snapshot(state) do
    agent = state.agent

    identity =
      {Agents.proc_id(agent), state.proc, agent.account_id, agent.model || state.model_now,
       Enum.map(state.models, & &1.value)}

    state |> resolve() |> sign(identity) |> Map.put(:provider, state.kind)
  end

  # UI and settings validation must agree even when the handshake
  # contains only the "default" alias.
  def available_models(kind, models) do
    case Enum.reject(models, &(&1.value in [nil, "", "default"])) do
      [] -> Enum.map(integrations(kind).models, &%{value: &1.value, name: &1.title})
      choices -> choices
    end
  end

  def selectable?(state, value) do
    is_binary(value) and
      (value == state.agent.model or
         Enum.any?(available_models(state.kind, state.models), &(&1.value == value)))
  end

  def features(state), do: resolve(state).features

  # An acknowledged transport needs a receipt for each individual message.
  # Unmodified stream-json harnesses consume ordinary input while working.
  def delivery(state) do
    cond do
      state.move != nil -> :queue
      state.phase == :ready and map_size(state.reader.steers) > 0 -> :queue
      state.phase != :working -> :send
      state.interrupt != nil -> :queue
      :steer not in features(state) -> :queue
      integrations(state.kind)[:steering] == :acknowledged -> :steer
      true -> :send
    end
  end

  defp resolve(state) do
    model = state.agent.model || state.model_now
    selected = model && Enum.find(state.models, &(&1.value == model or &1.resolved == model))

    resolve(
      integrations(state.kind),
      Map.put(state.reader.capabilities, "deferred", state.reader.steer_deferred),
      selected,
      state.move != nil or state.phase == :stopping
    )
  end

  def compose(adapter, negotiated, selected, identity, draining) do
    resolve(adapter, negotiated, selected, draining) |> sign(identity)
  end

  defp sign(session, identity) do
    token =
      {identity, session.features, session.efforts, session.draining}
      |> :erlang.term_to_binary()
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.url_encode64(padding: false)

    Map.put(session, :token, token)
  end

  defp resolve(adapter, negotiated, selected, draining) do
    # A handshake or model can narrow the registered set, never expand it.
    features = if draining, do: [], else: adapter.features

    features =
      if adapter[:steering] == :acknowledged and
           (negotiated["steering"] != true or negotiated["deferred"] == true),
         do: List.delete(features, :steer),
         else: features

    features = features |> restrict(negotiated["features"]) |> restrict(selected[:features])
    features = if :tasks in features, do: features, else: features -- [:cancel_task, :background]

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
          Map.get(adapter, :initial_efforts, [])
      end

    efforts = Enum.filter(efforts, &is_binary/1)
    features = if efforts == [], do: List.delete(features, :effort), else: features

    %{
      name: adapter[:name] || "Agent",
      features: features,
      efforts: efforts,
      draining: draining
    }
  end

  defp restrict(features, nil), do: features

  defp restrict(features, allowed) when is_list(allowed),
    do: Enum.filter(features, &(&1 in allowed or Atom.to_string(&1) in allowed))

  defp restrict(_, _), do: []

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
