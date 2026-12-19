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

  test "Codex keeps only a completed turn boundary in the matching session" do
    alias Loopyard.Inference.Reader
    agent = %Agent{session_id: "s", account_id: "a"}

    done = %{
      "type" => "result",
      "session_id" => "s",
      "checkpoint" => "after:t1",
      "is_error" => false
    }

    {r, _} = Reader.read(%Reader{provider: "codex", session: "s"}, %{"k" => "out", "m" => done})

    entry = %{
      "k" => "in",
      "n" => 2,
      "m" => %{"type" => "user", "message" => %{"content" => "next"}}
    }

    {r, [{:put, item} | _]} = Reader.read(r, entry)
    fork = Session.rewind(agent, "codex", item.before)
    assert fork.resume_at == "after:t1"

    spec =
      Loopyard.Codex.start_spec(
        fork,
        "fixture",
        "/h",
        %{"command" => "runner", "args" => []},
        {nil, "p"},
        nil
      )

    assert Enum.join(spec.args, " ") =~ "--resume s --fork-at after:t1"
    {_, [{:put, steer} | _]} = Reader.read(r, Map.put(entry, "n", 3))
    assert Session.rewind(agent, "codex", steer.before).session_id == nil
    assert Session.rewind(%{agent | session_id: "other"}, "codex", item.before).session_id == nil
  end

  test "handoff instructions work in either direction" do
    refute Handoff.drain_prompt() =~ "Claude"

    for reason <- [:cut, :drained, :refused, :between] do
      prompt = Handoff.continue_prompt(reason, [], ["tests"])
      refute prompt =~ "Claude"
      assert prompt =~ "tests"
    end
  end

  test "a minimal launcher gets no optional controls, even if the model advertises effort" do
    empty = Session.compose(%{features: []}, %{"efforts" => ["low"]}, nil, "id", false)
    assert empty.features == [] and empty.efforts == []
    adapter = Session.integrations("claude")
    limited = Session.compose(adapter, %{}, %{efforts: ["low"]}, "id", false)
    assert limited.efforts == ["low"]
    unsupported = Session.compose(adapter, %{"efforts" => ["high"]}, %{efforts: []}, "id", false)
    assert unsupported.efforts == []

    {agent, nil} =
      LoopyardWeb.Models.for_session(%{
        session: unsupported,
        agent: %Agent{effort: "high"},
        effort_now: "high"
      })

    assert agent.effort == nil
    draining = Session.compose(adapter, %{}, nil, "id", true)
    assert draining.features == []
    assert limited.token != draining.token
  end

  test "reused wire ids in separate processes never address the same approval" do
    request = %{"type" => "control_request", "request_id" => "1"}
    first = Session.incoming(request, "agent.1")
    second = Session.incoming(request, "agent.2")
    refute first == second
    reply = %{"type" => "control_response", "response" => %{"request_id" => second["request_id"]}}
    assert Session.outgoing(reply, "agent.2")["response"]["request_id"] == "1"
    assert Session.outgoing(reply, "agent.1") == reply
  end
end
