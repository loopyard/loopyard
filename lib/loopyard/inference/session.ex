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

    session = resolve(state)
    pending = Loopyard.Inference.Controls.pending(state)

    session
    |> Map.merge(%{pending: pending, ready: available?(state) and is_nil(pending)})
    |> sign(identity)
    |> Map.put(:provider, state.kind)
    # The permission mode it runs in, where it says one: the machine's own
    # settings file can bypass asking, which the agent's settings then show.
    |> Map.put(:permission, state.reader.capabilities["permission"])
    |> Map.put(:diagnostics, Loopyard.Inference.Diagnostics.snapshot(state, session))
  end

  # UI and settings validation must agree even when the handshake
  # contains only the "default" alias.
  def available_models(kind, models),
    do: Loopyard.Inference.Catalog.available(integrations(kind), models)

  def selectable?(state, value) do
    is_binary(value) and
      (value == state.agent.model or
         Enum.any?(available_models(state.kind, state.models), &(&1.value == value)))
  end

  defp available?(%{phase: :ready, proc: proc, online: true, move: nil} = state)
       when is_binary(proc) do
    map_size(state.reader.pending) == 0 and map_size(state.reader.steers) == 0 and
      MapSet.size(state.reader.asks) == 0 and map_size(state.proposals) == 0
  end

  defp available?(_), do: false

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
      true -> integrations(state.kind).steering.during_turn()
    end
  end

  defp resolve(state) do
    model = state.agent.model || state.model_now
    selected = model && Enum.find(state.models, &(&1.value == model or &1.resolved == model))

    adapter = integrations(state.kind)
    caps = Map.put(state.reader.capabilities, "deferred", state.reader.steer_deferred)

    caps =
      cond do
        Map.has_key?(caps, "efforts") or not is_map(adapter[:launch_efforts]) ->
          caps

        state.phase in [:idle, :starting] ->
          levels =
            launch_efforts(adapter, model, state.reader.last_efforts, state.agent.account_id)

          Map.put(caps, "efforts", levels)

        # Older bridges accept effort changes but only send a model catalog.
        # Use a known model's levels only when neither source specifies them.
        selected != nil and is_nil(selected[:efforts]) and is_binary(model) and
            Map.has_key?(adapter.launch_efforts, model) ->
          Map.put(caps, "efforts", adapter.launch_efforts[model])

        true ->
          caps
      end

    Loopyard.Inference.Features.resolve(
      adapter,
      caps,
      selected,
      state.move != nil or state.phase == :stopping
    )
  end

  def launch_efforts(adapter, model), do: launch_efforts(adapter, model, nil, nil)

  defp launch_efforts(%{kind: kind, launch_efforts: choices}, model, last, account) do
    model = if model in [nil, "", "default"], do: choices.default_model, else: model

    case last do
      {^kind, ^account, ^model, levels} -> levels
      _ -> Map.get(choices, model, choices.fallback)
    end
  end

  defp launch_efforts(adapter, _, _, _), do: adapter.initial_efforts

  def compose(adapter, negotiated, selected, identity, draining) do
    Loopyard.Inference.Features.resolve(adapter, negotiated, selected, draining) |> sign(identity)
  end

  defp sign(session, identity) do
    token =
      {identity, session.features, session.efforts, session.draining, session.controls,
       session.catalog, session[:pending]}
      |> :erlang.term_to_binary()
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.url_encode64(padding: false)

    Map.put(session, :token, token)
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
      %{agent | session_id: nil, resume_at: nil, model: preferred_model(to), effort: nil}
    end
  end

  # Another provider: the model New agent offers first, the one its catalog
  # prefers for coding (Opus on Claude) or else its first (GPT-6.3 Astra on
  # Codex). Left empty, the CLI chose the account's own default, which on
  # Claude is Sonnet. Of the models this account is known to be given: Google
  # gives Neon to some plans only.
  defp preferred_model(nil), do: nil

  defp preferred_model(account) do
    kind = AgentVersions.kind(account)
    listed = Loopyard.Inference.Listed.models(kind, account.id)

    case Loopyard.Inference.Catalog.initial(integrations(kind), listed) do
      {_, %{value: value}} when value not in [nil, ""] -> value
      _ -> nil
    end
  end

  def rewind(agent, kind, checkpoint), do: integrations(kind).rewind.restore(agent, checkpoint)
end
