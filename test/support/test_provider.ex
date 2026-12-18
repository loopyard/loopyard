defmodule Loopyard.TestProvider do
  @moduledoc false
  @behaviour Loopyard.Inference.Launcher
  @behaviour Loopyard.Inference.Credentials

  def registration do
    %{
      kind: "fixture",
      account: "fixture",
      name: "Fixture",
      maker: "Local",
      cli: "Fixture",
      sign_in: nil,
      credentials: __MODULE__,
      pricing: :tokens,
      launch: __MODULE__,
      models: [%{value: "fixture-model", title: "Fixture Model", line: "Offline"}],
      wire: Loopyard.Inference.StreamJSON,
      approvals: Loopyard.Inference.Approvals.Manual,
      tasks: Loopyard.Inference.Tasks.None,
      rewind: :rebuild,
      features: [],
      checks: []
    }
  end

  def parse("fixture-token"), do: {:ok, "fixture-token", nil}
  def parse(_), do: {:error, "Invalid fixture credential."}
  def current_version(_), do: nil

  def launch(agent, "fixture-token", _, _, _, _) do
    script = ~S"""
    echo '{"type":"system","subtype":"init","model":"fixture-model","session_id":"fixture-session"}'
    while IFS= read -r line; do
      case "$line" in
        *'"type":"user"'*)
          echo '{"type":"assistant","message":{"id":"reply","content":[{"type":"text","text":"Fixture answered"}]}}'
          echo '{"type":"result","subtype":"success","usage":{"input_tokens":7,"output_tokens":3},"is_error":false,"queued_turn_count":0,"terminal_reason":"completed"}'
          ;;
      esac
    done
    """

    %{cmd: "/bin/sh", args: ["-c", script], cwd: agent.folder, env: %{}}
  end
end
