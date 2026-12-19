defmodule LoopyardRunner.CodexApprovalsTest do
  use ExUnit.Case, async: true
  alias LoopyardRunner.Acp.CodexApprovals

  test "only Loopyard moves to timed Codex config, retaining other settings" do
    local = %{
      "name" => "loopyard",
      "command" => "runner",
      "args" => ["--agent", "a"],
      "env" => [%{"name" => "A", "value" => "b"}]
    }

    other = %{"name" => "other"}

    inherited =
      JSON.encode!(%{"model" => "m", "mcp_servers" => %{"keep" => %{"command" => "keep"}}})

    assert {[^other], [{~c"CODEX_CONFIG", config}]} =
             CodexApprovals.configure([local, other], [], inherited)

    assert %{
             "model" => "m",
             "mcp_servers" => %{
               "keep" => %{"command" => "keep"},
               "loopyard" => %{
                 "command" => "runner",
                 "args" => ["--agent", "a"],
                 "env" => %{"A" => "b", "LOOPYARD_TIMED_APPROVALS" => "1"},
                 "tool_timeout_sec" => 1800
               }
             }
           } = JSON.decode!(List.to_string(config))

    assert {[^local], []} = CodexApprovals.configure([local], [], "bad")
  end

  test "deadlines survive replay and cannot be extended with future timestamps" do
    assert CodexApprovals.deadline(%{}, 0) == 270_000
    assert CodexApprovals.deadline(%{"approval_started_at" => 10}, 100) == 1_740_010
    assert CodexApprovals.deadline(%{"approval_started_at" => 100}, 10) == 1_740_010
  end
end
