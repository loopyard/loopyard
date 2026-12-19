defmodule Loopyard.Inference.Diagnostics do
  @moduledoc "Only connection state and feature metadata may leave the process."
  alias Loopyard.Inference.{IntegrationHealth.Tools, Providers, Recovery}

  def snapshot(%{integration_down: down} = state, session) do
    adapter = Providers.fetch(state.kind)
    caps = state.reader.capabilities

    tools =
      cond do
        !state.proc or session.draining -> :inactive
        not state.online -> :offline
        state.repair not in [nil, :deferred] -> :repairing
        MapSet.member?(down, Tools) -> :down
        state.tools_connected == true -> :connected
        true -> :unknown
      end

    action = if tools == :down, do: Recovery.action(state, session)

    %{
      phase: state.phase,
      online: state.online,
      cli: adapter.cli,
      version: version(state.version_now || caps["version"]),
      tools: tools,
      restart_hint:
        state.phase in [:ready, :working] and not session.draining and
          adapter[:controls] != nil and not Map.has_key?(caps, "controls") and
          not Map.has_key?(caps, "permission") and not Map.has_key?(caps, "command_digest"),
      delayed: state.delayed != nil,
      repair:
        case action do
          :targeted -> %{confirm: nil}
          {:command, _, confirm} -> %{confirm: confirm}
          _ -> nil
        end
    }
  end

  def snapshot(_, _), do: nil

  defp version(v) when is_binary(v) and byte_size(v) <= 48 do
    if Regex.match?(~r/\Av?[0-9]+(?:\.[0-9]+){1,3}(?:[-+][a-zA-Z0-9.-]+)?\z/, v), do: v
  end

  defp version(_), do: nil
end
