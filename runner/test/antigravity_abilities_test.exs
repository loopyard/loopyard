defmodule LoopyardRunner.AntigravityAbilitiesTest do
  @moduledoc """
  Each thing `agy acp` 1.6.5 does that a plain ACP agent does not, against
  what it really sent (fixtures/acp/antigravity/, one recording each).
  """
  use ExUnit.Case, async: true
  alias LoopyardRunner.Acp.{Antigravity, Translate}

  @dir Path.expand("fixtures/acp/antigravity", __DIR__)

  # The bridge numbers its requests as the recorder did, so a recording is
  # played as it was: the agent's lines as they came, and a message from the
  # person where the recorder sent a prompt (into the turn when `steer`).
  defp play(name, opts \\ []) do
    {t, [{:agent, _}]} = Translate.start(%{cwd: "/work", antigravity_account: "a1"})

    @dir
    |> Path.join(name <> ".jsonl")
    |> File.stream!()
    |> Enum.map(&JSON.decode!/1)
    |> Enum.reduce({t, []}, fn line, {t, out} ->
      {t, more} = line(t, line)
      {t, more} = if opts[:answer], do: opts[:answer].(t, more), else: {t, more}
      {t, out ++ more}
    end)
  end

  defp line(t, %{"from" => m}), do: Translate.from_agent(t, m)

  defp line(t, %{"to" => %{"method" => "session/prompt", "id" => id, "params" => p}}) do
    message = %{"type" => "user", "message" => %{"content" => hd(p["prompt"])["text"] || "?"}}
    message = if t.prompting, do: Map.put(message, "steer_id", id), else: message
    {t, out} = Translate.from_loopyard(t, message)
    assert Enum.any?(out, &match?({:agent, %{"id" => ^id, "method" => "session/prompt"}}, &1))
    {t, out}
  end

  defp line(t, %{"to" => %{"method" => "session/cancel"}}) do
    Translate.from_loopyard(t, %{
      "type" => "control_request",
      "request_id" => "stop",
      "request" => %{"subtype" => "interrupt"}
    })
  end

  defp line(t, _), do: {t, []}

  defp loopyard(out), do: for({:loopyard, m} <- out, do: m)
  defp of(out, type), do: Enum.filter(loopyard(out), &(&1["type"] == type))
  defp of(out, type, sub), do: Enum.filter(of(out, type), &(&1["subtype"] == sub))

  defp uses(out) do
    for %{"message" => %{"content" => [%{"type" => "tool_use"} = use]}} <- of(out, "assistant"),
        do: {use["name"], use["input"]}
  end

  defp results(out) do
    for %{"message" => %{"content" => [%{"type" => "tool_result"} = r]}} <- of(out, "user"), do: r
  end

  defp place(out, fun), do: Enum.find_index(loopyard(out), fun)

  defp receipts(out),
    do: for(%{"of" => n, "status" => s} <- of(out, "steer_response"), do: {n, s})

  describe "a message into a running turn" do
    test "joins it, and Loopyard sees one turn" do
      {t, out} = play("steer")
      assert receipts(out) == [{5, "accepted"}]
      assert [%{"usage" => %{"input_tokens" => 200, "output_tokens" => 10}}] = of(out, "result")
      assert t.prompting == nil and t.calls == %{}
    end

    test "tokens counted before it are not lost" do
      {_, out} = play("steersub")
      assert receipts(out) == [{5, "accepted"}]
      assert [%{"usage" => %{"input_tokens" => 400, "output_tokens" => 20}}] = of(out, "result")
    end

    test "waits while a permission is open, and the turn stays as it was" do
      {t, out} = play("holdsteer")
      assert receipts(out) == [{5, "deferred"}]
      assert of(out, "result") == []
      assert t.prompting == 4

      {_, out} = Translate.from_agent(t, %{"id" => 4, "result" => %{"stopReason" => "end_turn"}})
      assert [%{"is_error" => false}] = of(out, "result")
    end

    test "refused for what is in it, it waits and the turn goes on" do
      {_, out} = play("badsteer")
      assert receipts(out) == [{5, "deferred"}]
      assert [%{"is_error" => false, "usage" => %{"input_tokens" => 100}}] = of(out, "result")
    end

    test "two of them join one turn" do
      {t, _} = play("holdsteer")
      say = &%{"type" => "user", "steer_id" => &1, "message" => %{"content" => "more"}}
      {t, _} = Translate.from_loopyard(t, say.(8))
      {t, _} = Translate.from_loopyard(t, say.(9))
      done = &%{"id" => &1, "result" => %{"stopReason" => "end_turn"}}
      {t, a} = Translate.from_agent(t, done.(4))
      {t, b} = Translate.from_agent(t, done.(6))
      assert {receipts(a), receipts(b)} == {[{8, "accepted"}], [{9, "accepted"}]}
      {_, c} = Translate.from_agent(t, done.(7))
      assert [_] = of(c, "result")
    end
  end

  test "its steps are the plan" do
    {_, out} = play("steps")
    assert [{"TodoWrite", %{"todos" => [one, two]}}] = uses(out)
    assert %{"content" => "One", "status" => "in_progress"} = one
    assert %{"content" => "Two", "status" => "pending"} = two
  end

  describe "questions" do
    defp answering(answers) do
      fn t, out ->
        case of(out, "control_request") do
          [%{"request_id" => rid}] ->
            {t, more} =
              Translate.from_loopyard(t, %{
                "type" => "control_response",
                "response" => %{
                  "request_id" => rid,
                  "response" => %{
                    "behavior" => "allow",
                    "updatedInput" => %{"answers" => answers}
                  }
                }
              })

            {t, out ++ more}

          _ ->
            {t, out}
        end
      end
    end

    defp content(out) do
      Enum.find_value(out, fn
        {:agent, %{"result" => %{"action" => "accept", "content" => c}}} -> c
        _ -> nil
      end)
    end

    test "are asked by their words and answered with their values, once" do
      {_, out} = play("question", answer: answering(%{"Which colour?" => "Blue"}))

      assert [%{"request" => %{"tool_name" => "AskUserQuestion"} = ask}] =
               of(out, "control_request")

      assert [%{"question" => "Which colour?", "options" => options}] = ask["input"]["questions"]
      assert Enum.map(options, & &1["label"]) == ["Red", "Blue"]
      # No short name for it was given, and its own words are not one.
      refute Map.has_key?(hd(ask["input"]["questions"]), "header")
      assert content(out) == %{"q1" => "2"}
      # The form is the step: the tool that asked is not one more.
      assert uses(out) == []
    end

    test "an answer in the person's own words goes beside the choices" do
      {_, out} = play("question", answer: answering(%{"Which colour?" => "Green, please"}))
      assert content(out) == %{"q1_other" => "Green, please"}
    end

    test "several can be picked" do
      answers = %{"Which colours?" => "Red, Blue", "Size?" => "L"}
      {_, out} = play("multi", answer: answering(answers))
      assert [%{"request" => ask}] = of(out, "control_request")
      assert [%{"multiSelect" => true}, size] = ask["input"]["questions"]
      refute size["multiSelect"]
      assert content(out) == %{"q1" => ["1", "2"], "q2" => "2"}
    end
  end

  describe "what goes on in the background" do
    test "a command is a task once Gemini goes on without it, and fails with its status" do
      {_, out} = play("bgfail")
      assert [task] = of(out, "system", "task_started")
      assert %{"agent" => false, "is_backgrounded" => true, "description" => "Sleep"} = task
      assert [%{"task_id" => id, "status" => "failed"}] = of(out, "system", "task_notification")
      assert id == task["tool_use_id"]
      assert [%{"is_error" => true, "content" => text}] = results(out)
      assert text =~ "exited with code 3"
      started = place(out, &(&1["subtype"] == "task_started"))
      assert started < place(out, &(&1["type"] == "stream_event"))
      assert [_] = of(out, "result")
    end

    test "sub-agents are at work until the turn is over" do
      {_, out} = play("twosub")
      assert [{"Agent", a}, {"Agent", b}] = uses(out)
      assert {a["description"], b["description"]} == {"Looker", "Finder"}
      assert [%{"agent" => true}, %{"agent" => true}] = of(out, "system", "task_started")
      done = of(out, "system", "task_notification")
      assert Enum.map(done, & &1["status"]) == ["completed", "completed"]
      last_words = place(out, &(&1["type"] == "stream_event"))
      assert last_words < place(out, &(&1["subtype"] == "task_notification"))
      assert List.last(loopyard(out))["type"] == "result"
    end

    test "Stop ends them" do
      for name <- ["cancelsub", "cancelbg"] do
        {t, out} = play(name)
        assert [%{"status" => status}] = of(out, "system", "task_notification")
        assert status in ["stopped", "failed"]
        assert [%{"is_error" => true}] = results(out)
        assert %{"terminal_reason" => "aborted_streaming"} = hd(of(out, "result"))
        assert t.tools == %{}
      end
    end

    test "a workflow and a timer say what they are" do
      {_, out} = play("workflow")
      assert {"Workflow", %{"description" => "Try", "script" => "phase" <> _}} = hd(uses(out))
      assert [%{"status" => "failed"}] = of(out, "system", "task_notification")

      {_, out} = play("schedule")
      assert {"Schedule", %{"description" => "In 3 seconds: Wake now"}} = hd(uses(out))
      assert [%{"status" => "completed"}] = of(out, "system", "task_notification")
    end

    test "a daemon outlives its turn, and what Gemini says of its end is a turn too" do
      {t, out} = play("daemonend")
      assert [first, second] = of(out, "result")
      assert first["usage"]["input_tokens"] == 200
      # What it said by itself was joined by the next message. The CLI does
      # not say what that part used.
      assert second["usage"]["input_tokens"] == 100
      assert [%{"status" => "completed"}] = of(out, "system", "task_notification")
      ended = place(out, &(&1["subtype"] == "task_notification"))
      assert ended > place(out, &(&1["type"] == "result"))
      assert t.own == nil
    end

    test "a turn of its own is over after a while of quiet, not while a step is open" do
      {t, _} = play("steps")
      sid = t.session
      up = &%{"method" => "session/update", "params" => %{"sessionId" => sid, "update" => &1}}
      words = %{"type" => "text", "text" => "It ended."}
      said = up.(%{"sessionUpdate" => "agent_message_chunk", "content" => words})
      used = up.(%{"sessionUpdate" => "usage_update", "used" => 5, "size" => 9})
      {t, out} = Translate.from_agent(t, said)
      assert {:quiet, _, early} = List.last(out)
      {t, [{:quiet, _, late}]} = Translate.from_agent(t, used)
      assert {^t, []} = Translate.quiet(t, early)

      call = %{"sessionUpdate" => "tool_call", "toolCallId" => "c", "kind" => "execute"}
      {t, out} = Translate.from_agent(t, up.(Map.put(call, "status", "in_progress")))
      assert {^t, []} = Translate.quiet(t, late)
      assert {:quiet, _, open} = List.last(out)
      assert {^t, []} = Translate.quiet(t, open)

      done = %{
        "sessionUpdate" => "tool_call_update",
        "toolCallId" => "c",
        "status" => "completed"
      }

      {t, out} = Translate.from_agent(t, up.(done))
      assert {:quiet, _, last} = List.last(out)
      assert {t, [{:loopyard, %{"type" => "result"}}]} = Translate.quiet(t, last)
      assert {^t, []} = Translate.quiet(t, last)
    end
  end

  test "a server's tool is named as Claude names it, and asked about as what it is" do
    {_, out} = play("mcp")
    assert {"mcp__demo__ping", %{}} = hd(uses(out))
    assert [%{"request" => ask}] = of(out, "control_request")
    assert %{"tool_name" => "demo: ping", "input" => %{"arguments" => %{}}} = ask
    assert [%{"content" => "pong", "is_error" => false}] = results(out)
  end

  test "a picture it reads is shown" do
    {_, out} = play("readimg")
    assert Enum.any?(out, &match?({:view_image, _, "/work/work/i.png", nil}, &1))
  end

  test "a refused command failed" do
    {_, out} = play("deny")
    assert [%{"is_error" => true}] = results(out)
    assert [%{"is_error" => false}] = of(out, "result")
  end

  test "messages sent together stay apart, and only Gemini needs it" do
    said = for t <- ~w(one two), do: %{"type" => "text", "text" => t}
    shot = %{"type" => "base64", "media_type" => "image/png", "data" => "aGk="}
    content = said ++ [%{"type" => "image", "source" => shot}, hd(said)]

    assert ["one\n\n", "two", nil, "one"] =
             Enum.map(Translate.prompt_blocks(content, Antigravity.Media), & &1["text"])

    assert ["one", "two", nil, "one"] = Enum.map(Translate.prompt_blocks(content), & &1["text"])
  end

  test "a document goes whole, a file of text as its text" do
    pdf = %{
      "type" => "document",
      "title" => "a b.pdf",
      "source" => %{"type" => "base64", "media_type" => "application/pdf", "data" => "JVBE"}
    }

    text = %{
      "type" => "document",
      "title" => "n.txt",
      "source" => %{"type" => "text", "media_type" => "text/plain", "data" => "Body"}
    }

    assert [%{"type" => "resource", "resource" => resource}, %{"text" => said}] =
             Translate.prompt_blocks([pdf, text], Antigravity.Media)

    assert %{"uri" => "file:///a%20b.pdf", "mimeType" => "application/pdf", "blob" => "JVBE"} =
             resource

    assert said =~ "n.txt" and said =~ "Body"
  end

  describe "its folder" do
    setup do
      dir = Path.join(System.tmp_dir!(), "agy-#{System.unique_integer([:positive])}")
      on_exit(fn -> File.rm_rf!(dir) end)
      {:ok, opts: %{home: dir, antigravity_account: "a1"}}
    end

    test "a Google sign-in is a file of the account's own, kept as the CLI refreshes it", %{
      opts: opts
    } do
      file = Path.join(opts.home, "antigravity/a1/antigravity-cli/antigravity-oauth-token")
      on_exit(fn -> System.delete_env("LOOPYARD_GEMINI_AUTH") end)

      start = fn refresh ->
        sign_in = %{"token" => %{"refresh_token" => refresh}}
        given = %{"google" => %{"antigravity-oauth-token" => sign_in, "../../elsewhere" => %{}}}
        System.put_env("LOOPYARD_GEMINI_AUTH", JSON.encode!(given))

        {:ok, _, env, _} =
          Antigravity.Launch.configure(Map.put(opts, :antigravity_google, true), [])

        env
      end

      env = start.("one")
      assert {~c"LOOPYARD_GEMINI_AUTH", false} in env and {~c"GEMINI_API_KEY", false} in env
      assert {~c"AGY_CLI_FORCE_FILE_TOKEN_STORAGE", ~c"true"} in env
      assert File.read!(file) =~ "one"
      assert Bitwise.band(File.stat!(file).mode, 0o777) == 0o600
      refute File.exists?(Path.join(opts.home, "antigravity/elsewhere"))

      # Refreshed here by the CLI: the next agent leaves it.
      File.write!(file, "refreshed")
      start.("one")
      assert File.read!(file) == "refreshed"
      # Gone, or another sign-in given: written.
      File.rm!(file)
      start.("one")
      assert File.read!(file) =~ "one"
      start.("two")
      assert File.read!(file) =~ "two"

      # On a key instead, nothing of it stays.
      {:ok, _, env, _} = Antigravity.Launch.configure(opts, [])
      refute File.exists?(file)
      refute {~c"GEMINI_API_KEY", false} in env
    end

    test "with a Google sign-in it is not asked to sign in, which would open a browser" do
      init = %{"id" => 1, "result" => %{"protocolVersion" => 1, "agentCapabilities" => %{}}}

      for {more, method} <- [{%{antigravity_google: true}, "session/new"}, {%{}, "authenticate"}] do
        {t, _} = Translate.start(Map.merge(%{cwd: "/w", antigravity_account: "a1"}, more))
        {_, [{:agent, %{"method" => asked}} | _]} = Translate.from_agent(t, init)
        assert asked == method
      end
    end

    defp loopyard_tools(agent) do
      %{
        "name" => "loopyard",
        "command" => "/a b/run",
        "args" => ["mcp", "--agent", agent],
        "env" => [%{"name" => "K", "value" => "it's"}]
      }
    end

    defp env(list, key), do: Enum.find_value(list, fn {k, v} -> k == key && to_string(v) end)

    test "allows Loopyard's tools, gives them time, and is the same for each agent", %{opts: opts} do
      other = %{"name" => "other"}

      {:ok, [waits, ^other], env, args} =
        Antigravity.Launch.configure(opts, [loopyard_tools("one"), other])

      home = List.last(args)
      files = ["config/mcp_config.json", "antigravity-cli/settings.json"]
      [servers, settings] = was = for f <- files, do: File.read!(Path.join(home, f))
      assert %{"mcpServers" => %{"loopyard" => entry}} = JSON.decode!(servers)
      assert entry["timeoutSeconds"] == 86_400
      assert %{"permissions" => %{"allow" => ["mcp(loopyard/*)"]}} = JSON.decode!(settings)

      {:ok, _, second, _} = Antigravity.Launch.configure(opts, [loopyard_tools("two")])
      assert was == for(f <- files, do: File.read!(Path.join(home, f)))
      assert env(env, ~c"LOOPYARD_TOOLS") =~ "'one'"

      # What the session waits for ends when the tools say they are ready.
      ready = List.last(waits["args"])
      assert env(env, ~c"LOOPYARD_TOOLS") =~ "'--ready' '#{ready}'"
      waiting = Task.async(fn -> System.cmd(waits["command"], waits["args"]) end)
      refute Task.yield(waiting, 200)
      File.touch!(ready)
      assert {"", 0} = Task.await(waiting, 5_000)
      refute File.exists?(ready)
      assert env(second, ~c"LOOPYARD_TOOLS") =~ "'two'"
    end

    test "what else is in its files stays", %{opts: opts} do
      file = Path.join(opts.home, "antigravity/a1/antigravity-cli/settings.json")
      File.mkdir_p!(Path.dirname(file))
      File.write!(file, ~s({"a":1,"permissions":{"deny":["x"],"allow":["y"]}}))
      {:ok, _, _, _} = Antigravity.Launch.configure(opts, [loopyard_tools("one")])

      assert JSON.decode!(File.read!(file)) == %{
               "a" => 1,
               "permissions" => %{"deny" => ["x"], "allow" => ["y", "mcp(loopyard/*)"]}
             }
    end

    test "the line it runs keeps every argument whole", %{opts: opts} do
      show = %{
        loopyard_tools("x")
        | "command" => "/bin/sh",
          "args" => ["-c", ~S(echo "$K|$1"), "sh", "o'ne; x $HOME"]
      }

      {:ok, _, env, args} = Antigravity.Launch.configure(opts, [show])
      config = File.read!(Path.join(List.last(args), "config/mcp_config.json"))
      %{"command" => sh, "args" => sh_args} = JSON.decode!(config)["mcpServers"]["loopyard"]
      line = env(env, ~c"LOOPYARD_TOOLS")

      assert {"it's|o'ne; x $HOME\n", 0} =
               System.cmd(sh, sh_args, env: [{"LOOPYARD_TOOLS", line}])
    end
  end

  test "two parts for one thing are refused" do
    alias LoopyardRunner.Acp.Harness

    assert_raise ArgumentError, ~r/two parts for steering/, fn ->
      Harness.compose(%{name: "X"}, [Harness.steering(A), Harness.steering(B)])
    end

    assert_raise ArgumentError, ~r/nothing asks for/, fn ->
      Harness.compose(%{name: "X"}, [%{sterring: A}])
    end
  end
end
