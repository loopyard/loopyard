defmodule Loopyard.Inference.Recovery do
  @moduledoc """
  Reconnect a tool transport only. A repair must never resend a request
  (including an approval) or cancel a turn. Only a targeted, noninteractive
  repair can be attempted without a person's action.
  """
  alias Loopyard.Inference.{Providers, IntegrationHealth.Tools, Session}

  @callback action(map(), map()) :: :targeted | {:command, binary(), binary()} | nil

  @callback request() :: {binary(), map()}
  @optional_callbacks request: 0

  # The runner announces changes only. After an agent process restarts,
  # reconcile with the last fresh report from that exact machine and CLI.
  def restore(%{online: true, proc: proc, agent: %{machine_id: machine}} = state)
      when is_binary(proc) do
    cutoff = Loopyard.now() - 30_000

    case Loopyard.Vitals.agent(state.id) do
      %{machine: ^machine, proc: ^proc, now: true, at: at, tools_connected: connected}
      when is_boolean(connected) and at > cutoff ->
        GenServer.cast(self(), {:tools_status, machine, proc, connected})

      _ ->
        :ok
    end
  end

  def restore(_), do: :ok

  def action(state, session) do
    module = Providers.fetch(state.kind)[:recovery]

    if module && MapSet.member?(state.integration_down, Tools) && !state.repair &&
         state.move == nil && state.stopping == nil && map_size(state.reader.open) == 0 do
      module.action(state.reader.capabilities, session)
    end
  end

  def transition(state, Tools, :recovered) do
    %{
      state
      | repair: nil,
        # A successful call clears the warning. It cannot promise that an
        # older runner will report the next disconnect.
        tools_connected: if(is_boolean(state.tools_connected), do: true),
        requests: Map.delete(state.requests, state.repair)
    }
  end

  def transition(state, _, _), do: state

  def connection(state, false) do
    if state.tools_connected != false and is_nil(state.repair),
      do: Process.send_after(self(), {:repair_tools, state.proc}, 2_000)

    %{state | tools_connected: false}
  end

  def connection(state, true), do: %{state | tools_connected: true}

  def automatic(state) do
    module = Providers.fetch(state.kind)[:recovery]
    session = Session.snapshot(state)

    cond do
      !is_nil(state.repair) or is_nil(module) or not MapSet.member?(state.integration_down, Tools) ->
        :skip

      module.action(state.reader.capabilities, session) != :targeted ->
        :skip

      not session.ready or map_size(state.reader.open) != 0 ->
        :defer

      true ->
        :attempt
    end
  end

  # Retry once after a turn, pending question or permission clears.
  def resume(%{repair: :deferred, phase: :ready, online: true} = state) do
    if map_size(state.reader.open) == 0 and Session.snapshot(state).ready do
      send(self(), {:repair_tools, state.proc})
      %{state | repair: nil}
    else
      state
    end
  end

  def resume(state), do: state
end
