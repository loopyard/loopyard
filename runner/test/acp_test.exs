defmodule LoopyardRunner.AcpTest do
  use ExUnit.Case, async: true

  alias LoopyardRunner.Acp
  alias LoopyardRunner.Acp.Translate

  # A turn of codex-acp 2.16.0 driving Codex: two commands, one of which
  # failed, the agent's own review of the second (not a step of its own),
  # limits, context use, and the end of the turn.
  @fixture Path.expand("fixtures/acp/codex.jsonl", __DIR__)

  defp recorded do
    @fixture
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.map(&JSON.decode!/1)
    |> Enum.filter(&(&1["dir"] == "out"))
    |> Enum.map(& &1["msg"])
  end

  test "recorded Codex messages stay separate even without the intervening commands" do
    chunks =
      for %{"params" => %{"update" => %{"sessionUpdate" => "agent_message_chunk"} = u}} <-
            recorded(),
          do: u

    {frames, t} =
      Enum.map_reduce(
        chunks,
        %Translate{harness: LoopyardRunner.Acp.Codex.harness(), session: "check"},
        fn u, t ->
          {t, frames} = Translate.stream_update(t, u)
          {frames, t}
        end
      )

    messages =
      for {:loopyard, %{"type" => "assistant", "message" => m}} <-
            List.flatten(frames) ++ Translate.finish_stream(t),
          do: {m["id"], hd(m["content"])["text"]}

    assert [{a, "I’ll run those steps in order and verify the title."}, {b, "Ran " <> _}] =
             messages

    refute a == b
  end

  # Start, let the agent answer `initialize` and `session/new`, and have the
  # person say something: as the runner sees it.
  defp started(opts \\ %{}) do
    {t, [{:agent, init}]} = Translate.start(Map.merge(%{cwd: "/work", brief: "Be brief."}, opts))
    assert init["method"] == "initialize"
    [init_reply | more] = recorded()
    {before, [session_reply | rest]} = Enum.split_while(more, &(&1["id"] != 2))
    # What comes before the session's answer (the sign-in it found) says nothing.
    assert {_, []} = Enum.reduce(before, {t, []}, fn m, {t, _} -> Translate.from_agent(t, m) end)
    {t, [{:agent, new}]} = Translate.from_agent(t, init_reply)
    {t, new, session_reply, rest}
  end

  defp to_loopyard(out), do: for({:loopyard, m} <- out, do: m)
  defp to_agent(out), do: for({:agent, m} <- out, do: m)

  test "unusable generated images fail visibly and late updates cannot restore the payload" do
    call = %{
      "sessionUpdate" => "tool_call",
      "toolCallId" => "draw",
      "kind" => "other",
      "title" => "Image generation",
      "status" => "in_progress"
    }

    {t, _} =
      Translate.stream_update(%Translate{harness: LoopyardRunner.Acp.Codex.harness()}, call)

    finish = %{
      "sessionUpdate" => "tool_call_update",
      "toolCallId" => "draw",
      "status" => "completed",
      "rawOutput" => %{"result" => "invalid"}
    }

    {t, [{:loopyard, result}]} = Translate.stream_update(t, finish)

    assert [%{"is_error" => true, "content" => "Image preview unavailable."}] =
             result["message"]["content"]

    assert t.tools["draw"].raw == %{}
    assert {^t, []} = Translate.stream_update(t, finish)
  end

  test "a completed generation keeps the prompt and one verified image" do
    data = Base.encode64(<<137, "PNG\r\n", 26, "\n", 13::32, "IHDR">>)

    result = %{
      "rawOutput" => %{"result" => data},
      "content" => [
        %{"type" => "content", "content" => %{"type" => "image", "data" => data}}
      ]
    }

    assert [%{"text" => "prompt"}, %{"source" => %{"data" => ^data, "media_type" => "image/png"}}] =
             Acp.Image.generated(result, "prompt")

    assert [%{"type" => "image"}] = Acp.Image.generated(Map.delete(result, "content"), "")

    for value <- ["invalid", Base.encode64("not an image"), nil] do
      assert "prompt" ==
               Acp.Image.generated(
                 %{"rawOutput" => %{"result" => value, "savedPath" => "/tmp/private"}},
                 "prompt"
               )
    end
  end

  test "a completed Codex image view binds its local resource to the read step" do
    path = "/tmp/Inbox and reply.png"

    call = %{
      "sessionUpdate" => "tool_call",
      "toolCallId" => "shot",
      "kind" => "read",
      "name" => "view_image",
      "status" => "completed",
      "title" => "View Image " <> path,
      "locations" => [%{"path" => path}],
      "rawInput" => %{"path" => path},
      "content" => [
        %{
          "type" => "content",
          "content" => %{"type" => "resource_link", "uri" => path, "name" => path}
        }
      ]
    }

    {t, _, session, _} = started()
    {t, _} = Translate.from_agent(t, session)

    send_update = fn update ->
      Translate.from_agent(t, %{"method" => "session/update", "params" => %{"update" => update}})
    end

    assert {_, [{:loopyard, step}, {:view_image, "shot", ^path, nil}]} = send_update.(call)
    assert [%{"name" => "Read", "input" => %{"file_path" => ^path}}] = step["message"]["content"]

    for invalid <- [Map.delete(call, "content"), put_in(call, ["locations"], [])] do
      assert {_, [{:loopyard, _}, {:loopyard, result}]} = send_update.(invalid)

      assert [%{"is_error" => true, "content" => "Image preview unavailable."}] =
               result["message"]["content"]
    end

    for other <- [
          %{call | "status" => "failed"},
          %{call | "name" => "read_file"},
          put_in(call, ["rawInput", "path"], "/tmp/something-else.png")
        ] do
      assert {_, [{:loopyard, _}, {:loopyard, _}]} = send_update.(other)
    end
  end

  test "viewed images use the agent directory and reject disguised text or links" do
    dir = Path.join(System.tmp_dir!(), "acp-shot-#{System.unique_integer([:positive])}")
    File.mkdir!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    alias LoopyardRunner.Acp.Image

    bytes =
      Base.decode64!(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
      )

    File.write!(Path.join(dir, "shot"), bytes)

    assert [%{"source" => %{"media_type" => "image/png", "data" => data}}] =
             Image.content("shot", dir)

    assert Base.decode64!(data) == bytes
    File.write!(Path.join(dir, "fake.png"), "not an image")
    File.ln_s!("shot", Path.join(dir, "link"))

    for name <- ["fake.png", "missing", "link", ".", "https://example.com/shot"] do
      assert Image.content(name, dir) == "Image preview unavailable."
    end
  end

  test "a new session carries the folder, the brief and the agent's tools" do
    mcp = [%{"name" => "loopyard", "command" => "loopyard", "args" => [], "env" => []}]
    {_t, new, _, _} = started(%{mcp: mcp, model: "gpt-6.2-sol"})

    assert new["method"] == "session/new"
    assert new["params"]["cwd"] == "/work"
    assert new["params"]["mcpServers"] == mcp

    assert new["params"]["systemPrompt"] == %{
             "mode" => "append",
             "content" => [%{"type" => "text", "text" => "Be brief."}]
           }

    assert new["params"]["configOptions"] == [%{"configId" => "model", "value" => "gpt-6.2-sol"}]
  end

  test "forking uses the negotiated parent cursor and never resumes a discarded future" do
    {t, [{:agent, init}]} = Translate.start(%{cwd: "/work", resume: "s", fork_at: "after:t1"})
    assert get_in(init, ["params", "clientCapabilities", "session", "cursors"]) == %{}

    reply = %{
      "id" => 1,
      "result" => %{"agentCapabilities" => %{"sessionCapabilities" => %{"fork" => %{}}}}
    }

    assert {_, [{:exit, 1, why}]} = Translate.from_agent(t, %{"id" => 1, "result" => %{}})
    assert why =~ "No conversation found"
    {t, [{:agent, fork}]} = Translate.from_agent(t, reply)

    assert %{
             "method" => "session/fork",
             "params" => %{"sessionId" => "s", "cursorId" => "after:t1"}
           } = fork

    assert {_, [{:exit, 1, _}]} =
             Translate.from_agent(t, %{"id" => 2, "result" => %{"sessionId" => "s"}})

    {t, _} = Translate.from_agent(t, %{"id" => 2, "result" => %{"sessionId" => "forked"}})

    {t, [{:agent, prompt}]} =
      Translate.from_loopyard(t, %{"type" => "user", "message" => %{"content" => "go"}})

    assert prompt["params"]["sessionId"] == "forked"

    update = %{
      "sessionUpdate" => "cursor_update",
      "cursorId" => "after:t2",
      "capabilities" => %{"fork" => %{}}
    }

    {t, []} = Translate.stream_update(t, update)

    {_, out} =
      Translate.from_agent(t, %{"id" => prompt["id"], "result" => %{"stopReason" => "end_turn"}})

    assert [%{"type" => "result", "checkpoint" => "after:t2"}] = to_loopyard(out)
  end

  test "a session to go on from is resumed, not started again" do
    {t, _} = Translate.start(%{cwd: "/work", resume: "s-1"})
    {_t, [{:agent, resume}]} = Translate.from_agent(t, hd(recorded()))
    assert resume["method"] == "session/resume"
    assert resume["params"]["sessionId"] == "s-1"
  end

  test "a session that cannot be resumed ends saying so, as Claude Code does" do
    {t, _} = Translate.start(%{cwd: "/work", resume: "s-1"})
    {t, _} = Translate.from_agent(t, hd(recorded()))
    error = %{"jsonrpc" => "2.0", "id" => 2, "error" => %{"code" => -32002, "message" => "gone"}}
    {_t, [{:exit, 1, why}]} = Translate.from_agent(t, error)
    # What the agent's server looks for to start over from its own record.
    assert why =~ ~r/No conversation found/i
  end

  test "what the person says before the session is there waits for it" do
    {t, _new, session_reply, _rest} = started()
    user = %{"type" => "user", "message" => %{"content" => "hello"}}
    {t, []} = Translate.from_loopyard(t, user)
    {_t, out} = Translate.from_agent(t, session_reply)

    assert [%{"type" => "system", "subtype" => "init", "model" => "gpt-6.3-astra"}] =
             to_loopyard(out)

    assert [%{"method" => "session/prompt", "params" => %{"prompt" => [%{"text" => "hello"}]}}] =
             to_agent(out)
  end

  test "a turn reads as Claude's: text, commands with their output, limits, and its end" do
    {t, _new, session_reply, rest} = started()
    {t, _} = Translate.from_agent(t, session_reply)

    {t, _} =
      Translate.from_loopyard(t, %{
        "type" => "user",
        "message" => %{"content" => [%{"type" => "text", "text" => "go"}]}
      })

    {_t, out} =
      Enum.reduce(rest, {t, []}, fn m, {t, acc} ->
        {t, more} = Translate.from_agent(t, m)
        {t, acc ++ more}
      end)

    said = to_loopyard(out)
    types = said |> Enum.map(& &1["type"]) |> Enum.reject(&(&1 == "stream_event")) |> Enum.dedup()

    assert types == [
             "system",
             "rate_limit_event",
             "assistant",
             "user",
             "rate_limit_event",
             "assistant",
             "user",
             "rate_limit_event",
             "assistant",
             "result"
           ]

    uses =
      for %{"type" => "assistant"} = m <- said,
          %{"type" => "tool_use"} = b <- m["message"]["content"],
          do: b

    assert [
             %{"name" => "Bash", "input" => %{"command" => "ls -la && " <> _}},
             %{"name" => "Bash"}
           ] = uses

    results = for %{"type" => "user"} = m <- said, b <- m["message"]["content"], do: b

    assert [%{"is_error" => true, "content" => failed}, %{"is_error" => false, "content" => page}] =
             results

    # The turn's tokens, named as Claude names them; no price is made up.
    assert %{"type" => "result", "usage" => usage} = List.last(said)
    refute Map.has_key?(List.last(said), "total_cost_usd")

    assert usage == %{
             "input_tokens" => 3947,
             "output_tokens" => 140,
             "cache_read_input_tokens" => 40969,
             "cache_creation_input_tokens" => 0
           }

    assert failed =~ "Could not resolve host"
    assert page =~ "<title>Example Domain</title>"

    # The agent's review of a step is not shown as one.
    refute Enum.any?(uses, &(&1["name"] == "Guardian Review"))

    # Streamed text settles into the message it was part of.
    streamed = for %{"type" => "stream_event"} = m <- said, do: m["api_message_id"]

    texts =
      for %{"type" => "assistant"} = m <- said,
          %{"type" => "text"} = b <- m["message"]["content"],
          do: {m["message"]["id"], b["text"]}

    assert {last_id, last} = List.last(texts)
    assert last_id in streamed
    assert last =~ "Example Domain"

    assert %{
             "rate_limit_info" => %{
               "unifiedWindows" => %{"seven_day" => %{"utilization" => +0.0}}
             }
           } =
             Enum.find(said, &(&1["type"] == "rate_limit_event"))

    assert %{"is_error" => false, "terminal_reason" => "completed", "queued_turn_count" => 0} =
             List.last(said)
  end

  test "Loopyard's own requests are answered as Claude Code answers them" do
    {t, _new, session_reply, rest} = started()
    {t, _} = Translate.from_agent(t, session_reply)

    request = fn t, rid, req ->
      Translate.from_loopyard(t, %{
        "type" => "control_request",
        "request_id" => rid,
        "request" => req
      })
    end

    {t, [{:loopyard, %{"response" => %{"response" => %{"models" => models}}}}]} =
      request.(t, "a", %{"subtype" => "initialize"})

    assert %{"value" => "gpt-6.3-astra", "description" => "6.3 Astra · " <> _} = hd(models)

    {t, [{:loopyard, %{"response" => %{"response" => %{"applied" => %{"effort" => "medium"}}}}}]} =
      request.(t, "b", %{"subtype" => "get_settings"})

    {t, [{:agent, set}]} = request.(t, "c", %{"subtype" => "set_model", "model" => "gpt-6.2-sol"})
    assert set["method"] == "session/set_config_option"
    assert set["params"]["configId"] == "model"
    assert t.config["reasoning_effort"] == "medium"

    {t, out} = Translate.from_agent(t, %{"jsonrpc" => "2.0", "id" => set["id"], "result" => %{}})

    assert [
             %{"response" => %{"request_id" => "c", "subtype" => "success"}},
             %{
               "subtype" => "init",
               "model" => "gpt-6.2-sol",
               "capabilities" => %{"effort" => nil, "efforts" => []}
             }
           ] = to_loopyard(out)

    usage =
      Enum.find(
        rest,
        &match?(%{"params" => %{"update" => %{"sessionUpdate" => "usage_update"}}}, &1)
      )

    {t, []} = Translate.from_agent(t, usage)

    {_t,
     [
       {:loopyard,
        %{"response" => %{"response" => %{"totalTokens" => used, "maxTokens" => 258_400}}}}
     ]} =
      request.(t, "d", %{"subtype" => "get_context_usage"})

    assert is_integer(used)
  end

  test "an interrupt cancels the turn, and the turn ends as one that was stopped" do
    {t, _new, session_reply, _rest} = started()
    {t, _} = Translate.from_agent(t, session_reply)

    {t, [{:agent, prompt}]} =
      Translate.from_loopyard(t, %{"type" => "user", "message" => %{"content" => "go"}})

    {t, out} =
      Translate.from_loopyard(t, %{
        "type" => "control_request",
        "request_id" => "i",
        "request" => %{"subtype" => "interrupt"}
      })

    assert [%{"method" => "session/cancel"}] = to_agent(out)

    {_t, out} =
      Translate.from_agent(t, %{
        "jsonrpc" => "2.0",
        "id" => prompt["id"],
        "result" => %{"stopReason" => "cancelled"}
      })

    assert [%{"type" => "result", "terminal_reason" => "aborted" <> _}] = to_loopyard(out)
  end

  test "recorded Codex v1 steering injects each follow-up and never starts a shadow prompt" do
    {t, _, session, _} = started()
    {t, out} = Translate.from_agent(t, session)
    assert Enum.any?(to_loopyard(out), &(&1["capabilities"]["steering"] == true))
    user = fn text -> %{"type" => "user", "message" => %{"content" => text}} end
    {t, [{:agent, first}]} = Translate.from_loopyard(t, user.("start"))

    t =
      Enum.reduce([7, 8], t, fn n, t ->
        {t, [{:agent, req}]} =
          Translate.from_loopyard(t, Map.put(user.("Ajuste #{n} 🚦"), "steer_id", n))

        assert req["method"] == "_session/steering"
        assert req["params"]["sessionId"] == t.session
        assert req["params"]["_meta"]["steering"]["idleBehavior"] == "promptRequired"
        assert req["params"]["prompt"] == [%{"type" => "text", "text" => "Ajuste #{n} 🚦"}]

        {t, [{:loopyard, %{"type" => "steer_response", "of" => ^n, "status" => "accepted"}}]} =
          Translate.from_agent(t, %{"id" => req["id"], "result" => %{"outcome" => "injected"}})

        assert {^t, []} = Translate.steering_timeout(t, req["id"])
        t
      end)

    assert t.prompting == first["id"]

    assert {_, [{:loopyard, %{"type" => "result", "queued_turn_count" => 0}}]} =
             Translate.from_agent(t, %{
               "id" => first["id"],
               "result" => %{"stopReason" => "end_turn"}
             })
  end

  test "refusals defer to the host and lost acknowledgments cannot duplicate input" do
    {t, _, session, _} = started()
    {t, _} = Translate.from_agent(t, session)
    m = %{"type" => "user", "message" => %{"content" => "one"}}
    follow = Map.put(m, "steer_id", 9)
    assert {_, [{:loopyard, %{"status" => "deferred"}}]} = Translate.from_loopyard(t, follow)
    {t, _} = Translate.from_loopyard(t, m)
    {t, [{:agent, req}]} = Translate.from_loopyard(t, follow)

    for response <- [
          %{"result" => %{"outcome" => "promptRequired"}},
          %{"error" => %{"code" => -32601}}
        ] do
      assert {_, [{:loopyard, %{"of" => 9, "status" => "deferred"}}]} =
               Translate.from_agent(t, Map.put(response, "id", req["id"]))
    end

    assert {t, [{:loopyard, %{"status" => "unknown"}}]} = Translate.steering_timeout(t, req["id"])

    assert {^t, []} =
             Translate.from_agent(t, %{"id" => req["id"], "result" => %{"outcome" => "injected"}})
  end

  test "a message sent during a turn waits for it, and the turn says one is waiting" do
    {t, _new, session_reply, _rest} = started()
    {t, _} = Translate.from_agent(t, session_reply)

    {t, [{:agent, first}]} =
      Translate.from_loopyard(t, %{"type" => "user", "message" => %{"content" => "one"}})

    {t, []} = Translate.from_loopyard(t, %{"type" => "user", "message" => %{"content" => "two"}})

    {_t, out} =
      Translate.from_agent(t, %{
        "jsonrpc" => "2.0",
        "id" => first["id"],
        "result" => %{"stopReason" => "end_turn"}
      })

    assert [%{"type" => "result", "queued_turn_count" => 1}] = to_loopyard(out)

    assert [%{"method" => "session/prompt", "params" => %{"prompt" => [%{"text" => "two"}]}}] =
             to_agent(out)
  end

  test "a permission is asked as Claude Code asks, and the answer picks the agent's option" do
    {t, _new, session_reply, _rest} = started()
    {t, _} = Translate.from_agent(t, session_reply)

    ask = %{
      "jsonrpc" => "2.0",
      "id" => 7,
      "method" => "session/request_permission",
      "params" => %{
        "sessionId" => t.session,
        "toolCall" => %{
          "toolCallId" => "exec-1",
          "kind" => "execute",
          "title" => "curl example.com",
          "rawInput" => %{"command" => "curl example.com"}
        },
        "options" => [
          %{"optionId" => "yes", "kind" => "allow_once", "name" => "Yes"},
          %{"optionId" => "no", "kind" => "reject_once", "name" => "No"}
        ]
      }
    }

    {t, out} = Translate.from_agent(t, ask)

    assert [
             %{
               "type" => "control_request",
               "request_id" => rid,
               "request" => %{
                 "subtype" => "can_use_tool",
                 "tool_name" => "Bash",
                 "input" => %{"command" => "curl example.com"}
               }
             }
           ] = to_loopyard(out)

    deny = %{
      "type" => "control_response",
      "response" => %{
        "subtype" => "success",
        "request_id" => rid,
        "response" => %{"behavior" => "deny", "message" => "no"}
      }
    }

    # Another bridge gets the same wire ID. Only its own approval is valid.
    {other, _, session, _} = started()
    {other, _} = Translate.from_agent(other, session)
    {other, requests} = Translate.from_agent(other, ask)
    [%{"request_id" => fresh}] = to_loopyard(requests)
    refute fresh == rid
    stale = put_in(deny, ["response", "response", "behavior"], "allow")
    assert {^other, []} = Translate.from_loopyard(other, stale)

    assert {_, [{:agent, %{"id" => 7}}]} =
             Translate.from_loopyard(other, put_in(deny, ["response", "request_id"], fresh))

    {_t, [{:agent, reply}]} = Translate.from_loopyard(t, deny)

    assert reply == %{
             "jsonrpc" => "2.0",
             "id" => 7,
             "result" => %{"outcome" => %{"outcome" => "selected", "optionId" => "no"}}
           }
  end

  test "a one-time permission never silently becomes a session or permanent grant" do
    {t, _, session, _} = started()
    {t, _} = Translate.from_agent(t, session)
    once = %{"kind" => "allow_once", "optionId" => "this"}
    always = %{"kind" => "allow_always", "optionId" => "all"}
    never = %{"kind" => "reject_always", "optionId" => "never"}

    ask = fn options ->
      Translate.from_agent(t, %{
        "id" => 15,
        "method" => "session/request_permission",
        "params" => %{
          "sessionId" => t.session,
          "options" => options,
          "toolCall" => %{"toolCallId" => "exec-3", "kind" => "execute", "title" => "make"}
        }
      })
    end

    for choices <- [[], nil, [always, never], [once, %{always | "optionId" => "this"}]] do
      assert {^t,
              [{:agent, %{"id" => 15, "result" => %{"outcome" => %{"outcome" => "cancelled"}}}}]} =
               ask.(choices)
    end

    {waiting, [{:loopyard, %{"request_id" => rid}}]} = ask.([always, never, once])

    for {behavior, expected} <- [
          {"allow", %{"outcome" => "selected", "optionId" => "this"}},
          {"deny", %{"outcome" => "cancelled"}}
        ] do
      reply = %{
        "type" => "control_response",
        "response" => %{"request_id" => rid, "response" => %{"behavior" => behavior}}
      }

      assert {^t, [{:agent, %{"id" => 15, "result" => %{"outcome" => ^expected}}}]} =
               Translate.from_loopyard(waiting, reply)
    end
  end

  test "MCP approvals use the correlated server, tool and arguments, even for execute steps" do
    call = %{
      "sessionUpdate" => "tool_call",
      "toolCallId" => "mcp-1",
      "kind" => "execute",
      "title" => "loopyard: confirm",
      "_meta" => %{"is_mcp_tool_call" => true},
      "rawInput" => %{
        "server" => "loopyard",
        "tool" => "confirm",
        "arguments" => %{"what" => "Receipt", "command" => "test"}
      }
    }

    {t, _} =
      Translate.stream_update(
        %Translate{harness: LoopyardRunner.Acp.Codex.harness(), session: "s"},
        call
      )

    {_, [{:loopyard, %{"request" => request}}]} =
      Translate.from_agent(t, %{
        "id" => 5,
        "method" => "session/request_permission",
        "params" => %{
          "sessionId" => "s",
          "_meta" => %{"is_mcp_tool_approval" => true},
          "toolCall" => %{"toolCallId" => "mcp-1", "kind" => "execute", "status" => "pending"},
          "options" => [%{"kind" => "allow_once", "optionId" => "ok"}]
        }
      })

    assert request["tool_name"] == "loopyard: confirm"
    assert request["input"] == %{"arguments" => %{"what" => "Receipt", "command" => "test"}}
    assert request["description"] == nil

    ordinary = Map.delete(call, "_meta")

    assert Acp.Permission.request(
             %Translate{harness: LoopyardRunner.Acp.Codex.harness()},
             ordinary,
             nil
           )["tool_name"] == "Bash"

    standalone = %{
      "kind" => "execute",
      "rawInput" => %{"serverName" => "inventory", "description" => "Check stock"}
    }

    assert %{"tool_name" => "inventory", "input" => %{"description" => "Check stock"}} =
             Acp.Permission.request(
               %Translate{harness: LoopyardRunner.Acp.Codex.harness()},
               standalone,
               %{"is_mcp_tool_approval" => true}
             )
  end

  test "requests for files or terminals are refused, so the agent does not wait" do
    {t, _, _, _} = started()

    {_t, [{:agent, reply}]} =
      Translate.from_agent(t, %{
        "jsonrpc" => "2.0",
        "id" => 9,
        "method" => "fs/read_text_file",
        "params" => %{}
      })

    assert %{"id" => 9, "error" => %{"code" => -32601}} = reply
  end

  test "a picture the person sends goes as an ACP image" do
    content = [
      %{"type" => "text", "text" => "look"},
      %{
        "type" => "image",
        "source" => %{"type" => "base64", "media_type" => "image/png", "data" => "AAAA"}
      }
    ]

    assert Translate.prompt_blocks(content) == [
             %{"type" => "text", "text" => "look"},
             %{"type" => "image", "mimeType" => "image/png", "data" => "AAAA"}
           ]
  end

  describe "an account's Codex home" do
    setup do
      home = Path.join(System.tmp_dir!(), "acp-home-#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf!(home) end)
      %{home: home}
    end

    defp signin(refreshed),
      do:
        JSON.encode!(%{
          "tokens" => %{"account_id" => "acct", "refresh_token" => refreshed},
          "last_refresh" => refreshed
        })

    test "is the account's own, private, holding its sign-in", %{home: home} do
      System.put_env("LOOPYARD_CODEX_AUTH", signin("2026-12-01"))
      {:ok, env} = Acp.Codex.Launch.home(%{home: home, codex_account: "a1"})
      dir = Path.join([home, "codex", "a1"])
      assert {~c"CODEX_HOME", String.to_charlist(dir)} in env
      # Not handed on to the agent.
      assert {~c"LOOPYARD_CODEX_AUTH", false} in env
      assert File.read!(Path.join(dir, "auth.json")) == signin("2026-12-01")
      assert File.stat!(Path.join(dir, "auth.json")).mode |> Bitwise.band(0o077) == 0
    after
      System.delete_env("LOOPYARD_CODEX_AUTH")
    end

    test "keeps a sign-in Codex refreshed since over the older one it is given", %{home: home} do
      dir = Path.join([home, "codex", "a1"])
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "auth.json"), signin("2026-12-10"))
      System.put_env("LOOPYARD_CODEX_AUTH", signin("2026-12-01"))
      {:ok, _} = Acp.Codex.Launch.home(%{home: home, codex_account: "a1"})
      assert File.read!(Path.join(dir, "auth.json")) == signin("2026-12-10")
    after
      System.delete_env("LOOPYARD_CODEX_AUTH")
    end

    test "takes no account id that could leave its folder", %{home: home} do
      assert {:error, _} = Acp.Codex.Launch.home(%{home: home, codex_account: "../x"})
    end
  end
end
