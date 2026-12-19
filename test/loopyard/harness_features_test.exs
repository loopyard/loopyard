defmodule Loopyard.Inference.HarnessFeaturesTest do
  use ExUnit.Case, async: true
  alias Loopyard.Inference.{Commands, Controls, Reader, Session}
  alias Loopyard.Transcript

  defp read(reader, message), do: Reader.read(reader, %{"k" => "out", "m" => message})

  defp compose(r, selected \\ nil, draining \\ false) do
    Session.compose(
      Session.integrations(r.provider),
      r.capabilities,
      selected,
      "process",
      draining
    )
  end

  defp response(fields) do
    %{
      "type" => "control_response",
      "response" => %{"subtype" => "success", "request_id" => "hello", "response" => fields}
    }
  end

  test "a provider without the optional modules never inherits modes or commands" do
    {r, _} =
      read(
        %Reader{provider: "fixture"},
        response(%{"commands" => [%{"name" => "review"}], "current_permission_mode" => "plan"})
      )

    assert compose(r).controls == []
    assert compose(r).command_count == 0
    assert Commands.search(r.capabilities, "/") == []
    refute :agent_messages in compose(r).features
  end

  test "Claude intersects session, speed entitlement and selected model" do
    init = %{
      "commands" => [
        %{"name" => "review", "argumentHint" => "branch", "secret" => "private"},
        %{"name" => "bad\nname"},
        %{"name" => "__internal"}
      ],
      "models" => [],
      "current_permission_mode" => "default",
      "fast_mode_state" => "off"
    }

    {r, _} = read(%Reader{}, response(init))
    session = compose(r, %{fast: true})
    assert [%{key: "permission"}, %{key: "speed"}] = session.controls
    assert [%{name: "/review", hint: "branch"}] = Commands.search(r.capabilities, "/")
    refute inspect(session) =~ "private"
    refute inspect(r.capabilities) =~ "private"
    refute Controls.choice(session, "permission", "bypassPermissions")
    assert Controls.choice(session, "permission", "acceptEdits").confirm
    assert [%{key: "permission"}] = compose(r, %{fast: false}).controls
    assert compose(r, %{features: ["tasks"]}).command_count == 0
    assert compose(r, nil, true).controls == []
    assert compose(r, nil, true).command_count == 0

    {disabled, _} =
      read(r, response(Map.put(init, "fast_mode_disabled_reason", "sdk_opt_in_required")))

    assert [%{key: "permission"}] = compose(disabled, %{fast: true}).controls
    {plan, _} = read(r, %{"type" => "system", "subtype" => "status", "permissionMode" => "plan"})
    assert hd(compose(plan).controls).value == "plan"
    refute compose(plan).token == compose(r).token

    assert {^plan, []} =
             read(plan, %{
               "type" => "system",
               "subtype" => "status",
               "permissionMode" => "default",
               "parent_tool_use_id" => "child"
             })
  end

  test "Claude acknowledgements, speed readback and per-turn command names stay scoped" do
    {r, _} =
      read(
        %Reader{},
        response(%{
          "commands" => [%{"name" => "review", "argumentHint" => "branch"}, %{"name" => "gone"}],
          "current_permission_mode" => "default",
          "models" => [],
          "fast_mode_state" => "off"
        })
      )

    session = Map.put(compose(r, %{fast: true}), :provider, r.provider)

    assert {{_, %{"request" => %{"settings" => %{"fastMode" => true}}}},
            {:control, "speed", :read_back}} = Controls.prepare(session, "speed", "on")

    {r, _} = read(r, response(%{"mode" => "plan"}))
    {r, _} = read(r, response(%{"effective" => %{"fastMode" => true}}))
    assert [%{value: "plan"}, %{value: "on"}] = compose(r, %{fast: true}).controls
    {r, _} = read(r, %{"type" => "system", "subtype" => "init", "slash_commands" => ["review"]})
    assert [%{name: "/review", hint: "branch"}] = Commands.search(r.capabilities, "/")
    child = response(%{"models" => [], "commands" => [], "current_permission_mode" => "default"})
    assert {^r, []} = read(r, Map.put(child, "parent_tool_use_id", "child"))
  end

  test "unavailable speed tiers cannot be selected and an offered ultrafast tier requires confirmation" do
    tiers = for v <- ~w(off fast ultrafast), do: %{"value" => v, "name" => v}
    controls = %{"fast-mode" => %{"value" => "off", "options" => tiers}}
    session = compose(%Reader{provider: "codex", capabilities: %{"controls" => controls}})
    assert Controls.choice(session, "fast-mode", "ultrafast").confirm
    refute Controls.choice(session, "fast-mode", "unknown")
  end

  test "an unacknowledged native command is never passed to a replacement provider" do
    sent = %{
      "k" => "in",
      "m" => Loopyard.Inference.Protocol.user("/logout"),
      "d" => true,
      "n" => 2,
      "native" => true,
      "x" => 1
    }

    {r, ops} = Reader.read(%Reader{proc: :running}, sent)
    history = Enum.reduce(ops, Transcript.new(), &Transcript.change(&2, &1))
    refute Transcript.record(history) =~ "/logout"
    exit = %{"k" => "note", "e" => "exited", "why" => "move", "n" => 4}
    {after_exit, ops} = Reader.read(r, exit)
    assert after_exit.pending == %{}
    assert Enum.any?(ops, &match?({:put, %{id: "command:2", tone: :error}}, &1))
    {taken, []} = Reader.read(r, %{"k" => "taken", "x" => 1})
    {_, ops} = Reader.read(taken, exit)
    refute Enum.any?(ops, &match?({:put, %{id: "command:2"}}, &1))
  end

  test "a peer message with uncertain delivery is never replayed" do
    entries = [
      %{"e" => "delivery", "proc" => "a.1", "ref" => "old", "result" => "delivered"},
      %{"e" => "delivery", "proc" => "a.2", "ref" => "lost", "result" => "pending"},
      %{"e" => "delivery", "proc" => "a.2", "ref" => "sent", "result" => "pending"},
      %{"e" => "delivery", "proc" => "a.2", "ref" => "sent", "result" => "delivered"}
    ]

    assert Loopyard.Inference.AgentMessages.receipts(entries, "a.2") ==
             %{"sent" => "delivered", "lost" => "unknown"}
  end

  test "an independent command snapshot survives a config update but not withdrawal or exit" do
    commands = %{
      "type" => "system",
      "subtype" => "available_commands",
      "commands" => [
        %{"name" => "status"},
        %{"name" => "$find-skills"},
        %{"name" => "$find-skills"}
      ]
    }

    {r, _} = read(%Reader{provider: "codex"}, commands)

    {r, _} =
      read(r, %{
        "type" => "system",
        "subtype" => "init",
        "agent_version" => "2.15.0",
        "capabilities" => %{"controls" => %{}}
      })

    assert compose(r).command_count == 2
    assert [%{name: "$find-skills"}] = Commands.search(r.capabilities, "/find")

    {new, _} =
      read(r, %{commands | "commands" => [%{"name" => "compact"}, %{"name" => "status"}]})

    assert compose(r).token != compose(new).token
    {none, _} = read(r, %{commands | "commands" => []})
    assert compose(none).command_count == 0
    {gone, _} = Reader.read(new, %{"k" => "note", "e" => "gone", "n" => 5})
    assert gone.capabilities == %{}
  end

  test "a noisy child cannot push the parent and its decision out of the chat window" do
    t =
      Transcript.new()
      |> Transcript.put(%{id: "head", kind: :tool})
      |> Transcript.put(%{id: "ask", child: true, kind: :permission})

    t =
      Enum.reduce(1..480, t, fn i, t ->
        Transcript.put(t, %{id: "child#{i}", child: true, kind: :text})
      end)

    t =
      t
      |> Transcript.put(%{
        id: "error",
        kind: :tool,
        child: true,
        task: nil,
        status: :error,
        images: []
      })
      |> Transcript.put(%{
        id: "image",
        kind: :tool,
        child: true,
        task: nil,
        status: :ok,
        images: ["sha"]
      })

    assert ["head", "ask", "error", "image"] == Enum.map(Transcript.conversation(t, 4), & &1.id)
    assert length(Transcript.list(t)) == 484
  end

  defp plan({r, transcript}, tool, status, parent, error \\ false) do
    tool_use = %{
      "type" => "tool_use",
      "id" => tool,
      "name" => "TodoWrite",
      "input" => %{"todos" => [%{"content" => "Check it", "status" => status}]}
    }

    tool_result = %{
      "type" => "tool_result",
      "tool_use_id" => tool,
      "content" => "ok",
      "is_error" => error
    }

    for {role, block} <- [{"assistant", tool_use}, {"user", tool_result}],
        reduce: {r, transcript} do
      {r, transcript} ->
        {r, ops} =
          read(r, %{
            "type" => role,
            "parent_tool_use_id" => parent,
            "message" => %{"id" => tool, "content" => [block]}
          })

        {r, Enum.reduce(ops, transcript, &Transcript.change(&2, &1))}
    end
  end

  test "a parent and child have separate, stable plans and a refused edit retains the old one" do
    initial = {%Reader{tasks: %{"run" => "child"}}, Transcript.new()}

    {r, transcript} =
      initial
      |> plan("a", "in_progress", nil)
      |> plan("b", "pending", "child")
      |> plan("c", "completed", nil)
      |> plan("d", "pending", nil, true)

    assert [
             %{kind: :plan, pos: 0, steps: [{_, "completed"}]},
             %{kind: :plan, parent: "child", child: true, steps: [{_, "pending"}]},
             %{kind: :tool, status: :error}
           ] = Transcript.list(transcript)

    assert Transcript.record(transcript) =~ "[completed] Check it"
    refute Transcript.record(transcript) =~ "[pending] Check it"

    {r, _} = read(r, %{"type" => "result", "subtype" => "success"})
    {_, transcript} = plan({r, transcript}, "e", "pending", nil)
    assert length(Transcript.list(transcript)) == 4
  end
end
