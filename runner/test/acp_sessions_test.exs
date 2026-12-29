defmodule LoopyardRunner.Acp.SessionsTest do
  use ExUnit.Case, async: true
  alias LoopyardRunner.Acp.Translate

  defp root,
    do: %Translate{harness: LoopyardRunner.Acp.Codex.harness(), ready: true, session: "root"}

  defp update(t, sid, u),
    do:
      Translate.from_agent(t, %{
        "method" => "session/update",
        "params" => %{"sessionId" => sid, "update" => u}
      })

  defp state(t, parent, child, state),
    do:
      update(t, parent, %{
        "sessionUpdate" => "subagent_update",
        "sessionId" => child,
        "state" => state
      })

  defp start(t, parent, child) do
    {t, [{:loopyard, head}, {:loopyard, task}]} = state(t, parent, child, %{"state" => "running"})
    assert task["subtype"] == "task_started"

    assert head["parent_tool_use_id"] ==
             if(parent == "root", do: nil, else: t.children[parent].key)

    {t, task["task_id"]}
  end

  test "delayed image reads retain the child that owns the step" do
    {t, key} = start(root(), "root", "child")
    path = "Inbox 📨.png"

    call = %{
      "sessionUpdate" => "tool_call",
      "toolCallId" => "shot",
      "kind" => "read",
      "name" => "view_image",
      "status" => "completed",
      "rawInput" => %{"path" => path},
      "locations" => [%{"path" => path}],
      "content" => [
        %{"type" => "content", "content" => %{"type" => "resource_link", "uri" => path}}
      ]
    }

    assert {_, [{:loopyard, step}, {:view_image, id, ^path, ^key}]} = update(t, "child", call)
    assert step["parent_tool_use_id"] == key
    assert [%{"id" => ^id}] = step["message"]["content"]
  end

  test "parallel and nested runs isolate tools, messages, configuration, usage and terminal states" do
    {t, a} = start(root(), "root", "a")
    {t, b} = start(t, "root", "b")
    {t, c} = start(t, "a", "c")
    assert {^t, []} = state(t, "root", "b", %{"state" => "running"})

    tool = %{
      "sessionUpdate" => "tool_call",
      "toolCallId" => "same",
      "kind" => "execute",
      "title" => "pwd"
    }

    {t, [{:loopyard, left}]} = update(t, "a", tool)
    {t, [{:loopyard, right}]} = update(t, "b", tool)
    assert left["parent_tool_use_id"] == a
    assert right["parent_tool_use_id"] == b
    refute left["message"]["content"] == right["message"]["content"]
    assert t.tools == %{}
    {t, []} = update(t, "c", %{"sessionUpdate" => "config_option_update", "configOptions" => []})
    {t, []} = update(t, "c", %{"sessionUpdate" => "usage_update", "used" => 1, "size" => 200})
    assert t.usage == nil

    text = %{
      "sessionUpdate" => "agent_message_chunk",
      "content" => %{"type" => "text", "text" => "hello"}
    }

    {t, [{:loopyard, %{"parent_tool_use_id" => ^c}}]} = update(t, "c", text)

    {t, [{:loopyard, %{"parent_tool_use_id" => ^c}}, _, {:loopyard, done}]} =
      state(t, "a", "c", %{
        "state" => "idle",
        "stopReason" => "end_turn",
        "usage" => %{"totalTokens" => 98}
      })

    assert done["status"] == "completed" and done["usage"]["total_tokens"] == 98
    assert {^t, []} = update(t, "c", text)

    {t, out} =
      state(t, "root", "a", %{
        "state" => "idle",
        "stopReason" => "error",
        "error" => %{"message" => "oops"}
      })

    assert {:loopyard, %{"status" => "failed", "summary" => "oops"}} = List.last(out)
    {t, out} = state(t, "root", "b", %{"state" => "idle", "stopReason" => "cancelled"})
    assert {:loopyard, %{"status" => "stopped"}} = List.last(out)
    {_, new} = start(t, "root", "a")
    refute new == a
  end

  defp set_option(t, key, value) do
    Translate.from_loopyard(t, %{
      "type" => "control_request",
      "request_id" => "request",
      "request" => %{"subtype" => "set_session_option", "key" => key, "value" => value}
    })
  end

  test "a root session owns its commands and settings, including withdrawals" do
    commands = %{
      "sessionUpdate" => "available_commands_update",
      "availableCommands" => [
        %{"name" => "review", "input" => %{"hint" => "instructions"}, "_meta" => "private"}
      ]
    }

    {t, []} =
      update(
        %Translate{
          harness: LoopyardRunner.Acp.Codex.harness(),
          calls: %{1 => :session},
          opts: %{cwd: "/tmp"}
        },
        "root",
        commands
      )

    {t, [{:loopyard, _}, {:loopyard, frame}]} =
      Translate.from_agent(t, %{"id" => 1, "result" => %{"sessionId" => "root"}})

    assert [%{"name" => "review", "hint" => "instructions"} = cmd] = frame["commands"]
    refute Map.has_key?(cmd, "_meta")
    {t, _} = start(t, "root", "child")
    assert {^t, []} = update(t, "child", commands)

    assert {^t, []} =
             update(t, "child", %{
               "sessionUpdate" => "current_mode_update",
               "currentModeId" => "unsafe"
             })

    assert {^t, [{:loopyard, %{"commands" => []}}]} =
             update(t, "root", %{commands | "availableCommands" => []})

    change = %{
      "sessionUpdate" => "config_option_update",
      "configOptions" => [
        %{
          "id" => "fast-mode",
          "type" => "select",
          "currentValue" => "off",
          "options" => [
            %{"name" => "Fast", "value" => "fast"},
            %{"name" => "Standard", "value" => "off"}
          ]
        }
      ]
    }

    {t, [{:loopyard, frame}]} = update(t, "root", change)
    assert frame["capabilities"]["controls"]["fast-mode"]["value"] == "off"

    assert {^t, [{:loopyard, %{"response" => %{"subtype" => "error"}}}]} =
             set_option(t, "fast-mode", "bad")

    {t, [{:agent, req}]} = set_option(t, "fast-mode", "fast")
    assert req["method"] == "session/set_config_option"
    assert req["params"] == %{"sessionId" => "root", "configId" => "fast-mode", "value" => "fast"}
    {t, _} = update(t, "root", %{change | "configOptions" => []})

    {t, [{:loopyard, %{"response" => %{"subtype" => "error"}}}, {:loopyard, frame}]} =
      Translate.from_agent(t, %{
        "id" => req["id"],
        "result" => Map.take(change, ["configOptions"])
      })

    assert frame["capabilities"]["controls"] == %{}

    assert {^t, [{:loopyard, %{"response" => %{"subtype" => "error"}}}]} =
             set_option(t, "fast-mode", "fast")
  end

  test "mode-only sessions use set_mode, reflect external switches and handle refusal" do
    modes = %{
      "currentModeId" => "read-only",
      "availableModes" => [
        %{"id" => "read-only", "name" => "Read-only"},
        %{"id" => "agent", "name" => "Auto review"}
      ]
    }

    t = LoopyardRunner.Acp.Settings.open(root(), %{"modes" => modes})
    {t, [{:agent, req}]} = set_option(t, "mode", "agent")
    assert req["method"] == "session/set_mode"
    assert req["params"] == %{"modeId" => "agent", "sessionId" => "root"}

    {t, [{:loopyard, %{"response" => %{"subtype" => "error"}}}]} =
      Translate.from_agent(t, %{"id" => req["id"], "error" => %{"message" => "no"}})

    assert t.config["mode"] == "read-only"

    {_, [{:loopyard, frame}]} =
      update(t, "root", %{"sessionUpdate" => "current_mode_update", "currentModeId" => "agent"})

    assert frame["capabilities"]["controls"]["mode"]["value"] == "agent"
  end

  defp form(sid, secret) do
    field = %{
      "title" => "Where?",
      "type" => "string",
      "oneOf" => [%{"const" => "Here"}, %{"const" => "None of the above"}],
      "_meta" => %{"codex" => %{"isSecret" => secret}}
    }

    note = %{
      "type" => "string",
      "_meta" => %{"codex" => %{"role" => "user_note", "questionId" => "place"}}
    }

    %{
      "method" => "elicitation/create",
      "id" => 41,
      "params" => %{
        "sessionId" => sid,
        "mode" => "form",
        "requestedSchema" => %{
          "type" => "object",
          "properties" => %{"place" => field, "note" => note}
        }
      }
    }
  end

  defp answer(t, rid),
    do:
      Translate.from_loopyard(t, %{
        "type" => "control_response",
        "response" => %{
          "request_id" => rid,
          "response" => %{
            "behavior" => "allow",
            "updatedInput" => %{"answers" => %{"Where?" => "There"}}
          }
        }
      })

  test "questions return the original schema keys once, reject secrets and expire with their child" do
    t = root()

    assert {^t, [{:agent, %{"result" => %{"action" => "cancel"}}}]} =
             Translate.from_agent(t, form("root", true))

    {t, key} = start(t, "root", "child")
    {t, [{:loopyard, ask}]} = Translate.from_agent(t, form("child", false))
    assert ask["request"]["parent_tool_use_id"] == key

    {t,
     [
       {:agent,
        %{
          "id" => 41,
          "result" => %{
            "action" => "accept",
            "content" => %{"note" => "There", "place" => "None of the above"}
          }
        }}
     ]} = answer(t, ask["request_id"])

    assert {^t, []} = answer(t, ask["request_id"])
    {t, [{:loopyard, again}]} = Translate.from_agent(t, form("child", false))
    {t, out} = state(t, "root", "child", %{"state" => "unknown"})

    assert {:loopyard, %{"type" => "control_cancel_request", "request_id" => again["request_id"]}} in out

    assert {^t, []} = answer(t, again["request_id"])
  end

  test "a descendant can finish after its parent, with an independent task history" do
    {t, _} = start(root(), "root", "a")
    {t, key} = start(t, "a", "c")
    {t, _} = state(t, "root", "a", %{"state" => "idle", "stopReason" => "end_turn"})
    {t, out} = state(t, "a", "c", %{"state" => "idle", "stopReason" => "end_turn"})
    assert {:loopyard, %{"task_id" => ^key, "status" => "completed"}} = List.last(out)
    assert t.children == %{}
  end

  test "config changes remove unsupported effort and a withdrawn question cannot be answered" do
    {t, [{:loopyard, ask}]} = Translate.from_agent(root(), form("root", false))

    {t, [{:loopyard, %{"type" => "control_cancel_request"}}]} =
      Translate.from_agent(t, %{"method" => "$/cancelRequest", "params" => %{"id" => 41}})

    assert {^t, []} = answer(t, ask["request_id"])

    config = %{
      "sessionUpdate" => "config_option_update",
      "configOptions" => [%{"id" => "model", "currentValue" => "other"}]
    }

    {_, [{:loopyard, %{"model" => "other", "capabilities" => %{"efforts" => []}}}]} =
      update(%{t | efforts: ["high"]}, "root", config)
  end
end
