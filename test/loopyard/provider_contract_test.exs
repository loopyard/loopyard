defmodule Loopyard.Inference.ProviderContractTest do
  use ExUnit.Case, async: true
  alias Loopyard.Inference.{Capabilities, Reader, Session}

  defp read(reader, message), do: Reader.read(reader, %{"k" => "out", "m" => message})

  defp ask(kind, name, reason) do
    {reader, _} = Reader.read(%Reader{}, %{"k" => "note", "e" => "starting", "provider" => kind})

    read(reader, %{
      "type" => "control_request",
      "request_id" => "id",
      "request" => %{
        "subtype" => "can_use_tool",
        "tool_name" => name,
        "decision_reason_type" => reason,
        "input" => %{"recipient_kind" => "agent"}
      }
    })
  end

  test "only Claude can apply its internal routing and safety check conventions" do
    assert {_, [{:auto_answer, "id", _}]} = ask("claude", "SendMessage", nil)
    assert {_, [_, _, {:auto_answer, "id", _}]} = ask("claude", "Bash", "safetyCheck")

    assert {_, [{:put, %{kind: :question}}, {:ask, "id"}]} =
             ask("claude", "AskUserQuestion", "safetyCheck")

    for kind <- ["codex", "new"],
        {name, reason} <- [{"SendMessage", nil}, {"Bash", "safetyCheck"}] do
      assert {_, [{:put, %{kind: :permission}}, {:ask, "id"}]} = ask(kind, name, reason)
    end
  end

  test "a task keeps its provider, output rules and cancellation semantics" do
    for kind <- ["codex", "claude"] do
      frame = %{
        "type" => "system",
        "task_id" => "child",
        "tool_use_id" => "tool",
        "cancel" => true
      }

      {reader, [{:patch, _, %{task: task}}]} =
        read(%Reader{provider: kind}, Map.put(frame, "subtype", "task_started"))

      assert task.provider == kind
      assert task.cancel == (kind == "codex")
      file = "/tmp/tasks/child.output"

      {closed, [{:merge, _, :task, changes}]} =
        read(
          reader,
          Map.merge(frame, %{
            "subtype" => "task_notification",
            "output_file" => file,
            "status" => "completed"
          })
        )

      assert changes[:output_file] == if(kind == "claude", do: file)
      assert closed.open == %{}

      assert Reader.part_of?(%{kind: :tool, input: %{"task_id" => "child"}}, "tool", task) ==
               (kind == "claude")
    end
  end

  test "neither models nor handshakes grant controls and losing tasks revokes cancellation" do
    adapter = Session.integrations("codex")

    [model] =
      Capabilities.models(%{
        "models" => [%{"value" => "limited", "features" => ["cancel_task", "steer", "usage"]}]
      })

    handshake = %{"features" => ["tasks", "cancel_task", "steer", "usage"]}
    full = Session.compose(adapter, handshake, nil, "proc", false)
    limited = Session.compose(adapter, handshake, model, "proc", false)
    assert full.features == [:tasks, :cancel_task, :usage]
    assert limited.features == [:usage]
    refute full.token == limited.token
  end

  test "registered wire adapters own initialization and request encoding" do
    for kind <- ["claude", "codex"] do
      {_, %{"request" => request}} = Session.initialize(kind)
      assert Map.has_key?(request, "hooks") == (kind == "claude")
      {id, message} = Session.request(kind, {:model, "next"})

      assert {:ok, %{"request_id" => ^id, "request" => %{"model" => "next"}}} =
               Session.decode(kind, Session.encode(kind, message, "proc"))
    end
  end
end
