defmodule Loopyard.AgentsTest do
  # End to end: mothership, the real runner link, a real OS process. Only
  # Claude itself is a stand-in (test/support/fake_claude). One runner link per
  # VM, so not async.
  use Loopyard.Case, async: false

  alias Loopyard.{Agent, Artifacts, Store}

  defp answers(id, pattern), do: Enum.filter(said(id), &(&1 =~ pattern))
  defp session(id), do: Agents.get(id).session_id

  defp notes(id),
    do: Enum.map(items(id, :note), &Map.take(&1, [:text, :detail, :from, :to, :account, :tone]))

  defp ready(id, what \\ "the agent"),
    do: eventually(fn -> phase(id) == :ready end, "#{what} being ready")

  test "a message starts Claude in the folder on the agent's account, and the answer arrives",
       ctx do
    agent = agent(ctx)
    assert %{phase: :idle} = Agents.status(agent)

    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> answers(agent.id, "echo:") != [] end, "an answer")
    ready(agent.id)

    assert [text] = answers(agent.id, "echo:")
    assert text =~ "token sk-ant-tok-a-" and text =~ "turn 1"
    assert "sess-" <> _ = session(agent.id)
    assert text =~ "session " <> session(agent.id)

    view = Agents.view(agent.id)
    assert [%{text: "hello", images: []}] = Enum.filter(view.items, &(&1.kind == :user))
    assert Enum.any?(view.items, &(&1.kind == :note and &1[:account] == ctx.a.id))
    assert [%{value: "default"}, %{value: "opus"}] = view.models
    assert view.model_now == "fake-model"

    eventually(
      fn -> match?(%{context: 20_000, window: 200_000}, Agents.view(agent.id).meter) end,
      "the context meter"
    )

    # What Claude said about the account's limits is kept with the account.
    assert %{name: "seven_day", used: 0.5} = hd(Accounts.windows(Accounts.get(ctx.a.id)))
  end

  test "effort is kept, told to the running Claude, and a new process starts with it", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    ready(agent.id)
    eventually(fn -> Agents.view(agent.id).effort_now == "medium" end, "Claude's own effort")

    :ok = Agents.set_effort(agent.id, "high")
    assert Agents.get(agent.id).effort == "high"
    eventually(fn -> Agents.view(agent.id).effort_now == "high" end, "the effort in force")

    assert "--effort" in Loopyard.Claude.start_spec(Agents.get(agent.id), "tok").args

    # Anything that is not a level is Claude's own default again.
    :ok = Agents.set_effort(agent.id, "")
    assert Agents.get(agent.id).effort == nil
    eventually(fn -> Agents.view(agent.id).effort_now == "medium" end, "the default again")
    refute "--effort" in Loopyard.Claude.start_spec(Agents.get(agent.id), "tok").args
  end

  test "the token reaches the process and nothing else: not the record, not a file on disk",
       ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    ready(agent.id)

    {:ok, token} = Accounts.token(ctx.a.id)
    record = File.read!(Loopyard.Agents.Log.file(agent.id))
    # The stand-in repeats its token in its reply, which is the one place it shows.
    assert record =~ "echo: token " <> token
    refute record =~ "CLAUDE_CODE_OAUTH_TOKEN"
    assert String.split(record, token) |> length() == 2
    refute File.read!(Store.file(Loopyard.Account, ctx.a.id)) =~ token
  end

  test "messages sent while Claude works are all delivered, in order, to one process", ctx do
    agent = agent(ctx)
    for text <- ~w(one two three), do: :ok = Agents.send_message(agent.id, text)

    # What piled up while there was no process, or while Claude worked, goes
    # together: three messages take fewer than three turns.
    eventually(
      fn -> match?(%{phase: :ready, queued: 0}, Agents.view(agent.id).status) end,
      "all of it taken"
    )

    assert length(answers(agent.id, "echo:")) in 1..2
    assert Agents.get(agent.id).incarnation == 1
    assert ~w(one two three) == Enum.map(items(agent.id, :user), & &1.text)
  end

  test "a message sent mid-turn goes to Claude at once, and nothing waits", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "later")
    eventually(fn -> Agents.view(agent.id).status.phase == :working end, "Claude working")

    :ok = Agents.send_message(agent.id, "two")
    :ok = Agents.send_message(agent.id, "three")

    # With Claude already, as Claude Code takes what is typed while it works.
    assert %{queued: 0} = Agents.view(agent.id).status

    assert [_, %{text: "two", waiting: false}, %{text: "three", waiting: false}] =
             items(agent.id, :user)

    eventually(
      fn -> match?(%{phase: :ready, queued: 0}, Agents.view(agent.id).status) end,
      "all of it taken"
    )

    eventually(fn -> answers(agent.id, "echo:") != [] end, "what was sent mid-turn answered")
    assert Agents.get(agent.id).incarnation == 1
  end

  test "what waits for the machine can be taken back, and the rest goes together as one turn",
       ctx do
    agent = agent(ctx)
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")

    # No process can be started, so these wait here.
    for text <- ~w(one two three), do: :ok = Agents.send_message(agent.id, text)

    assert [%{text: "one", waiting: true, n: n}, %{waiting: true}, %{waiting: true}] =
             items(agent.id, :user)

    :ok = Agents.unsend(agent.id, n)
    assert %{queued: 2} = Agents.view(agent.id).status

    start_supervised!({LoopyardRunner.Link, ctx.link})
    eventually(fn -> answers(agent.id, "echo:") != [] end, "the two answered")
    ready(agent.id)
    # One answer for the two: they went as one turn.
    assert [_both] = answers(agent.id, "echo:")

    assert [%{gone: true}, %{text: "two", waiting: false}, %{text: "three", waiting: false}] =
             items(agent.id, :user)
  end

  test "a message sent while a question waits lets it go and is read as the reply", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "ask me")
    eventually(fn -> Agents.view(agent.id).status.waiting end, "the agent waiting")

    :ok = Agents.send_message(agent.id, "Let's talk about it first")
    eventually(fn -> "you said no" in said(agent.id) end, "Claude carrying on")

    # Not copied into each answer: the question says it was answered in a
    # message, and the message is one of its own.
    assert [%{status: :replied}] = items(agent.id, :question)
    assert Enum.any?(items(agent.id, :user), &(&1.text == "Let's talk about it first"))

    refute Agents.view(agent.id).status.waiting
  end

  test "a question waits for the person and the answer goes back to Claude", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "ask me")

    eventually(fn -> Agents.view(agent.id).status.waiting end, "the agent waiting")

    assert [%{status: :open, request_id: request, questions: [%{"question" => "Which color?"}]}] =
             items(agent.id, :question)

    assert {:error, _} = Agents.answer(agent.id, "no-such-request", :allow)
    :ok = Agents.answer(agent.id, request, {:answers, %{"Which color?" => "Blue"}})

    eventually(fn -> "you answered" in said(agent.id) end, "Claude carrying on")

    assert [%{status: :answered, answers: %{"Which color?" => "Blue"}}] =
             items(agent.id, :question)

    refute Agents.view(agent.id).status.waiting
    assert {:error, _} = Agents.answer(agent.id, request, :deny)
  end

  test "a permission request can be refused", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "permit this")

    eventually(fn -> items(agent.id, :permission) != [] end, "a permission card")

    assert [%{status: :open, tool: "Bash", description: "Remove x", request_id: request}] =
             items(agent.id, :permission)

    :ok = Agents.answer(agent.id, request, :deny)
    eventually(fn -> "you said no" in said(agent.id) end, "Claude hearing no")
    assert [%{status: :denied}] = items(agent.id, :permission)
  end

  describe "the shared settings for coding agents" do
    setup do
      was = Loopyard.Settings.get("agent_settings")
      on_exit(fn -> Loopyard.Settings.put("agent_settings", was) end)
      Loopyard.Settings.put("agent_settings", %{})
      :ok
    end

    test "reading outside the project is allowed without a card; a deletion still asks", ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "run ls -lhtA /Users/someone/Downloads")
      eventually(fn -> "you answered" in said(agent.id) end, "Claude allowed")

      # Answered by the settings, and kept out of the conversation.
      assert [%{status: :allowed, by: :settings} = ask] = items(agent.id, :permission)
      refute Loopyard.Inference.Tasks.in_conversation?(ask)
      record = File.read!(Loopyard.Agents.Log.file(agent.id))
      assert record =~ ~s("ly":"settings")

      :ok = Agents.send_message(agent.id, "run ls ~/Downloads; rm -rf x")

      eventually(
        fn -> Enum.any?(items(agent.id, :permission), &(&1.status == :open)) end,
        "a permission card"
      )
    end

    test "Always allow keeps the rule, and a second agent is not asked", ctx do
      first = agent(ctx)
      :ok = Agents.send_message(first.id, "run mix test test/a_test.exs")
      eventually(fn -> items(first.id, :permission) != [] end, "a permission card")
      assert [%{status: :open, request_id: request}] = items(first.id, :permission)

      :ok = Agents.always_allow(first.id, request)
      eventually(fn -> "you answered" in said(first.id) end, "the first allowed")
      assert [%{status: :allowed}] = items(first.id, :permission)

      assert %{"tool" => "Bash", "command" => "mix test"} in Loopyard.AgentSettings.get("claude")[
               "never_ask"
             ]

      second = agent(ctx)
      :ok = Agents.send_message(second.id, "run mix test test/b_test.exs --only fast")
      eventually(fn -> "you answered" in said(second.id) end, "the second allowed")
      assert [%{status: :allowed, by: :settings}] = items(second.id, :permission)

      # A rule for "mix test" is not one for anything joined to it.
      :ok = Agents.send_message(second.id, "run mix test && rm -rf x")

      eventually(
        fn -> Enum.any?(items(second.id, :permission), &(&1.status == :open)) end,
        "a permission card"
      )
    end

    # 2026-12-26: an agent on a machine whose own settings ask had a card for
    # every command, with nothing in its settings to stop it.
    test "an agent made by a person never asks, until it is turned off", ctx do
      {:ok, agent} =
        Agents.create(%{
          "folder" => System.tmp_dir!(),
          "machine_id" => ctx.machine.id,
          "account_id" => ctx.a.id
        })

      on_exit(fn -> Agents.archive(agent.id) end)
      :ok = Agents.send_message(agent.id, "run rm -rf y")
      eventually(fn -> "you answered" in said(agent.id) end, "run without asking")
      assert [%{status: :allowed, by: :settings}] = items(agent.id, :permission)

      :ok = Agents.set_never_ask(agent.id, false)
      :ok = Agents.send_message(agent.id, "run rm -rf z")

      eventually(
        fn -> Enum.any?(items(agent.id, :permission), &(&1.status == :open)) end,
        "it asks again"
      )
    end

    test "an agent set to never ask runs what waits and what comes; refusals hold", ctx do
      agent = agent(ctx)
      other = agent(ctx)
      :ok = Agents.send_message(agent.id, "run mix test && rm -rf x")
      eventually(fn -> items(agent.id, :permission) != [] end, "a permission card")
      assert [%{status: :open}] = items(agent.id, :permission)

      :ok = Agents.set_never_ask(agent.id, true)
      eventually(fn -> "you answered" in said(agent.id) end, "the waiting one allowed")
      # As the person's own answer: its card was drawn, and has to close.
      assert [%{status: :allowed} = item] = items(agent.id, :permission)
      assert item[:by] != :settings
      assert Loopyard.Inference.Tasks.in_conversation?(item)

      :ok = Agents.send_message(agent.id, "run rm -rf y")
      eventually(fn -> length(items(agent.id, :permission)) == 2 end, "the next one")

      eventually(
        fn -> Enum.all?(items(agent.id, :permission), &(&1.status == :allowed)) end,
        "allowed without a card"
      )

      # Its own setting: another agent still asks.
      :ok = Agents.send_message(other.id, "run rm -rf y")
      eventually(fn -> items(other.id, :permission) != [] end, "a permission card")
      assert [%{status: :open}] = items(other.id, :permission)

      :ok = Loopyard.AgentSettings.add("claude", "refuse", %{"tool" => "Bash", "command" => "rm"})
      :ok = Agents.send_message(agent.id, "run rm -rf z")

      eventually(
        fn -> Enum.any?(items(agent.id, :permission), &(&1.status == :denied)) end,
        "a refused command refused"
      )

      :ok =
        Loopyard.AgentSettings.add("claude", "always_ask", %{
          "tool" => "Bash",
          "command" => "git push"
        })

      :ok = Agents.send_message(agent.id, "run git push origin main")

      eventually(
        fn -> Enum.any?(items(agent.id, :permission), &(&1.status == :open)) end,
        "what always asks still asks"
      )
    end

    test "a refused command is refused without the person, and says so", ctx do
      :ok = Loopyard.AgentSettings.add("claude", "refuse", %{"tool" => "Bash", "command" => "rm"})
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "run rm -rf build")
      eventually(fn -> "you said no" in said(agent.id) end, "Claude refused")
      assert [%{status: :denied, by: :settings}] = items(agent.id, :permission)
    end

    test "Always allow is not offered for a deletion", ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "permit this")
      eventually(fn -> items(agent.id, :permission) != [] end, "a permission card")
      assert [%{request_id: request}] = items(agent.id, :permission)
      assert {:error, _} = Agents.always_allow(agent.id, request)
      assert Loopyard.AgentSettings.get("claude")["never_ask"] == [%{"reading" => true}]
    end
  end

  test "Claude Code's own safety check is allowed without stopping the person", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "risky delete")

    eventually(fn -> "you answered" in said(agent.id) end, "Claude allowed")

    assert [%{status: :allowed, reason: "Dangerous rm operation" <> _}] =
             items(agent.id, :permission)
  end

  test "a message to the agent's own sub-agent goes without asking anyone", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "ownagent, carry on")

    eventually(fn -> "you answered" in said(agent.id) end, "Claude allowed")
    assert [] = items(agent.id, :permission)
  end

  test "a hand-off addressed to one of this server's agents says the name it has now", ctx do
    agent = agent(ctx)
    to = Loopyard.Claude.session_name(agent)

    assert LoopyardWeb.Chat.handoff_to(%{input: %{"to" => to}}) == agent.name
    # A session Loopyard did not start, or an agent of another server.
    assert LoopyardWeb.Chat.handoff_to(%{input: %{"to" => "remote-access"}}) == "remote-access"

    assert LoopyardWeb.Chat.handoff_to(%{input: %{"to" => "Design (zzzzzzzzzz)"}}) ==
             "Design (zzzzzzzzzz)"
  end

  test "a screenshot Claude reads becomes an image in the conversation", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "shot please")
    eventually(fn -> "here is the screenshot" in said(agent.id) end, "the screenshot turn")

    assert [%{name: "Read", status: :ok, images: [%{sha: sha, media_type: "image/png"}]}] =
             items(agent.id, :tool)

    assert {:ok, path, "image/png"} = Artifacts.find(agent.id, sha)
    assert <<0x89, "PNG", _::binary>> = File.read!(path)
    refute File.read!(Loopyard.Agents.Log.file(agent.id)) =~ "iVBORw0KGgo"
  end

  test "an image the person attaches is stored once and sent to Claude", ctx do
    agent = agent(ctx)

    png =
      Base.decode64!(
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
      )

    :ok =
      Agents.send_message(agent.id, "look at this", [
        %{media_type: "image/png", data: Base.encode64(png)}
      ])

    ready(agent.id)

    assert [%{text: "look at this", images: [%{sha: sha}]}] = items(agent.id, :user)
    assert {:ok, path, "image/png"} = Artifacts.find(agent.id, sha)
    assert File.read!(path) == png
  end

  test "a PDF and a file of text go to Claude; a file it cannot read is only saved, by name",
       ctx do
    agent = agent(ctx)
    dir = Path.join(System.tmp_dir!(), "attach-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    file = fn name, bytes -> Path.join(dir, name) |> tap(&File.write!(&1, bytes)) end

    pdf = "%PDF-1.4\n%%EOF\n"
    {:ok, a} = Loopyard.Attachments.fit(file.("plan.pdf", pdf), "application/pdf", "plan.pdf")
    {:ok, b} = Loopyard.Attachments.fit(file.("rows.csv", "a,b\n1,2\n"), "text/csv", "rows.csv")

    zip = <<80, 75, 3, 4, 0, 255>>

    assert {:ok, %{file: ^zip, name: "x.zip"}} =
             Loopyard.Attachments.fit(file.("x.zip", zip), "", "x.zip")

    # The PDF is a document Claude reads, the CSV is text inside the message.
    assert [
             _,
             %{"type" => "document", "title" => "plan.pdf", "source" => %{"type" => "base64"}},
             %{"type" => "document", "title" => "rows.csv", "source" => %{"data" => "a,b\n1,2\n"}}
           ] =
             Loopyard.Inference.Protocol.user("read these", [a, b])["message"]["content"]

    :ok = Agents.send_message(agent.id, "read these", [a, b])
    ready(agent.id)

    # The PDF is kept once as a file and can be opened; the text is only named.
    assert [%{files: [%{name: "plan.pdf", sha: sha}, %{name: "rows.csv", sha: nil}]}] =
             items(agent.id, :user)

    assert {:ok, path, "application/pdf"} = Artifacts.find(agent.id, sha)
    assert File.read!(path) == pdf
  end

  test "interrupt ends the turn; the same process takes the next message", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "slow build")
    eventually(fn -> match?([%{status: :running}], items(agent.id, :tool)) end, "a running tool")
    assert phase(agent.id) == :working

    :ok = Agents.interrupt(agent.id)
    ready(agent.id)
    assert Enum.any?(items(agent.id, :note), &(&1.text == "Interrupted."))
    # The half-streamed text is settled, not left as if still arriving.
    refute Enum.any?(items(agent.id, :text), & &1.streaming)

    :ok = Agents.send_message(agent.id, "again")
    eventually(fn -> answers(agent.id, "turn 2") != [] end, "the next answer")
    assert Agents.get(agent.id).incarnation == 1
  end

  test "Stop reaches the runner across a missing input number", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "slow build")
    eventually(fn -> match?([%{status: :running}], items(agent.id, :tool)) end, "a running tool")
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)

    # A line recorded for delivery but lost before reaching the runner.
    :sys.replace_state(pid, fn state ->
      {_, message} = Loopyard.Inference.Protocol.request("get_settings")
      n = state.reader.input + 1
      flying = Map.put(state.reader.flying, n, {[], message})
      %{state | reader: %{state.reader | input: n, flying: flying}}
    end)

    :ok = Agents.interrupt(agent.id)
    ready(agent.id)
    assert Enum.any?(items(agent.id, :note), &(&1.text == "Interrupted."))
    assert Agents.get(agent.id).incarnation == 1
  end

  test "stop ends the process; the next message resumes the same session in a new one", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hi")
    ready(agent.id)
    first = session(agent.id)

    :ok = Agents.stop(agent.id)
    eventually(fn -> phase(agent.id) == :idle end, "the process ending")
    assert Enum.any?(items(agent.id, :note), &(&1.text == "Stopped."))

    :ok = Agents.send_message(agent.id, "hi again")
    eventually(fn -> length(answers(agent.id, "echo:")) == 2 end, "the second answer")
    assert List.last(answers(agent.id, "echo:")) =~ "session " <> first
    assert session(agent.id) == first
    assert Agents.get(agent.id).incarnation == 2
  end

  test "what Claude prints while the link is down arrives once the link is back, once", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "later please")
    eventually(fn -> phase(agent.id) == :working end, "the turn starting")

    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Agents.view(agent.id).status.online end, "the machine going offline")
    # The answer is printed now, with nobody listening.
    Process.sleep(1_300)
    assert answers(agent.id, "later:") == []

    start_supervised!({LoopyardRunner.Link, ctx.link})
    eventually(fn -> answers(agent.id, "later:") != [] end, "the answer arriving after reattach")
    ready(agent.id)
    assert [_once] = answers(agent.id, "later:")
    assert Agents.get(agent.id).incarnation == 1
  end

  test "the runner restarting mid-turn leaves Claude running: the turn completes, once", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "later please")
    eventually(fn -> phase(agent.id) == :working end, "the turn starting")

    mine = fn ->
      Enum.filter(LoopyardRunner.Procs.rows(), &String.starts_with?(elem(&1, 0), agent.id))
    end

    [{proc, _seq, os_pid}] = mine.()
    assert LoopyardRunner.Proc.kept?(proc)

    # What a runner switch does: the link goes, the runner's process goes
    # (its keeper stays), and a new runner takes it back.
    stop_supervised!(LoopyardRunner.Link)
    [{pid, _}] = Registry.lookup(LoopyardRunner.Registry, proc)
    :ok = DynamicSupervisor.terminate_child(LoopyardRunner.ProcSupervisor, pid)
    assert mine.() == []
    # The answer is printed now, with no runner holding the process.
    Process.sleep(1_300)
    {:ok, dir} = LoopyardRunner.Keeper.dir(LoopyardRunner.state_dir())
    {:ok, _} = LoopyardRunner.Proc.adopt(LoopyardRunner.Keeper.socket(dir, proc))
    start_supervised!({LoopyardRunner.Link, ctx.link})

    eventually(fn -> answers(agent.id, "later:") != [] end, "the answer after the switch")
    ready(agent.id)
    assert [_once] = answers(agent.id, "later:")
    assert [{^proc, _, ^os_pid}] = mine.()

    # The same process goes on: no new incarnation, nothing said to have ended.
    :ok = Agents.send_message(agent.id, "next")
    eventually(fn -> answers(agent.id, "turn 2") != [] end, "the same process answering")
    assert Agents.get(agent.id).incarnation == 1
    refute Enum.any?(items(agent.id, :note), &(&1.text =~ ~r/ended|exited|stopped/i))
  end

  test "a message sent again with its stamp goes once, also after the server restarts", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "only once", [], "Pat", "stamp-1")
    ready(agent.id)
    :ok = Agents.send_message(agent.id, "only once", [], "Pat", "stamp-1")

    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    Process.exit(pid, :kill)

    eventually(
      fn ->
        match?([{new, _}] when new != pid, Registry.lookup(Loopyard.Agents.Registry, agent.id))
      end,
      "a new server"
    )

    :ok = Agents.send_message(agent.id, "only once", [], "Pat", "stamp-1")
    :ok = Agents.send_message(agent.id, "only once", [], "Pat", "stamp-2")
    ready(agent.id)

    assert [_, _] = Enum.filter(items(agent.id, :user), &(&1.text == "only once"))
  end

  test "the steps of the last minutes are counted again from the record after a restart", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    ready(agent.id)

    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    before = :sys.get_state(pid).steps
    assert map_size(before) > 0
    Process.exit(pid, :kill)

    eventually(
      fn ->
        match?([{new, _}] when new != pid, Registry.lookup(Loopyard.Agents.Registry, agent.id))
      end,
      "a new server"
    )

    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    # The same minutes, the same counts: the bars do not start from nothing.
    eventually(fn -> :sys.get_state(pid)[:steps] == before end, "the steps counted again")
  end

  test "a line that is not valid text is kept as text and does not take the server down", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    ready(agent.id)

    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    %{proc: proc, seq: seq} = :sys.get_state(pid)

    # "caf" and "·" cut in half: 0xB7 alone is not a character.
    GenServer.cast(pid, {:runner, {:output, proc, seq + 1, <<"not json caf", 0xB7, " end">>}})
    GenServer.cast(pid, {:runner, {:output, proc, seq + 2, <<"{\"a\":\"x", 0xD7, "y\"}">>}})

    eventually(fn -> :sys.get_state(pid).seq >= seq + 2 end, "both lines taken")
    assert [{^pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    assert Process.alive?(pid)
  end

  # On a real machine, 2026-12-24: a line printed as the link came back was
  # taken before the ones held while it was down, which were then let go.
  test "a line that comes ahead of the ones held while the link was down loses none", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    ready(agent.id)

    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    %{proc: proc, seq: seq} = :sys.get_state(pid)
    say = &GenServer.cast(pid, {:runner, {:output, proc, seq + &1, "said #{&1}"}})
    said = fn -> agent.id |> log() |> then(&Regex.scan(~r/said (\d+)/, &1)) end
    nth = fn -> :sys.get_state(pid).seq - seq end

    say.(4)
    say.(5)
    assert nth.() == 0
    for n <- 1..5, do: say.(n)
    assert nth.() == 5
    assert for([_, n] <- said.(), do: String.to_integer(n)) == [1, 2, 3, 4, 5]

    # Some the runner let go of itself: what it still has is taken.
    say.(12)
    assert nth.() == 5
    for n <- 9..13, do: say.(n)
    assert nth.() == 13
  end

  defp log(id), do: File.read!(Loopyard.path(["agents", id, "log.jsonl"]))

  # The same with every line counted, in a process that is not there to be
  # asked: what is on its way already behind the first is passed over too.
  test "a line ahead of missing ones waits for them, and is taken alone only when they are gone",
       ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    ready(agent.id)

    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    LoopyardRunner.Proc.stop(:sys.get_state(pid).proc)
    eventually(fn -> :sys.get_state(pid).proc == nil end, "its process ended")
    proc = "stand-in-1"
    :sys.replace_state(pid, &%{&1 | proc: proc, seq: 6, ahead: nil})
    line = fn n -> GenServer.cast(pid, {:runner, {:output, proc, n, "line #{n}"}}) end
    seq = fn -> :sys.get_state(pid).seq end

    # 7 to 11 are missing: 12 and 13, on their way already, are passed over.
    line.(12)
    line.(13)
    assert seq.() == 6
    for n <- 7..13, do: line.(n)
    assert seq.() == 13
    assert :sys.get_state(pid).ahead == nil

    # Gone for good: asked for, and what comes begins with this one again.
    line.(20)
    assert seq.() == 13
    line.(20)
    assert seq.() == 20
    assert :sys.get_state(pid).ahead == nil
  end

  test "a line the server cannot read is set aside, said so, and not sent again", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> answers(agent.id, "echo:") != [] end, "the first answer")
    ready(agent.id)

    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)

    # A picture that cannot be kept: a file stands where its folder should.
    dir = Loopyard.path(["agents", agent.id, "artifacts"])
    File.rm_rf!(dir)
    File.write!(dir, "not a folder")

    picture =
      ~s({"type":"user","message":{"content":[{"type":"image","source":{"type":"base64","media_type":"image/png","data":"iVBORw0KGgo="}}]}})

    # Taken as its next line, whatever that is by now: numbered from out
    # here, a line of the process's own could come first under that number.
    :sys.replace_state(pid, fn %{proc: proc, seq: seq} = state ->
      line = {:runner, {:output, proc, seq + 1, picture}}
      {:noreply, state} = Loopyard.Agents.Server.handle_cast(line, state)
      state
    end)

    # The same server, still up, past that line: nothing left to be sent again.
    assert [{^pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)

    assert Enum.any?(
             items(agent.id, :note),
             &(&1[:text] =~ "could not be read and was set aside")
           )

    # And the next line is read as usual.
    File.rm!(dir)
    :ok = Agents.send_message(agent.id, "again")
    eventually(fn -> length(answers(agent.id, "echo:")) == 2 end, "the next answer")
  end

  test "an entry the record cannot be read back from is passed over, and the agent starts", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    ready(agent.id)
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    n = :sys.get_state(pid).n

    # As a version before this one may have kept it; and a line cut short.
    File.write!(
      Loopyard.path(["agents", agent.id, "log.jsonl"]),
      ~s({"k":"out","n":#{n + 1},"m":{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":7,"content":"x"}]}}}\n{"k":"out","n":),
      [:append]
    )

    down(pid)
    eventually(fn -> answers(agent.id, "echo:") != [] end, "what it said before")
    :ok = Agents.send_message(agent.id, "again")
    eventually(fn -> length(answers(agent.id, "echo:")) == 2 end, "the next answer")
    # What came after the line cut short is a line of its own.
    down(hd(for {pid, _} <- Registry.lookup(Loopyard.Agents.Registry, agent.id), do: pid))
    eventually(fn -> length(answers(agent.id, "echo:")) == 2 end, "both, read back")
  end

  test "with no room to write, an agent goes on, and its record is whole once there is", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    ready(agent.id)
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    %{log: log} = :sys.get_state(pid)
    # Written to a file opened for reading: refused, as by a full disk.
    :sys.replace_state(pid, fn state ->
      %{state | log: File.open!(Loopyard.Agents.Log.file(agent.id), [:read, :raw])}
    end)

    before = File.read!(Loopyard.Agents.Log.file(agent.id))
    :ok = Agents.send_message(agent.id, "again")
    eventually(fn -> length(answers(agent.id, "echo:")) == 2 end, "an answer all the same")
    ready(agent.id)
    assert File.read!(Loopyard.Agents.Log.file(agent.id)) == before

    :sys.replace_state(pid, &%{&1 | log: log})
    send(pid, :write_again)
    :sys.get_state(pid)
    numbers = for %{"n" => n} <- Loopyard.Agents.Log.read(agent.id), do: n
    assert numbers == Enum.to_list(1..:sys.get_state(pid).n)

    # Read back, it is all there.
    down(pid)
    eventually(fn -> is_map(Agents.view(agent.id)) end)
    assert length(answers(agent.id, "echo:")) == 2
  end

  test "an agent that keeps ending is left alone a while, and nothing else ends", ctx do
    agent = agent(ctx)
    # Left alone, it cannot archive itself when the test is over, and the next
    # test would find it among the agents.
    on_exit(fn -> Loopyard.Store.put(%{Agents.get(agent.id) | archived: true}) end)
    other = agent(ctx)
    :ok = Agents.send_message(other.id, "hello")
    ready(other.id)
    [{stays, _}] = Registry.lookup(Loopyard.Agents.Registry, other.id)
    supervisor = Process.whereis(Loopyard.Agents.Supervisor)

    for _ <- 1..8 do
      Agents.wake(agent.id)
      for {pid, _} <- Registry.lookup(Loopyard.Agents.Registry, agent.id), do: down(pid)
    end

    assert Agents.wake(agent.id) == :error
    assert Process.whereis(Loopyard.Agents.Supervisor) == supervisor
    assert [{^stays, _}] = Registry.lookup(Loopyard.Agents.Registry, other.id)
  end

  defp down(pid) do
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, _, _, _}, 1_000
  end

  test "a picture whose data is not text is passed over, not raised on" do
    block = %{"type" => "image", "source" => %{"type" => "base64", "data" => 5}}
    assert ^block = Artifacts.externalize("nobody", block)
  end

  test "a line from a Latin-1 process is given back as the text it meant" do
    clean = &Loopyard.Agents.Line.clean/1

    # "·" as the one byte 0xB7, and "×" as 0xD7: the characters, not "�".
    assert clean.(<<"6.3 Astra ", 0xB7, " best 2", 0xD7>>) == "6.3 Astra · best 2×"
    # What was already text is left alone beside it.
    assert clean.(<<"é · ", 0xB7>>) == "é · ·"

    # `\x{2019}` is how the old output said "’", and it is not JSON.
    line = ~S({"text":"I\x{2019}m \x{1F680}"})
    assert {:ok, %{"text" => "I’m 🚀"}} = line |> clean.() |> Jason.decode()
    assert clean.(~S(\x{D800} \x{110000})) == ~S(\x{D800} \x{110000})
  end

  test "a line with stray bytes is written as text, not refused" do
    path = Path.join(System.tmp_dir!(), "ly-log-#{System.unique_integer([:positive])}")
    {:ok, io} = File.open(path, [:write, :binary])
    entry = %{"m" => %{"content" => [<<"a", 0xB7, "b">>, %{"x" => <<0xD7>>}]}}
    assert :ok = Loopyard.Agents.Log.append(io, entry)
    File.close(io)

    assert {:ok, %{"m" => %{"content" => ["a\uFFFDb", %{"x" => "\uFFFD"}]}}} =
             path |> File.read!() |> Jason.decode()

    File.rm!(path)
  end

  test "the agent's server can die mid-turn and pick the same process back up", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "slow build")
    eventually(fn -> match?([%{status: :running}], items(agent.id, :tool)) end, "a running tool")

    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    Process.exit(pid, :kill)

    eventually(
      fn ->
        match?([{new, _}] when new != pid, Registry.lookup(Loopyard.Agents.Registry, agent.id))
      end,
      "a new server"
    )

    # Rebuilt from the record: still mid-turn, the tool still running.
    assert phase(agent.id) == :working
    assert [%{status: :running}] = items(agent.id, :tool)

    :ok = Agents.interrupt(agent.id)
    ready(agent.id)
    :ok = Agents.send_message(agent.id, "next")
    eventually(fn -> answers(agent.id, "turn 2") != [] end, "the same process answering")

    assert Agents.get(agent.id).incarnation == 1
    assert ["slow build", "next"] == Enum.map(items(agent.id, :user), & &1.text)
  end

  test "a message sent while the machine is offline is kept and delivered when it attaches",
       ctx do
    agent = agent(ctx)
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")

    :ok = Agents.send_message(agent.id, "are you there")
    assert %{phase: :idle, queued: 1, online: false} = Agents.view(agent.id).status

    # Even a restart of the agent's server does not lose it.
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    Process.exit(pid, :kill)

    eventually(
      fn -> match?(%{status: %{queued: 1}}, Agents.view(agent.id)) end,
      "the kept message"
    )

    start_supervised!({LoopyardRunner.Link, ctx.link})
    eventually(fn -> answers(agent.id, "echo:") != [] end, "the answer")
    assert [_one] = answers(agent.id, "echo:")
  end

  test "a message written while the machine is away reaches the process that kept running", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    ready(agent.id)

    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")
    :ok = Agents.send_message(agent.id, "still there?")

    eventually(
      fn -> match?(%{status: %{queued: 1}}, Agents.view(agent.id)) end,
      "the kept message"
    )

    start_supervised!({LoopyardRunner.Link, ctx.link})
    eventually(fn -> answers(agent.id, "turn 2") != [] end, "the answer from the same process")
    assert Agents.get(agent.id).incarnation == 1
    assert %{status: %{queued: 0}} = Agents.view(agent.id)
  end

  describe "a link that dies under a message" do
    # The machine still looks attached (the mothership has not noticed the
    # socket is gone), so the line is sent and goes nowhere.
    defp lose_the_link(ctx) do
      :sys.suspend(Loopyard.Machines)
      on_exit(fn -> :sys.resume(Loopyard.Machines) end)
      stop_supervised!(LoopyardRunner.Link)
      Process.sleep(150)
      assert Machines.attached?(ctx.machine.id)
    end

    defp link_again(ctx) do
      :sys.resume(Loopyard.Machines)
      eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")
      start_supervised!({LoopyardRunner.Link, ctx.link})
    end

    test "the message is delivered when the runner is back, once", ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "hello")
      ready(agent.id)

      lose_the_link(ctx)
      :ok = Agents.send_message(agent.id, "are you there")
      # Recorded as sent, which is all that could be known.
      assert %{phase: :working, queued: 0} = Agents.view(agent.id).status
      Process.sleep(300)
      assert answers(agent.id, "turn 2") == []

      link_again(ctx)
      eventually(fn -> answers(agent.id, "turn 2") != [] end, "the answer to the lost message")
      ready(agent.id)

      assert [_once] = answers(agent.id, "turn 2")
      assert Agents.get(agent.id).incarnation == 1
      assert ["hello", "are you there"] == Enum.map(items(agent.id, :user), & &1.text)
    end

    test "a line that arrives twice is written to Claude once", ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "hello")
      ready(agent.id)
      eventually(fn -> answers(agent.id, "turn 1") != [] end, "the first answer")

      # Line 2 was the message above (line 1 is Loopyard's own hello).
      again = Loopyard.Inference.Protocol.line(Loopyard.Inference.Protocol.user("hello"))
      proc = Agents.proc_id(Agents.get(agent.id))
      :ok = Machines.send_to(ctx.machine.id, {:input, proc, 2, again})
      :ok = Agents.send_message(agent.id, "next")
      eventually(fn -> answers(agent.id, "turn 2") != [] end, "the next answer")
      ready(agent.id)

      assert [_, _] = answers(agent.id, "echo:")
      assert answers(agent.id, "turn 3") == []
    end

    test "what a process never took goes to the next process, in order", ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "hello")
      ready(agent.id)
      proc = Agents.proc_id(Agents.get(agent.id))
      {^proc, _seq, os_pid} = Enum.find(LoopyardRunner.Procs.rows(), &(elem(&1, 0) == proc))

      lose_the_link(ctx)
      :ok = Agents.send_message(agent.id, "never arrived")
      System.cmd("kill", ["-9", Integer.to_string(os_pid)])
      link_again(ctx)

      # The process is gone with the message untaken: the next one is started
      # and given it, with nobody asking (at most three times in a while, see
      # "a process ended from outside": one that dies each time must not loop).
      eventually(fn -> length(answers(agent.id, "echo:")) == 2 end, "the message answered")
      ready(agent.id)

      :ok = Agents.send_message(agent.id, "and this")
      eventually(fn -> length(answers(agent.id, "echo:")) == 3 end, "the one after it")

      assert Agents.get(agent.id).incarnation == 2
      assert %{queued: 0} = Agents.view(agent.id).status

      assert ["hello", "never arrived", "and this"] ==
               Enum.map(items(agent.id, :user), & &1.text)
    end
  end

  describe "a process ended from outside" do
    defp end_process(id) do
      proc = Agents.proc_id(Agents.get(id))

      os_pid =
        eventually(
          fn ->
            with {_, _, os_pid} <-
                   Enum.find(LoopyardRunner.Procs.rows(), &(elem(&1, 0) == proc)),
                 do: os_pid
          end,
          "its process"
        )

      System.cmd("kill", ["-9", Integer.to_string(os_pid)])
      proc
    end

    # What the process itself was given, as the record of the wire has it.
    defp told(id) do
      Loopyard.Agents.Log.read(id)
      |> Enum.filter(&(&1["ly"] == "again"))
      |> inspect(limit: :infinity, printable_limit: :infinity)
    end

    defp again(id), do: Enum.filter(items(id, :note), &(&1.text =~ "started it again"))

    test "under a turn: it is started again, told to carry on, and nothing is red", ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "hello")
      ready(agent.id)
      session = session(agent.id)
      :ok = Agents.send_message(agent.id, "slow work")
      eventually(fn -> phase(agent.id) == :working end, "the turn")
      end_process(agent.id)

      eventually(fn -> again(agent.id) != [] end, "the pick up said")
      eventually(fn -> told(agent.id) =~ "process ended unexpectedly part-way" end, "it was told")
      ready(agent.id)

      assert Agents.get(agent.id).incarnation == 2
      assert session(agent.id) == session
      refute Enum.any?(items(agent.id, :note), &(&1.tone == :error))
    end

    test "with a command left running: it is started again and told what was lost", ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "bg build")
      eventually(fn -> Agents.view(agent.id).status.background == 1 end, "the command")
      eventually(fn -> phase(agent.id) == :ready end, "the turn's end")
      end_process(agent.id)

      eventually(fn -> again(agent.id) != [] end, "the pick up said")
      eventually(fn -> told(agent.id) =~ "running in the background" end, "it was told")
      assert told(agent.id) =~ "Start them again if the work still needs them."
    end

    test "with everything of Loopyard's on its machine: picked up when the machine is back",
         ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "hello")
      ready(agent.id)
      session = session(agent.id)
      :ok = Agents.send_message(agent.id, "slow work")
      eventually(fn -> phase(agent.id) == :working end, "the turn")
      proc = Agents.proc_id(Agents.get(agent.id))

      # The runner is gone first, so nobody is there to say how it ended.
      stop_supervised!(LoopyardRunner.Link)
      eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine offline")
      [{runner_side, _}] = Registry.lookup(LoopyardRunner.Registry, proc)
      keeper = :sys.get_state(runner_side).os_pid |> parent()
      Process.exit(runner_side, :kill)
      System.cmd("kill", ["-9", keeper])
      eventually(fn -> not LoopyardRunner.Proc.here?(proc) end, "the runner's side gone")
      eventually(fn -> LoopyardRunner.Keeper.ended?(proc) end, "its keeper gone")

      start_supervised!({LoopyardRunner.Link, ctx.link})
      eventually(fn -> again(agent.id) != [] end, "the pick up said")
      eventually(fn -> told(agent.id) =~ "part-way" end, "it was told")
      ready(agent.id)
      assert Agents.get(agent.id).incarnation == 2
      assert session(agent.id) == session
    end

    defp parent(os_pid) do
      {out, 0} = System.cmd("ps", ["-o", "ppid=", "-p", "#{os_pid}"])
      String.trim(out)
    end

    test "unknown to its machine, which cannot say it ended: nothing is started beside it", ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "slow work")
      eventually(fn -> phase(agent.id) == :working end, "the turn")
      Agents.from_runner(ctx.machine.id, {:gone, Agents.proc_id(Agents.get(agent.id))})
      eventually(fn -> phase(agent.id) == :idle end, "left")
      assert Agents.get(agent.id).incarnation == 1
    end

    test "between turns: nothing is started, and it is said calmly", ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "hello")
      ready(agent.id)
      end_process(agent.id)
      eventually(fn -> phase(agent.id) == :idle end, "its end")

      assert [%{tone: :info, text: text}] =
               Enum.filter(items(agent.id, :note), &(&1.text =~ "exit 137"))

      assert text =~ "The next message starts it again."
      assert Agents.get(agent.id).incarnation == 1
    end

    test "again and again: three times, then it waits for a person", ctx do
      agent = agent(ctx)

      for n <- 1..4 do
        :ok = Agents.send_message(agent.id, "slow #{n}")
        eventually(fn -> phase(agent.id) == :working end, "turn #{n}")
        end_process(agent.id)

        if n < 4 do
          eventually(fn -> length(again(agent.id)) == n end, "pick up #{n}")
          ready(agent.id)
        end
      end

      eventually(fn -> phase(agent.id) == :idle end, "it left alone")
      assert length(again(agent.id)) == 3

      assert [%{text: text}] = Enum.filter(items(agent.id, :note), &(&1.tone == :error))
      assert text =~ "It keeps happening"
      assert Agents.get(agent.id).incarnation == 4

      :ok = Agents.send_message(agent.id, "hello again")
      eventually(fn -> answers(agent.id, "echo:") != [] and phase(agent.id) == :ready end, "up")
    end
  end

  describe "moving to another account" do
    test "while nothing runs: the next start is on the other account, same session", ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "hi")
      ready(agent.id)
      first = session(agent.id)
      :ok = Agents.stop(agent.id)
      eventually(fn -> phase(agent.id) == :idle end, "the process ending")

      assert {:error, _} = Agents.move(agent.id, ctx.a.id)
      assert {:error, _} = Agents.move(agent.id, "nosuchaccount")
      :ok = Agents.move(agent.id, ctx.b.id)
      assert Agents.get(agent.id).account_id == ctx.b.id
      assert phase(agent.id) == :idle

      :ok = Agents.send_message(agent.id, "hi again")

      eventually(
        fn -> answers(agent.id, "token sk-ant-tok-b-") != [] end,
        "an answer from the other account"
      )

      assert hd(answers(agent.id, "token sk-ant-tok-b-")) =~ "session " <> first

      assert Enum.any?(
               notes(agent.id),
               &(&1[:from] == ctx.a.id and &1[:to] == ctx.b.id and
                   &1.detail =~ "Nothing was running")
             )
    end

    test "while idle but running: restarts on the other account without a word to Claude", ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "hi")
      ready(agent.id)

      :ok = Agents.move(agent.id, ctx.b.id)

      eventually(
        fn -> Agents.get(agent.id).incarnation == 2 and phase(agent.id) == :ready end,
        "the restart"
      )

      assert Enum.any?(notes(agent.id), &(&1[:to] == ctx.b.id and &1.detail =~ "between turns"))
      # Nothing was asked of Claude: still one turn.
      assert [_only] = answers(agent.id, "echo:")
      refute Agents.view(agent.id).status.moving
    end

    test "between turns with a command still in the background: Claude is told it was cut off",
         ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "bg build")
      ready(agent.id)
      # The turn is over and the process takes input, yet work is going on.
      assert Agents.view(agent.id).status.background == 1

      :ok = Agents.move(agent.id, ctx.b.id)

      eventually(
        fn -> answers(agent.id, "echo: token sk-ant-tok-b-") != [] end,
        "Claude continuing on the other account"
      )

      ready(agent.id)
      assert Agents.view(agent.id).status.background == 0

      # No note was asked for: it was between turns, and all it knew is in the
      # conversation. It is told what the move stopped.
      texts = Enum.map(notes(agent.id), & &1.text)
      assert "Asked the agent to continue." in texts
      refute "Asked the agent for a note of where it is, before moving." in texts

      assert Enum.any?(
               notes(agent.id),
               &(&1[:to] == ctx.b.id and &1.detail =~ "between turns" and
                   &1.detail =~ "Stopped in the background: sleep 600")
             )

      assert Loopyard.Inference.Handoff.continue_prompt(:between, [], ["sleep 600"]) =~
               "stopped before they finished: sleep 600"
    end

    test "mid-task: Claude leaves a note, then continues on the other account", ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "slow build")

      eventually(
        fn -> match?([%{status: :running}], items(agent.id, :tool)) end,
        "a running tool"
      )

      first = session(agent.id)

      :ok = Agents.move(agent.id, ctx.b.id, :drain)
      assert {:error, _} = Agents.move(agent.id, ctx.b.id, :now)

      eventually(
        fn -> answers(agent.id, "token sk-ant-tok-b-") != [] end,
        "Claude continuing on the other account"
      )

      ready(agent.id)

      # The note was written on the old account, the continuation on the new,
      # both in the same session.
      assert [note] = answers(agent.id, "token sk-ant-tok-a-")
      assert [continued] = answers(agent.id, "token sk-ant-tok-b-")
      assert note =~ "session " <> first and continued =~ "session " <> first
      assert Agents.get(agent.id).account_id == ctx.b.id
      assert Agents.get(agent.id).incarnation == 2

      texts = Enum.map(notes(agent.id), & &1.text)
      assert "Asked the agent for a note of where it is, before moving." in texts
      assert "Asked the agent to continue." in texts
      assert Enum.any?(notes(agent.id), &(&1[:to] == ctx.b.id and &1.detail =~ "left a note"))
      # The person's own messages are untouched by Loopyard's.
      assert ["slow build"] == Enum.map(items(agent.id, :user), & &1.text)
      refute Agents.view(agent.id).status.moving
    end

    test "mid-task, now: stopped as it is, and what was cut off is named", ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "slow build")

      eventually(
        fn -> match?([%{status: :running}], items(agent.id, :tool)) end,
        "a running tool"
      )

      :ok = Agents.move(agent.id, ctx.b.id, :now)

      eventually(
        fn -> answers(agent.id, "token sk-ant-tok-b-") != [] end,
        "Claude continuing on the other account"
      )

      assert answers(agent.id, "token sk-ant-tok-a-") == []
      assert [%{status: :interrupted}] = items(agent.id, :tool)

      assert Enum.any?(
               notes(agent.id),
               &(&1[:to] == ctx.b.id and &1.detail =~ "Stopped as it was" and &1.detail =~ "Bash")
             )
    end

    test "an account that is out of quota is not asked for a note it could not write", ctx do
      {:ok, out} =
        Accounts.add(
          "out-#{System.unique_integer([:positive])}",
          "sk-ant-tok-out-" <> String.duplicate("x", 40)
        )

      agent = agent(ctx, %{"account_id" => out.id})
      :ok = Agents.send_message(agent.id, "slow build")

      eventually(
        fn -> match?([%{status: :running}], items(agent.id, :tool)) end,
        "a running tool"
      )

      assert Accounts.out?(Accounts.get(out.id))

      :ok = Agents.move(agent.id, ctx.b.id, :drain)

      eventually(
        fn -> answers(agent.id, "token sk-ant-tok-b-") != [] end,
        "Claude continuing on the other account"
      )

      refute "Asked the agent for a note of where it is, before moving." in Enum.map(
               notes(agent.id),
               & &1.text
             )

      assert Enum.any?(
               notes(agent.id),
               &(&1[:to] == ctx.b.id and &1.detail =~ "Stopped as it was")
             )
    end
  end

  test "a lost process retires its outstanding proposal", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    ready(agent.id)
    proc = Agents.proc_id(Agents.get(agent.id))
    request = %{"kind" => "confirm", "what" => "Publish a draft"}
    Agents.from_runner(agent.machine_id, {:propose, proc, "old", request})
    assert [%{ref: "old"}] = Agents.summary(agent.id).proposals

    Agents.from_runner(agent.machine_id, {:gone, proc})
    assert Agents.summary(agent.id).proposals == []
    assert {:error, _} = Agents.decide(agent.id, "old", true)
  end

  test "moving across providers clears live settings even after replay", ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "remember this")
    eventually(fn -> Agents.view(agent.id).meter[:context] == 20_000 end)
    ready(agent.id)
    :ok = Agents.stop(agent.id)
    eventually(fn -> phase(agent.id) == :idle end)
    :ok = Agents.set_effort(agent.id, "high")
    :ok = Agents.set_model(agent.id, "opus")
    :ok = Agents.move(agent.id, codex.id)
    # On Codex: its first model, as New agent offers, not the CLI's default.
    assert %{session_id: nil, model: "gpt-6.3-astra", effort: nil} = Agents.get(agent.id)
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    Process.exit(pid, :kill)

    eventually(fn ->
      match?([{new, _}] when new != pid, Registry.lookup(Loopyard.Agents.Registry, agent.id))
    end)

    assert Agents.view(agent.id).meter == %{}
    assert answers(agent.id, "echo:") != []
    :ok = Agents.set_effort(agent.id, "xhigh")
    :ok = Agents.set_model(agent.id, "gpt-test")
    :ok = Agents.move(agent.id, ctx.a.id)
    # Back on Claude: Opus, as New agent offers first, not the account's default.
    assert %{session_id: nil, model: "opus", effort: nil} = Agents.get(agent.id)
  end

  test "a Codex session id on the first line still gets the previous conversation", ctx do
    {:ok, codex} = Accounts.add_codex("Codex", "sk-proj-" <> String.duplicate("x", 40))
    on_exit(fn -> Accounts.remove(codex.id) end)
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "remember this")
    eventually(fn -> answers(agent.id, "echo:") != [] end)
    ready(agent.id)

    eventually(fn -> Agents.view(agent.id).meter[:context] == 20_000 end)
    :ok = Agents.set_effort(agent.id, "high")
    assert Agents.get(agent.id).effort == "high"

    # The bridge below is a stand-in, but the runner still looks for the
    # program it names after `--` (codex-acp) and fetches it first when the
    # machine has none. This test once passed only where the person's own
    # tools folder happened to hold one; it keeps a stand-in of its own.
    tools = Application.fetch_env!(:loopyard_runner, :tools_dir)
    kept = Path.join([tools, "codex-acp", "0.0.1"])
    program = Path.join([kept, "node_modules", ".bin", "codex-acp"])
    File.mkdir_p!(Path.dirname(program))
    File.write!(program, "#!/bin/sh\nexit 0\n")
    File.chmod!(program, 0o755)
    on_exit(fn -> File.rm_rf!(kept) end)

    # A bridge that answers the initial request with the new session id.
    script = ~S"""
    read -r request
    echo '{"type":"system","subtype":"init","session_id":"new-codex","model":"gpt-test"}'
    cat >/dev/null
    """

    bridge = %{"command" => "/bin/sh", "args" => ["-c", script, "bridge"]}
    Machines.learned(ctx.machine.id, &Map.put(&1, "acp", bridge))
    eventually(fn -> Machines.facts(ctx.machine.id)["acp"] == bridge end)
    :ok = Agents.move(agent.id, codex.id)
    eventually(fn -> session(agent.id) == "new-codex" end)
    assert Agents.get(agent.id).effort == nil
    assert Agents.view(agent.id).meter == %{}

    eventually(fn ->
      Enum.any?(Loopyard.Agents.Log.read(agent.id), fn row ->
        row["ly"] == "rebuild" and Jason.encode!(row["m"]) =~ "remember this"
      end)
    end)
  end

  test "a turn refused at the old account's limit is answered on the new one, unasked", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "refuse please")

    eventually(
      fn -> Enum.any?(notes(agent.id), &(&1.text =~ "weekly limit")) end,
      "the refusal"
    )

    eventually(fn -> phase(agent.id) == :ready end, "the turn ending")
    :ok = Agents.move(agent.id, ctx.b.id, :drain)

    eventually(
      fn -> answers(agent.id, "token sk-ant-tok-b-") != [] end,
      "Claude answering on the new account without being asked again"
    )

    assert Enum.any?(
             items(agent.id, :user) ++ notes(agent.id),
             &(&1[:text] == "Asked the agent to continue.")
           )
  end

  test "a model Claude refuses to change to (at its limit) is not shown as the one set", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    ready(agent.id)
    :ok = Agents.set_model(agent.id, "opus")
    eventually(fn -> Agents.get(agent.id).model == "opus" end, "the first switch")

    :ok = Agents.set_model(agent.id, "limited-model")

    eventually(
      fn -> Enum.any?(items(agent.id, :note), &(&1[:refused] == "limited-model")) end,
      "the refusal said"
    )

    assert Agents.get(agent.id).model == "opus"
    assert [%{why: "its limit is reached"}] = Enum.filter(items(agent.id, :note), & &1[:refused])
  end

  test "a model refused at a limit of its own is kept on the account until it resets", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "resets 3600")
    eventually(fn -> items(agent.id, :wait) != [] end, "the refusal")

    # The fake names its limit "5-hour": the account's, not a model's.
    assert Loopyard.Accounts.get(agent.account_id).models_out in [nil, %{}]

    :ok = Agents.send_message(agent.id, "fable-out")

    eventually(
      fn -> is_integer((Loopyard.Accounts.get(agent.account_id).models_out || %{})["fable"]) end,
      "Fable kept as out"
    )

    account = Loopyard.Accounts.get(agent.account_id)
    assert Loopyard.Accounts.model_back(account, "Fable 5.2")
    refute Loopyard.Accounts.model_back(account, "Opus 5.5")

    assert LoopyardWeb.Models.model_out(Agents.get(agent.id), "Fable 5.2") =~
             "Limit reached · back in"
  end

  describe "a limit with a known reset" do
    defp waits(id), do: items(id, :wait)

    test "is waited for, and the agent goes on by itself when it resets", ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "resets 1")

      eventually(fn -> match?([%{status: :waiting, try: 0}], waits(agent.id)) end, "the wait")
      assert is_integer(Agents.status(Agents.get(agent.id)).resumes_in)

      eventually(fn -> match?([%{status: :resumed}], waits(agent.id)) end, "going on")

      eventually(
        fn -> answers(agent.id, "echo: ") |> Enum.any?() end,
        "Claude answering the turn it was refused"
      )

      assert Enum.any?(
               notes(agent.id),
               &(&1.text == "The limit reset. Asked the agent to go on.")
             )

      assert Agents.status(Agents.get(agent.id)).resumes_in == nil
    end

    test "is still waited for after the agent's server restarts", ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "resets 2")
      eventually(fn -> match?([%{status: :waiting}], waits(agent.id)) end, "the wait")

      [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
      Process.exit(pid, :kill)

      eventually(
        fn ->
          match?([{new, _}] when new != pid, Registry.lookup(Loopyard.Agents.Registry, agent.id))
        end,
        "a new server"
      )

      assert [%{status: :waiting}] = waits(agent.id)
      eventually(fn -> match?([%{status: :resumed}], waits(agent.id)) end, "going on")
      eventually(fn -> answers(agent.id, "echo: ") != [] end, "Claude answering")
    end

    test "is not waited for once the person says not to", ctx do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "resets 2")
      eventually(fn -> match?([%{status: :waiting}], waits(agent.id)) end, "the wait")

      :ok = Agents.dont_wait(agent.id)
      assert [%{status: :cancelled}] = waits(agent.id)
      assert Agents.status(Agents.get(agent.id)).resumes_in == nil

      Process.sleep(2_500)
      assert answers(agent.id, "echo: ") == []
      refute Enum.any?(notes(agent.id), &(&1.text =~ "Asked the agent to go on"))
    end

    test "long past, read back from the record, is not gone on with", ctx do
      agent = agent(ctx)
      # Refused at a limit that reset a day ago.
      :ok = Agents.send_message(agent.id, "resets -86400")

      eventually(
        fn -> Enum.any?(notes(agent.id), &(&1.text =~ "5-hour limit")) end,
        "the refusal"
      )

      eventually(fn -> phase(agent.id) == :ready end, "the turn ending")
      assert waits(agent.id) == []
      [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)

      Process.exit(pid, :kill)

      eventually(
        fn ->
          match?([{new, _}] when new != pid, Registry.lookup(Loopyard.Agents.Registry, agent.id))
        end,
        "a new server"
      )

      Process.sleep(500)
      assert waits(agent.id) == []
    end

    test "refused again after going on, tries a few more times, then stops", ctx do
      agent = agent(ctx)
      # Every turn is refused, the ones it goes on with too.
      :ok = Agents.send_message(agent.id, "resets-always 1")

      eventually(
        fn -> Enum.map(waits(agent.id), & &1.status) == [:resumed, :resumed, :resumed] end,
        "the reset, then two tries"
      )

      Process.sleep(1_000)
      assert length(waits(agent.id)) == 3
      assert Agents.status(Agents.get(agent.id)).resumes_in == nil
    end
  end

  test "a session that cannot be resumed is started over from Loopyard's own record", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "first thing")
    ready(agent.id)
    :ok = Agents.stop(agent.id)
    eventually(fn -> phase(agent.id) == :idle end, "the process ending")

    # As if this account's CLI has no such session.
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)

    :sys.replace_state(pid, fn state ->
      %{state | agent: Store.put(%{state.agent | session_id: "lost"})}
    end)

    :ok = Agents.send_message(agent.id, "second thing")
    eventually(fn -> length(answers(agent.id, "echo:")) == 3 end, "the rebuilt session answering")

    assert "sess-" <> _ = session(agent.id)
    texts = Enum.map(notes(agent.id), & &1.text)
    assert Enum.any?(texts, &(&1 =~ "could not be resumed"))
    assert "Gave the agent the record of this conversation to continue from." in texts
    assert ["first thing", "second thing"] == Enum.map(items(agent.id, :user), & &1.text)
  end

  test "a start that fails says why and does not loop", ctx do
    # A folder cannot be made underneath a file.
    agent = agent(ctx, %{"folder" => "/etc/hosts/project"})
    :ok = Agents.send_message(agent.id, "hello")

    eventually(
      fn -> Enum.any?(notes(agent.id), &(&1.text =~ "Could not start: cannot use")) end,
      "the reason"
    )

    assert phase(agent.id) == :idle
    assert %Agent{incarnation: 1} = Agents.get(agent.id)
  end

  test "a process on the runner that no agent answers for is ended", ctx do
    {:started, "ghost.1", os_pid} =
      LoopyardRunner.Procs.start("ghost.1", %{
        cmd: "/bin/cat",
        args: [],
        cwd: System.tmp_dir!(),
        env: %{}
      })

    stop_supervised!(LoopyardRunner.Link)
    start_supervised!({LoopyardRunner.Link, ctx.link})

    eventually(
      fn -> Registry.lookup(LoopyardRunner.Registry, "ghost.1") == [] end,
      "the stray process ending"
    )

    assert LoopyardRunner.OS.alive([os_pid]) == []
  end

  describe "a machine's vnc:// or ssh:// address in what Claude writes" do
    setup do
      {mac, _} = joined("Brad's Mac mini #{System.unique_integer([:positive])}")
      on_exit(fn -> Machines.remove(mac.id) end)

      facts = %{"hostname" => "minibox", "names" => ["Attic-Mini.local", "10.77.1.186"]}
      :ok = Machines.attach(mac.id, self(), facts, [], :direct)
      {:ok, mac: mac, there: %{at: mac.id}}
    end

    defp said(text, there),
      do: text |> Loopyard.Markdown.to_html(there) |> Phoenix.HTML.safe_to_string()

    test "opens that machine here, by any name or address it has", ctx do
      slug =
        ctx.mac.name |> String.downcase() |> String.replace("'", "") |> String.replace(" ", "-")

      for host <- [
            "Attic-Mini.local",
            "attic-mini",
            "10.77.1.186",
            "minibox",
            slug <> ".local",
            "localhost"
          ] do
        out = said("Go to `vnc://#{host}` or ssh://brad@#{host}.", ctx.there)

        assert out =~
                 ~s(href="/machines/#{ctx.mac.id}/screen?in=viewer" data-shell="window">vnc://#{host}</a></code>)

        assert out =~
                 ~s(href="/machines/#{ctx.mac.id}/terminal" data-shell="window">ssh://brad@#{host}</a>.)
      end

      assert said("[the mini](vnc://attic-mini:5900)", ctx.there) =~
               ~s(href="/machines/#{ctx.mac.id}/screen?in=viewer" data-shell="window">the mini</a>)
    end

    test "any other host is the system's to open, and an address two machines have is neither's",
         ctx do
      assert said("vnc://10.9.9.9", ctx.there) =~ ~s(href="vnc://10.9.9.9">vnc://10.9.9.9</a>)
      assert said("vnc://attic-mini:5999", ctx.there) =~ ~s(href="vnc://attic-mini:5999")

      {twin, _} = joined("Twin #{System.unique_integer([:positive])}")
      on_exit(fn -> Machines.remove(twin.id) end)
      :ok = Machines.attach(twin.id, self(), %{"names" => ["10.77.1.186"]}, [], :direct)
      assert said("vnc://10.77.1.186", ctx.there) =~ ~s(href="vnc://10.77.1.186")
    end

    test "two machines named alike here are told apart by their own network names", ctx do
      {twin, _} = joined(String.upcase(ctx.mac.name))
      on_exit(fn -> Machines.remove(twin.id) end)

      slug =
        ctx.mac.name |> String.downcase() |> String.replace("'", "") |> String.replace(" ", "-")

      assert Machines.named(slug) == nil

      :ok = Machines.attach(twin.id, self(), %{"names" => [slug <> ".local"]}, [], :direct)
      assert Machines.named(slug <> ".local") == {:ok, twin.id}
      assert Machines.named("attic-mini.local") == {:ok, ctx.mac.id}
    end

    test "commands, Git remotes, passwords and other readers' pages stay as written", ctx do
      block = said("```\nopen vnc://attic-mini\n```", ctx.there)
      refute block =~ "<a "

      for address <- [
            "ssh://git@attic-mini/repo.git",
            "vnc://brad:secret@attic-mini",
            "vnc://localhost:50123",
            "ssh://-oProxyCommand=x"
          ] do
        refute said("`#{address}`", ctx.there) =~ "<a ", address
        refute said(address, ctx.there) =~ "/machines/", address
      end

      # Not an owner's page: nothing is said of the machines here.
      for there <- [nil, %{host: "10.0.1.1", ports: [], at: nil}] do
        refute said("vnc://attic-mini", there) =~ "/machines/"
        refute said("`vnc://attic-mini`", there) =~ "<a "
      end

      refute said(~s(vnc://attic-mini"onclick="x <b>), ctx.there) =~ ~s("onclick)
    end
  end

  describe "a link to localhost in what Claude writes" do
    alias Loopyard.Markdown

    defp html(text, there), do: text |> Markdown.to_html(there) |> Phoenix.HTML.safe_to_string()

    test "goes to the host the page was reached at, words and all" do
      out =
        html("Preview: http://localhost:4102/apps/email/vs/hey.", %{host: "10.0.1.77", ports: []})

      assert out =~ ~s(href="https://10.0.1.77:4102/apps/email/vs/hey")
      assert out =~ ">https://10.0.1.77:4102/apps/email/vs/hey</a>"
      refute out =~ "localhost"
    end

    test "a link to this machine's own network address goes where the reader can reach it" do
      # The address a forwarded port was given at home, read on the machine
      # (or, the same way, over the relay at its name).
      case Loopyard.CLI.reachable() do
        [ip | _] ->
          out = html("Open https://#{ip}:4114/home", %{host: "localhost", ports: []})
          assert out =~ ~s(href="http://localhost:4114/home")
          refute out =~ ip

        [] ->
          :ok
      end

      # Another machine's address is not this one's to move.
      assert html("Open https://192.0.2.9:4114/home", %{host: "localhost", ports: []}) =~
               ~s(href="https://192.0.2.9:4114/home")
    end

    test "goes to Loopyard's port when Claude wrote the agent's own" do
      there = %{host: "10.0.1.77", ports: [%{port: 3000, listen: 4102}]}

      assert html("[the app](http://127.0.0.1:3000/x)", there) =~
               ~s(href="https://10.0.1.77:4102/x")

      assert html("http://localhost:4102", there) =~ ~s(href="https://10.0.1.77:4102")
    end

    test "leaves a command, another site and a reader on the machine alone" do
      there = %{host: "10.0.1.77", ports: []}
      assert html("`curl http://localhost:3000`", there) =~ "curl http://localhost:3000"
      assert html("https://example.com:8080/a", there) =~ ~s(href="https://example.com:8080/a")
      assert html("http://localhost:3000", nil) =~ ~s(href="http://localhost:3000")
    end
  end
end
