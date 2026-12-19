defmodule Loopyard.Inference.SessionTest do
  use ExUnit.Case, async: true
  alias Loopyard.Agent
  alias Loopyard.Inference.{Handoff, Session}

  test "a reconnected bridge with a model catalog but no effort list keeps known levels" do
    alias Loopyard.Inference.{Capabilities, Reader}
    model = "gpt-6.3-astra"
    init = %{"type" => "system", "subtype" => "init", "model" => model}
    catalog = %{"models" => [%{"value" => model, "displayName" => "Astra"}]}

    reply = %{
      "type" => "control_response",
      "response" => %{"request_id" => "1", "response" => catalog}
    }

    reader =
      Enum.reduce([init, reply], %Reader{provider: "codex"}, fn m, r ->
        elem(Reader.read(r, %{"k" => "out", "m" => m}), 0)
      end)

    [selected] = models = Capabilities.models(reader.capabilities)

    for phase <- [:ready, :working] do
      state = %{
        agent: %Agent{id: "id", account_id: "a"},
        kind: "codex",
        reader: reader,
        phase: phase,
        models: models,
        model_now: model,
        move: nil,
        proc: "proc"
      }

      assert "persistent" in Session.snapshot(state).efforts
      assert Session.snapshot(%{state | models: []}).efforts == []

      assert Session.snapshot(%{state | models: [%{selected | efforts: ["future"]}]}).efforts == [
               "future"
             ]

      assert Session.snapshot(%{state | models: [%{selected | efforts: []}]}).efforts == []

      for levels <- [[], ["low"]] do
        assert Session.snapshot(put_in(state.reader.capabilities["efforts"], levels)).efforts ==
                 levels
      end

      assert Session.snapshot(%{
               state
               | model_now: "other",
                 models: [%{selected | value: "other"}]
             }).efforts == []

      assert Session.snapshot(%{state | phase: :stopping}).efforts == []
    end
  end

  test "stopped agents reuse only matching effort choices without reviving live controls" do
    alias Loopyard.Inference.Reader
    model = "gpt-6.3-astra"

    for levels <- [[], ["low", "high"], ["low", "future"]] do
      entries = [
        %{"k" => "note", "e" => "starting", "provider" => "codex", "i" => 1},
        %{"k" => "note", "e" => "started", "account" => "a", "n" => 1},
        %{
          "k" => "out",
          "m" => %{
            "type" => "system",
            "subtype" => "init",
            "model" => model,
            "capabilities" => %{"steering" => true, "efforts" => levels}
          }
        },
        %{"k" => "note", "e" => "exited", "why" => "stop", "n" => 2}
      ]

      reader = Enum.reduce(entries, %Reader{}, fn e, r -> elem(Reader.read(r, e), 0) end)
      agent = %Agent{id: "id", account_id: "a", model: model}

      state = %{
        agent: agent,
        kind: "codex",
        reader: reader,
        phase: :idle,
        models: [],
        model_now: nil,
        move: nil,
        proc: nil
      }

      assert Session.snapshot(state).efforts == levels
      assert Session.snapshot(%{state | agent: %{agent | model: nil}}).efforts == levels
      assert reader.capabilities == %{}

      assert "persistent" in Session.snapshot(%{state | agent: %{agent | account_id: "b"}}).efforts

      assert Session.snapshot(%{state | agent: %{agent | model: "gpt-6.2-sol"}}).efforts ==
               ~w(low medium high xhigh)
    end
  end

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
