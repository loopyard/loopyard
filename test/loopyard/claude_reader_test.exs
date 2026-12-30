defmodule Loopyard.Inference.ReaderTest do
  # Against captures of the real CLI (2.1.329), cleaned of anything personal.
  use ExUnit.Case, async: true

  alias Loopyard.{Artifacts, Transcript}
  alias Loopyard.Inference.Reader

  test "the models a process listed are still offered after a restart that lost its list" do
    models = [%{"value" => "gpt-x", "displayName" => "X"}, %{"value" => "gpt-y"}]

    start =
      &%{"k" => "note", "e" => "starting", "i" => &1, "provider" => "codex", "resume" => true}

    hello = fn models ->
      %{
        "k" => "out",
        "m" => %{"type" => "system", "subtype" => "init", "capabilities" => %{"models" => models}}
      }
    end

    exited = %{"k" => "note", "e" => "exited", "status" => 0, "why" => "stop"}

    read = fn r, entries ->
      Enum.reduce(entries, r, fn e, r -> r |> Reader.read(e) |> elem(0) end)
    end

    r = read.(%Reader{}, [start.(1), hello.(models)])
    assert [%{value: "gpt-x", name: "X"}, %{value: "gpt-y"}] = Reader.models(r)

    # Stopped, then started again, and the new process's list never arrived.
    r = read.(r, [exited, start.(2)])
    assert r.capabilities["models"] == nil
    assert [%{value: "gpt-x"}, %{value: "gpt-y"}] = Reader.models(r)

    # A process that does list them replaces the old list.
    r = read.(r, [hello.([%{"value" => "gpt-z"}])])
    assert [%{value: "gpt-z"}] = Reader.models(r)

    # Another provider's list is not offered for this one.
    r = read.(r, [exited, %{start.(3) | "provider" => "claude"}])
    assert [] = Reader.models(r)
  end

  test "streaming a reused message id appends in replay order without overwriting earlier replies" do
    final = fn text ->
      %{
        "k" => "out",
        "m" => %{
          "type" => "assistant",
          "message" => %{
            "id" => "acp-msg-s-1",
            "content" => [%{"type" => "text", "text" => text}]
          }
        }
      }
    end

    delta = fn text ->
      %{
        "k" => "out",
        "m" => %{
          "type" => "stream_event",
          "api_message_id" => "acp-msg-s-1",
          "event" => %{
            "type" => "content_block_delta",
            "index" => 0,
            "delta" => %{"type" => "text_delta", "text" => text}
          }
        }
      }
    end

    transcript = fn events ->
      Enum.reduce(events, {%Reader{}, Transcript.new()}, fn e, {r, t} ->
        {r, ops} = Reader.read(r, e)
        {r, Enum.reduce(ops, t, &Transcript.change(&2, &1))}
      end)
      |> elem(1)
      |> Transcript.list()
    end

    live = [final.("First"), delta.("Sec"), delta.("ond")]

    assert [%{text: "First", streaming: false}, %{text: "Second", streaming: true}] =
             transcript.(live)

    assert transcript.(live ++ [final.("Second")]) ==
             transcript.([final.("First"), final.("Second")])
  end

  @fixtures Path.expand("../fixtures/claude", __DIR__)

  # Read a capture the way an agent's server records and reads it.
  defp read(name) do
    agent = "fx" <> name

    entries =
      [@fixtures, name <> ".jsonl"]
      |> Path.join()
      |> File.stream!()
      |> Enum.with_index(1)
      |> Enum.map(fn {line, n} ->
        case Jason.decode!(line) do
          %{"dir" => "out", "msg" => msg} ->
            %{"k" => "out", "n" => n, "t" => n * 1_000, "m" => Artifacts.externalize(agent, msg)}

          %{"dir" => "in", "msg" => msg} ->
            %{"k" => "in", "n" => n, "t" => n * 1_000, "d" => true, "m" => msg}
        end
      end)

    {reader, transcript, ops} =
      Enum.reduce(entries, {%Reader{}, Transcript.new(), []}, fn entry,
                                                                 {reader, transcript, all} ->
        {reader, ops} = Reader.read(reader, entry)
        {reader, Enum.reduce(ops, transcript, &Transcript.change(&2, &1)), all ++ ops}
      end)

    %{
      agent: agent,
      entries: entries,
      reader: reader,
      items: Transcript.list(transcript),
      ops: ops
    }
  end

  defp kind(result, kind), do: Enum.filter(result.items, &(&1.kind == kind))

  test "a permission says why Claude Code asks, when it says" do
    {_, ops} =
      Reader.read(%Reader{}, %{
        "k" => "out",
        "m" => %{
          "type" => "control_request",
          "request_id" => "r9",
          "request" => %{
            "subtype" => "can_use_tool",
            "tool_name" => "Bash",
            "input" => %{"command" => "rm -f $S/*"},
            "decision_reason" => "Dangerous rm operation on possibly-empty variable path: $S/*"
          }
        }
      })

    assert Enum.any?(
             ops,
             &match?({:put, %{kind: :permission, reason: "Dangerous rm operation" <> _}}, &1)
           )
  end

  test "several turns over one process: what was said, the session, the model, the limits" do
    result = read("turns")

    assert [%{text: "Reply with exactly: one"} | _] = users = kind(result, :user)
    assert length(users) == 4
    assert "one" in Enum.map(kind(result, :text), & &1.text)

    assert Enum.any?(result.ops, &match?({:session, <<_::binary-size(36)>>}, &1))
    assert {:model, "claude-haiku-5-5"} in result.ops

    assert Enum.any?(
             result.ops,
             &match?(
               {:limits, %{"status" => "allowed", "unifiedWindows" => %{"seven_day" => _}}},
               &1
             )
           )

    assert Enum.any?(result.ops, &match?({:response, _, "success", %{"models" => [_ | _]}}, &1))
    assert Enum.any?(result.ops, &match?({:meter, %{window: 1_000_000}}, &1))
  end

  test "text that streamed in and the finished message are one item, not two" do
    result = read("turns")
    texts = kind(result, :text)

    finished =
      for %{"k" => "out", "m" => %{"type" => "assistant", "message" => %{"content" => content}}} <-
            result.entries,
          %{"type" => "text"} <- content,
          do: 1

    assert length(texts) == length(finished)
    refute Enum.any?(texts, & &1.streaming)
  end

  test "an interrupt closes the turn and says so" do
    result = read("turns")
    assert Enum.any?(kind(result, :note), &(&1.text == "Interrupted."))
    assert {:turn, :closed} == List.last(Enum.filter(result.ops, &match?({:turn, _}, &1)))
    refute result.reader.turn_open
  end

  test "permission requests become cards that record what was decided" do
    result = read("permission")

    assert [
             %{
               tool: "Bash",
               status: :allowed,
               description: "Write perm_ok.txt with a single character"
             },
             %{tool: "Bash", status: :denied}
           ] =
             kind(result, :permission)

    assert [%{name: "Bash", status: :ok}, %{name: "Bash", status: :error}] = kind(result, :tool)
    assert MapSet.size(result.reader.asks) == 0
  end

  test "a question is a card, not a tool row, and keeps its answer" do
    result = read("question")

    assert [
             %{
               status: :answered,
               answers: %{"Which color do you prefer?" => "Blue"},
               questions: [%{"options" => [_, _]}]
             }
           ] =
             kind(result, :question)

    refute Enum.any?(kind(result, :tool), &(&1.name == "AskUserQuestion"))
  end

  test "an image Claude read is moved out to a file and shown with the tool that read it" do
    result = read("image")

    assert [%{name: "Read", status: :ok, images: [%{sha: sha, media_type: "image/png"}]}] =
             kind(result, :tool)

    assert {:ok, path, "image/png"} = Artifacts.find(result.agent, sha)
    assert <<0x89, "PNG", _::binary>> = File.read!(path)

    # Neither copy of the image the CLI sends is left in the record.
    refute Jason.encode!(result.entries) =~ "iVBORw0KGgo"
  end

  test "a sub-agent shows under the call that started it, with how it ended" do
    result = read("subagent")

    assert %{
             id: "t:" <> tool,
             task: %{status: "completed", summary: "17*3 = 51", type: "general-purpose"}
           } =
             Enum.find(kind(result, :tool), & &1.task)

    assert Enum.any?(result.items, &(&1[:parent] == tool))

    # Its own page shows what it was asked, how long it took and what it used.
    %{task: task} = Enum.find(kind(result, :tool), & &1.task)
    assert task.prompt =~ "Compute 17*3"
    assert is_integer(task.at) and is_integer(task.ended) and task.ended >= task.at
    assert %{"total_tokens" => 15674} = task.usage
    assert Enum.filter(result.items, &Reader.part_of?(&1, tool, task)) != []

    # Once over it is no longer among what is going on.
    assert Reader.going(result.reader) == []
  end

  test "a sub-agent at work says what it is at and how much it has done" do
    result = read("subagent")
    line = &%{"k" => "out", "t" => 1_000, "m" => Map.put(&1, "type", "system")}

    progress = %{
      "subtype" => "task_progress",
      "description" => "Running the tests",
      "last_tool_name" => "Bash",
      "usage" => %{"tool_uses" => 12, "total_tokens" => 4_000}
    }

    started = Enum.find(result.entries, &(&1["m"]["subtype"] == "task_started"))
    {reader, _} = Reader.read(%Reader{provider: "claude"}, started)
    task = started["m"]["task_id"]
    tool = "t:" <> started["m"]["tool_use_id"]

    {reader, ops} = Reader.read(reader, line.(Map.put(progress, "task_id", task)))
    assert {:merge, ^tool, :task, fields} = List.keyfind(ops, :merge, 0)
    assert %{doing: "Running the tests", usage: %{"tool_uses" => 12}} = fields
    assert [%{agent: true}] = Reader.going(reader)

    # Of one it does not know, or that is over, nothing is said.
    {_, ops} = Reader.read(reader, line.(Map.put(progress, "task_id", "other")))
    refute List.keyfind(ops, :merge, 0)
  end

  test "a command left in the background outlives its turn and is known until it stops" do
    result = read("background")

    # Up to the end of the turn: the turn is closed and the command still runs.
    at_turn_end =
      Enum.reduce_while(result.entries, %Reader{}, fn entry, reader ->
        {reader, _ops} = Reader.read(reader, entry)

        if match?(%{"m" => %{"type" => "result"}}, entry),
          do: {:halt, reader},
          else: {:cont, reader}
      end)

    refute at_turn_end.turn_open
    assert Reader.background(at_turn_end) == ["sleep 70 && echo build-finished"]

    assert [%{tool: "toolu_" <> _, agent: false, description: "sleep 70" <> _}] =
             Reader.going(at_turn_end)

    # The process was then stopped, which Claude reports before it goes.
    assert Reader.background(result.reader) == []
    assert Reader.going(result.reader) == []

    assert %{task: %{agent: false, shown: true, status: "killed", output_file: file}} =
             Enum.find(kind(result, :tool), &(&1.task && &1.task.shown))

    # Where it wrote its output is known, and is that task's own file.
    assert file =~ ~r"/tasks/bmhebsfmo\.output$"
  end

  test "a sub-agent's background command is followed by its words, which carry no fields" do
    path = "/tmp/claude-501/-x/0d2f/tasks/b2bohw48a.output"

    m = %{
      "type" => "user",
      "parent_tool_use_id" => "toolu_parent",
      "message" => %{
        "content" => [
          %{
            "type" => "tool_result",
            "tool_use_id" => "toolu_bg",
            "content" =>
              "Command running in background with ID: b2bohw48a. Output is being written to: #{path}. You will be notified when it completes."
          }
        ]
      }
    }

    {_reader, ops} = Reader.read(%Reader{}, %{"k" => "out", "n" => 1, "t" => 1, "m" => m})
    assert {:merge, "t:toolu_bg", :task, %{output_file: path}} in ops

    # Words that only look like it, about another file, are not followed.
    other =
      put_in(m, ["message", "content"], [
        %{
          "type" => "tool_result",
          "tool_use_id" => "toolu_bg",
          "content" =>
            "Command running in background with ID: b2bohw48a. Output is being written to: /etc/tasks/other.output."
        }
      ])

    {_reader, ops} = Reader.read(%Reader{}, %{"k" => "out", "n" => 1, "t" => 1, "m" => other})
    refute Enum.any?(ops, &match?({:merge, _, :task, _}, &1))
  end

  test "a resumed session reports the same session id" do
    result = read("resume")
    assert [{:session, id}] = Enum.uniq(Enum.filter(result.ops, &match?({:session, _}, &1)))
    assert byte_size(id) == 36
  end

  test "what a turn cost is the step up in Claude's running total, on the account it ran on" do
    out = fn m, n, t -> %{"k" => "out", "n" => n, "t" => t, "m" => m} end
    init = &%{"type" => "system", "subtype" => "init", "session_id" => &1, "model" => "m"}
    started = &%{"k" => "note", "e" => "started", "n" => &1, "t" => &2, "account" => &3}

    result =
      &%{
        "type" => "result",
        "uuid" => "r#{&2}",
        "total_cost_usd" => &1,
        "usage" => %{"input_tokens" => &2, "output_tokens" => 1, "cache_read_input_tokens" => 9}
      }

    entries = [
      started.(1, 1_000, "a"),
      out.(init.("s1"), 2, 1_100),
      out.(result.(0.10, 100), 3, 2_000),
      out.(init.("s1"), 4, 2_100),
      out.(result.(0.25, 200), 5, 3_000),
      # Moved to another account: the session resumes and its total carries on.
      started.(6, 3_500, "b"),
      out.(init.("s1"), 7, 3_600),
      out.(result.(0.30, 50), 8, 4_000),
      # Started afresh, a new session counts from nothing again.
      %{"k" => "note", "e" => "starting", "resume" => false, "n" => 9, "t" => 4_050},
      out.(init.("s2"), 10, 4_100),
      out.(result.(0.40, 10), 11, 5_000)
    ]

    reader = Enum.reduce(entries, %Reader{}, &elem(Reader.read(&2, &1), 0))

    assert [
             %{at: 5_000, account: "b", usd: 0.40, tokens: 20},
             %{at: 4_000, account: "b", tokens: 60} = moved,
             %{at: 3_000, account: "a", tokens: 210} = second,
             %{at: 2_000, account: "a", usd: 0.10, tokens: 110}
           ] = reader.spent

    assert_in_delta second.usd, 0.15, 1.0e-9
    assert_in_delta moved.usd, 0.05, 1.0e-9
  end

  test "a turn with no price (Codex) is counted by its tokens, on its account" do
    entries = [
      %{"k" => "note", "e" => "started", "n" => 1, "t" => 1_000, "account" => "c"},
      %{
        "k" => "out",
        "n" => 2,
        "t" => 2_000,
        "m" => %{
          "type" => "result",
          "usage" => %{
            "input_tokens" => 3_947,
            "output_tokens" => 140,
            "cache_read_input_tokens" => 40_969,
            "cache_creation_input_tokens" => 0
          }
        }
      }
    ]

    reader = Enum.reduce(entries, %Reader{}, &elem(Reader.read(&2, &1), 0))
    assert [%{at: 2_000, account: "c", usd: 0, tokens: 45_056}] = reader.spent
  end

  test "a rewind's fork and a resume that brings the total back down cost only the step" do
    out = fn m, n, t -> %{"k" => "out", "n" => n, "t" => t, "m" => m} end
    init = &%{"type" => "system", "subtype" => "init", "session_id" => &1, "model" => "m"}
    result = &%{"type" => "result", "uuid" => "r#{&2}", "total_cost_usd" => &1}
    resumed = &%{"k" => "note", "e" => "starting", "resume" => true, "n" => &1, "t" => &2}

    entries = [
      out.(init.("s1"), 1, 1_000),
      out.(result.(100.0, 1), 2, 1_100),
      out.(result.(120.0, 2), 3, 1_200),
      out.(result.(150.0, 3), 4, 1_300),
      # Resumed where the transcript had the total at 120: on from there.
      resumed.(5, 2_000),
      out.(init.("s1"), 6, 2_100),
      out.(result.(123.0, 6), 7, 2_200),
      # A rewind forks the session: a new id, the same total going on.
      resumed.(8, 3_000),
      out.(init.("s2"), 9, 3_100),
      out.(result.(124.5, 9), 10, 3_200)
    ]

    reader = Enum.reduce(entries, %Reader{}, &elem(Reader.read(&2, &1), 0))
    usds = Enum.map(reader.spent, & &1.usd)

    for {got, want} <- Enum.zip(usds, [1.5, 3.0, 30.0, 20.0, 100.0]),
        do: assert_in_delta(got, want, 1.0e-9)
  end

  test "a background command a sub-agent starts says whose it is, and the agent's says none" do
    call = fn id, parent ->
      %{
        "k" => "out",
        "m" => %{
          "type" => "assistant",
          "message" => %{
            "id" => "m-" <> id,
            "content" => [%{"type" => "tool_use", "id" => id, "name" => "Bash", "input" => %{}}]
          },
          "parent_tool_use_id" => parent
        }
      }
    end

    started = fn task, tool, agent? ->
      %{
        "k" => "out",
        "m" => %{
          "type" => "system",
          "subtype" => "task_started",
          "task_id" => task,
          "tool_use_id" => tool,
          "description" => task,
          "agent" => agent?,
          "is_backgrounded" => not agent?
        }
      }
    end

    over = fn task ->
      %{
        "k" => "out",
        "m" => %{
          "type" => "system",
          "subtype" => "task_notification",
          "task_id" => task,
          "status" => "completed"
        }
      }
    end

    read = fn r, entries -> Enum.reduce(entries, r, &(Reader.read(&2, &1) |> elem(0))) end

    r =
      read.(%Reader{}, [
        call.("sub", nil),
        started.("helper", "sub", true),
        call.("inside", "sub"),
        started.("bg-inside", "inside", false),
        call.("mine", nil),
        started.("bg-mine", "mine", false)
      ])

    going = Map.new(Loopyard.Inference.Tasks.going(r), &{&1.tool, &1})
    assert going["inside"].by == "sub"
    assert going["mine"].by == nil
    assert going["sub"].agent

    # The sub-agent over, what it called is no longer kept.
    r = read.(r, [over.("helper")])
    assert r.callers == %{}
  end

  test "the same record always reads the same" do
    assert read("turns").items == read("turns").items
  end

  test "when the process ends, nothing is left running or waiting" do
    {reader, _} =
      Reader.read(%Reader{}, %{
        "k" => "out",
        "m" => %{
          "type" => "assistant",
          "message" => %{
            "id" => "m1",
            "content" => [%{"type" => "tool_use", "id" => "t1", "name" => "Bash", "input" => %{}}]
          },
          "parent_tool_use_id" => nil
        }
      })

    {reader, _} =
      Reader.read(reader, %{
        "k" => "out",
        "m" => %{
          "type" => "control_request",
          "request_id" => "r1",
          "request" => %{"subtype" => "can_use_tool", "tool_name" => "Bash", "input" => %{}}
        }
      })

    {reader, ops} =
      Reader.read(reader, %{
        "k" => "note",
        "e" => "exited",
        "n" => 9,
        "why" => "unexpected",
        "status" => 1,
        "tail" => "boom"
      })

    assert {:patch, "t:t1", %{status: :interrupted}} in ops
    assert {:patch, "ask:r1", %{status: :cancelled}} in ops
    assert Enum.any?(ops, &match?({:put, %{kind: :note, tone: :error, detail: "boom"}}, &1))
    assert reader.proc == :none and reader.running == %{} and MapSet.size(reader.asks) == 0
  end

  test "a plan's limit is said once, its sub-agents' copies are not, and the agent is limited until a reply comes" do
    said =
      "You've hit your Fable limit · resets Dec 12 at 6am (America/Los_Angeles). Switch to " <>
        "another model, or manage usage credits at https://claude.ai/settings/usage, to continue."

    refusal = fn id, parent ->
      %{
        "type" => "assistant",
        "error" => "rate_limit",
        "is_api_error_message" => true,
        "parent_tool_use_id" => parent,
        "api_error_params" => %{"rate_limit_info" => %{"resetsAt" => 1_797_084_000}},
        "message" => %{"id" => id, "content" => [%{"type" => "text", "text" => said}]}
      }
    end

    result = %{
      "type" => "result",
      "is_error" => true,
      "result" => said,
      "api_error" => "usage_limit_reached",
      "api_error_type" => "rate_limit_error",
      "queued_turn_count" => 0,
      "uuid" => "r1"
    }

    reply = %{
      "type" => "assistant",
      "message" => %{"id" => "m2", "content" => [%{"type" => "text", "text" => "On Opus now."}]}
    }

    {reader, transcript} =
      [refusal.("sub", "toolu_1"), refusal.("m1", nil), refusal.("sub2", "toolu_2"), result]
      |> Enum.with_index(1)
      |> Enum.reduce({%Reader{}, Transcript.new()}, fn {m, n}, {reader, transcript} ->
        {reader, ops} = Reader.read(reader, %{"k" => "out", "n" => n, "t" => n, "m" => m})
        {reader, Enum.reduce(ops, transcript, &Transcript.change(&2, &1))}
      end)

    items = Transcript.list(transcript)
    assert [%{kind: :note, tone: :error, text: text}] = items

    assert text ==
             "You've hit your Fable limit · resets Dec 12 at 6am."

    assert %{resets: 1_797_084_000_000} = reader.limited

    # The next turn, refused the same way, says nothing more.
    {reader, transcript} =
      [refusal.("m3", nil), %{result | "uuid" => "r2"}]
      |> Enum.with_index(5)
      |> Enum.reduce({reader, transcript}, fn {m, n}, {reader, transcript} ->
        {reader, ops} = Reader.read(reader, %{"k" => "out", "n" => n, "t" => n, "m" => m})
        {reader, Enum.reduce(ops, transcript, &Transcript.change(&2, &1))}
      end)

    assert length(Transcript.list(transcript)) == 1

    {reader, _ops} = Reader.read(reader, %{"k" => "out", "n" => 7, "t" => 7, "m" => reply})
    assert reader.limited == nil

    # Once a reply has come, a limit reached again is said again.
    {_reader, ops} =
      Reader.read(reader, %{"k" => "out", "n" => 8, "t" => 8, "m" => refusal.("m4", nil)})

    assert Enum.any?(ops, &match?({:put, %{kind: :note, tone: :error}}, &1))
  end

  test "an approval that expired is a decision, also where it was kept as an error" do
    text = "Approval expired. Nothing was authorized. Ask again if still needed."

    for {entry, title} <- [
          {%{"e" => "expired", "title" => "Deploy", "rows" => []}, "Deploy"},
          {%{"e" => "error", "text" => text}, "Approval request"}
        ] do
      entry = Map.merge(entry, %{"k" => "note", "n" => 1, "t" => 1})

      assert {_, [{:put, %{kind: :decision, expired: true, approved: false, title: ^title}}]} =
               Reader.read(%Reader{}, entry)
    end
  end
end
