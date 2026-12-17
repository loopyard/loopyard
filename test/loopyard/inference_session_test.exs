defmodule Loopyard.Inference.SessionTest do
  use ExUnit.Case, async: true
  alias Loopyard.Agent
  alias Loopyard.Inference.{Handoff, Session}

  test "only a compatible session forks at a message checkpoint" do
    agent = %Agent{session_id: "current", resume_at: "older", model: "chosen"}
    checkpoint = %{session: "current", at: "point"}

    assert %{session_id: "current", resume_at: "point"} =
             Session.rewind(agent, "claude", checkpoint)

    for {kind, before} <- [
          {"codex", checkpoint},
          {"claude", %{checkpoint | session: "previous"}},
          {"claude", %{checkpoint | at: nil}}
        ] do
      assert %{session_id: nil, resume_at: nil, model: "chosen"} =
               Session.rewind(agent, kind, before)
    end
  end

  test "handoff instructions work in either direction" do
    refute Handoff.drain_prompt() =~ "Claude"

    for reason <- [:cut, :drained, :refused, :between] do
      prompt = Handoff.continue_prompt(reason, [], ["tests"])
      refute prompt =~ "Claude"
      assert prompt =~ "tests"
    end
  end
end
