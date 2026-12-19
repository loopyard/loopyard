defmodule Loopyard.TestProvider do
  @moduledoc false
  @behaviour Loopyard.Inference.Harness
  @behaviour Loopyard.Inference.Launcher
  @behaviour Loopyard.Inference.Credentials

  def registration do
    Loopyard.Inference.Harness.compose(
      %{
        kind: "fixture",
        account: "fixture",
        name: "Fixture",
        maker: "Local",
        cli: "Fixture",
        credentials: __MODULE__,
        launch: __MODULE__,
        models: [%{value: "fixture-model", title: "Fixture Model", line: "Offline"}],
        wire: Loopyard.Inference.StreamJSON
      },
      []
    )
  end

  def parse("fixture-token"), do: {:ok, "fixture-token", nil}
  def parse(_), do: {:error, "Invalid fixture credential."}
  def current_version(_), do: nil

  def launch(agent, "fixture-token", _, _, _, _) do
    script = ~S"""
    echo '{"type":"system","subtype":"init","model":"fixture-model","session_id":"fixture-session"}'
    while IFS= read -r line; do
      case "$line" in
        *'"type":"user"'*'unsupported question'*|*'unsupported question'*'"type":"user"'*)
          echo '{"type":"control_request","request_id":"q","request":{"subtype":"can_use_tool","tool_name":"AskUserQuestion","input":{"questions":[{"question":"Which?"}]}}}'
          ;;
        *'"behavior":"deny"'*)
          echo '{"type":"assistant","message":{"id":"denied","content":[{"type":"text","text":"Question declined"}]}}'
          echo '{"type":"result","subtype":"success","is_error":false,"queued_turn_count":0,"terminal_reason":"completed"}'
          ;;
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
