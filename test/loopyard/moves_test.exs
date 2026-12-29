defmodule Loopyard.MovesTest do
  # Continuing an agent on another machine, end to end: the mothership, two
  # real runner links in this VM (so two machines that happen to share a
  # disk), real folders, and the stand-in for Claude Code that keeps
  # sessions by folder as the real one does (test/support/fake_claude_sessions).
  use Loopyard.Case, async: false

  alias Loopyard.Moves

  setup ctx do
    Loopyard.Shapes.watch()
    # Outside any repository: a folder inside one travels with it.
    tmp =
      LoopyardRunner.Roots.real(
        Path.join(System.tmp_dir!(), "ly-moves-#{System.unique_integer([:positive])}")
      )

    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf(tmp) end)
    {second, link} = joined("second-#{System.unique_integer([:positive])}")
    start_supervised!({LoopyardRunner.Link, Keyword.put(link, :name, :second_link)}, id: :second)
    eventually(fn -> Machines.attached?(second.id) end)
    on_exit(fn -> Machines.remove(second.id) end)

    # Claude Code's own folder, for the stand-in and for the runner that carries its sessions.
    claude = Path.join(tmp, "claude")
    wrapper = Path.join(tmp, "claude-cmd")
    fake = Path.expand("../support/fake_claude_sessions", __DIR__)
    File.write!(wrapper, "#!/bin/sh\nFAKE_CLAUDE_HOME='#{claude}' exec '#{fake}' \"$@\"\n")
    File.chmod!(wrapper, 0o755)
    was = Application.get_env(:loopyard, :claude_cmd)
    Application.put_env(:loopyard, :claude_cmd, wrapper)
    claude_was = Application.get_env(:loopyard_runner, :claude_dir)
    Application.put_env(:loopyard_runner, :claude_dir, claude)

    on_exit(fn ->
      Application.put_env(:loopyard, :claude_cmd, was)
      Application.put_env(:loopyard_runner, :claude_dir, claude_was)
    end)

    from = Path.join(tmp, "old/shop")
    File.mkdir_p!(Path.join(from, "lib"))
    File.write!(Path.join(from, "lib/shop.ex"), "defmodule Shop do\nend\n")
    File.write!(Path.join(from, ".env"), "SECRET=1\n")
    File.write!(Path.join(from, "run.sh"), "#!/bin/sh\n")
    File.chmod!(Path.join(from, "run.sh"), 0o755)
    File.ln_s!("lib/shop.ex", Path.join(from, "link"))

    {:ok,
     Map.merge(ctx, %{
       tmp: tmp,
       second: second,
       from: from,
       to: Path.join(tmp, "new/shop"),
       claude: claude
     })}
  end

  defp moving_agent(ctx, folder \\ nil),
    do: agent(ctx, %{"folder" => folder || ctx.from, "name" => "shop"})

  defp listing(dir) do
    for path <- Path.wildcard(Path.join(dir, "**"), match_dot: true), into: %{} do
      stat = File.lstat!(path, time: :posix)

      what =
        case stat.type do
          :regular -> {:file, stat.mode, stat.mtime, :crypto.hash(:sha256, File.read!(path))}
          :symlink -> {:link, File.read_link!(path)}
          other -> {other, stat.mode}
        end

      {Path.relative_to(path, dir), what}
    end
  end

  defp notes(id),
    do:
      for(
        %{kind: :note, text: text} = n <- Agents.view(id).items,
        is_binary(text),
        do: {text, n[:detail]}
      )

  defp moved?(id, ctx), do: Agents.get(id).machine_id == ctx.second.id

  # On the new machine; or said why not, rather than only "never".
  defp arrived(agent, ctx, tries \\ 600) do
    cond do
      moved?(agent.id, ctx) ->
        true

      tries == 0 or match?(%{move: %{outcome: {:failed, _}}}, Agents.view(agent.id)) ->
        flunk("not moved: #{inspect(Agents.view(agent.id), limit: 80)}")

      true ->
        Process.sleep(25)
        arrived(agent, ctx, tries - 1)
    end
  end

  defp steps(id), do: Map.new(Agents.view(id).move.steps, &{&1.id, &1.state})

  defp arriving(dir),
    do: Path.wildcard(Path.join(dir, "**/.loopyard-arriving-*"), match_dot: true)

  defp plan(agent, ctx, opts \\ %{}),
    do: Agents.move_plan(agent.id, ctx.second.id, Map.merge(%{"path" => ctx.to}, opts))

  test "what a move would be is worked out before anything changes", ctx do
    agent = moving_agent(ctx)
    plan = plan(agent, ctx)

    assert plan["ok"] == true
    assert plan["one"] and plan["going"] == ["."]
    assert plan["bytes"] > 0 and plan["files"] == 4
    assert plan["to_folder"] == Loopyard.Folders.tilde(ctx.to, ctx.second.home || "/")
    assert is_integer(plan["free"])
    texts = Enum.map(plan["checks"], & &1["text"])
    assert Enum.any?(texts, &(&1 =~ "It fits"))
    assert Enum.any?(texts, &(&1 =~ "is free on #{ctx.second.name}"))
    assert Enum.any?(texts, &(&1 =~ "No dev servers are open"))
    assert Enum.any?(texts, &(&1 =~ "The same account"))
    refute File.exists?(ctx.to)
    assert Agents.get(agent.id).machine_id == ctx.machine.id
  end

  test "the same path is taken on the new machine: said, with nothing written over it", ctx do
    agent = moving_agent(ctx)
    # Both machines are this one here, so the same path is the folder itself.
    plan = Agents.move_plan(agent.id, ctx.second.id)

    assert plan["ok"] == false
    assert Enum.any?(plan["checks"], &(&1["ok"] == false and &1["text"] =~ "is there already"))
    assert [%{"taken" => true, "offer" => offer}] = plan["units"]
    assert offer =~ "shop-2"
    assert {:error, "This move cannot be made" <> _} = Agents.move_machine(agent.id, plan)
    assert Agents.view(agent.id).move == nil
  end

  # One VM holds both runners here, and what a process prints goes out by
  # the first one's link: so an agent can only be seen running on the
  # first machine (`ctx.machine`). A test that runs it after the move
  # moves it from the second machine to the first; one that runs it before
  # moves it the other way. The run with two real runners does both.
  defp back_plan(agent, ctx, opts \\ %{}),
    do: Agents.move_plan(agent.id, ctx.machine.id, Map.merge(%{"path" => ctx.to}, opts))

  test "an agent that never ran is moved at once, and starts on the new machine with the next message",
       ctx do
    agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop", "machine_id" => ctx.second.id})
    before = listing(ctx.from)

    assert :ok = Agents.move_machine(agent.id, back_plan(agent, ctx))

    eventually(
      fn -> Agents.get(agent.id).machine_id == ctx.machine.id end,
      "the agent being on the new machine"
    )

    moved = Agents.get(agent.id)
    assert Agents.full_folder(moved) == ctx.to
    # The same folder there, and the old one as it was.
    assert listing(ctx.to) == before
    assert listing(ctx.from) == before
    assert arriving(ctx.tmp) == []
    assert Moves.kept(agent.id) == nil

    assert [{"Continued on " <> name, detail}] =
             Enum.filter(notes(agent.id), &(elem(&1, 0) =~ "Continued"))

    assert name == ctx.machine.name <> "."
    assert detail =~ "is still there, as it was"

    view = Agents.view(agent.id).move
    assert view.outcome == :done
    assert steps(agent.id)["finish"] == :skipped and steps(agent.id)["place"] == :done
    assert steps(agent.id)["start"] == :skipped

    # It starts there, in the new folder, told where it is.
    :ok = Agents.send_message(agent.id, "hello")

    eventually(
      fn -> said(agent.id) |> Enum.any?(&(&1 =~ "echo:")) end,
      "an answer on the new machine"
    )

    told =
      for %{kind: :note, text: text} <- Agents.view(agent.id).items, is_binary(text), do: text

    assert Enum.any?(told, &(&1 =~ "on another machine now"))
    assert Agents.get(agent.id).arrival_note == nil

    assert File.ls!(Path.join([ctx.claude, "projects", LoopyardRunner.Pack.claude_name(ctx.to)])) !=
             []
  end

  test "an agent between turns has its process ended first, and its session goes with it", ctx do
    agent = moving_agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")

    eventually(
      fn -> phase(agent.id) == :ready and Agents.get(agent.id).session_id != nil end,
      "the agent being ready"
    )

    session = Agents.get(agent.id).session_id
    old = Path.join([ctx.claude, "projects", LoopyardRunner.Pack.claude_name(ctx.from)])
    assert File.exists?(Path.join(old, session <> ".jsonl"))

    plan = plan(agent, ctx)
    assert plan["session_size"]["files"] == 1
    assert :ok = Agents.move_machine(agent.id, plan)
    arrived(agent, ctx)

    # The folder and the record are two parts: the figures are of both, and
    # there is one time for all of it.
    view = Agents.view(agent.id).move
    all = "#{Moves.size(plan["bytes"])}, #{plan["files"]} files"
    detail = Map.new(view.steps, &{&1.id, &1.detail})
    assert detail["pack"] == all and detail["unpack"] == all
    assert detail["send"] =~ "sent, compressed"
    assert is_integer(view.took)

    # No note was asked of an agent that was not working, and nothing runs now.
    assert steps(agent.id)["finish"] == :skipped and steps(agent.id)["stop"] == :done
    assert phase(agent.id) == :idle
    refute Enum.any?(said(agent.id), &(&1 =~ "turn 2"))
    assert Agents.get(agent.id).session_id == session
    assert Agents.get(agent.id).arrival_note =~ "you now run on #{ctx.second.name}"

    # Its session's record is under the new folder's name, saying the new folder.
    new = Path.join([ctx.claude, "projects", LoopyardRunner.Pack.claude_name(ctx.to)])

    assert File.read!(Path.join(new, session <> ".jsonl")) =~ ~s|"cwd":"#{ctx.to}"|
    assert File.read!(Path.join(old, session <> ".jsonl")) =~ ~s|"cwd":"#{ctx.from}"|
    {_, detail} = Enum.find(notes(agent.id), &(elem(&1, 0) =~ "Continued on"))
    assert detail =~ "Its session came along"
  end

  test "it resumes its own session on the new machine, in a folder with another path", ctx do
    # A session as the coding agent left it on the machine it is on.
    old = Path.join([ctx.claude, "projects", LoopyardRunner.Pack.claude_name(ctx.from)])
    File.mkdir_p!(old)
    File.write!(Path.join(old, "sess-777.jsonl"), ~s|{"type":"started","cwd":"#{ctx.from}"}\n|)
    agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop", "machine_id" => ctx.second.id})
    Loopyard.Store.put(%{agent | session_id: "sess-777"})

    assert :ok = Agents.move_machine(agent.id, back_plan(agent, ctx))

    eventually(
      fn -> Agents.get(agent.id).machine_id == ctx.machine.id end,
      "the agent being on the new machine"
    )

    assert Agents.get(agent.id).session_id == "sess-777"

    :ok = Agents.send_message(agent.id, "again")

    eventually(
      fn -> Enum.any?(said(agent.id), &(&1 =~ "session sess-777 turn")) end,
      "the same session answering there",
      800
    )

    # Resumed for real: the stand-in refuses a session whose record is not
    # there for the folder it is started in, and Loopyard then starts over
    # from its own record, saying so. Neither happened.
    new = Path.join([ctx.claude, "projects", LoopyardRunner.Pack.claude_name(ctx.to)])

    assert File.read!(Path.join(new, "sess-777.jsonl")) =~
             ~s|{"type":"resumed","cwd":"#{ctx.to}"}|

    refute Enum.any?(notes(agent.id), &(elem(&1, 0) =~ "could not be resumed"))
    assert Agents.get(agent.id).session_id == "sess-777"
    assert Agents.get(agent.id).incarnation == 1
  end

  # Seen once in the whole suite on a busy machine: the agent was marked
  # moved, with its session, and the record was not there. The first
  # part's answer comes two ways; the second copy, still unread, was taken
  # for the next part's answer, which then ended before it had been sent.
  test "an answer left over from the part before is never taken for this part's", ctx do
    plan = %{
      "id" => "left-over",
      "from" => ctx.machine.id,
      "to" => ctx.second.id,
      "from_name" => ctx.machine.name,
      "to_name" => ctx.second.name
    }

    send(self(), {:said, %{"ok" => true}})
    send(self(), {make_ref(), {:said, %{"ok" => true, "held" => true, "sha" => "00"}}})
    send(self(), {make_ref(), :said_all})

    from = %{"kind" => "folder", "path" => ctx.from}
    to = %{"kind" => "folder", "path" => ctx.to}
    about = %{"unit" => 1, "units" => 1, "of" => 41}

    assert {:ok, %{"held" => true, "files" => 4, "bytes" => 41, "sha" => sha}} =
             Moves.carry(plan, from, to, 41, self(), about)

    # The part really is there, written and checked, waiting for the rest.
    assert byte_size(sha) == 64
    assert [temp] = arriving(ctx.tmp)
    assert File.read!(Path.join(temp, "lib/shop.ex")) =~ "defmodule Shop"
    Moves.discard(ctx.second.id, "left-over")
    eventually(fn -> arriving(ctx.tmp) == [] end, "what waited being taken away")
  end

  test "a session record that cannot be put in place fails the whole move: it is never moved without it",
       ctx do
    agent = moving_agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")

    eventually(
      fn -> phase(agent.id) == :ready and Agents.get(agent.id).session_id != nil end,
      "the agent being ready"
    )

    session = Agents.get(agent.id).session_id
    plan = plan(agent, ctx)
    assert Enum.any?(plan["checks"], &(&1["text"] =~ "Its session comes along"))
    # Something that is no folder sits where the record goes on the new machine.
    new = Path.join([ctx.claude, "projects", LoopyardRunner.Pack.claude_name(ctx.to)])
    File.write!(new, "in the way")

    assert :ok = Agents.move_machine(agent.id, plan)

    eventually(
      fn -> match?(%{move: %{outcome: {:failed, _}}}, Agents.view(agent.id)) end,
      "the move failing",
      600
    )

    %{move: %{outcome: {:failed, why}}} = Agents.view(agent.id)
    assert why =~ "could not be put at"
    # Where it was, with its session; and nothing of it on the new machine,
    # the folder that had arrived whole included.
    assert Agents.get(agent.id).machine_id == ctx.machine.id
    assert Agents.get(agent.id).session_id == session
    eventually(fn -> not File.exists?(ctx.to) end, "the folder being taken away again")
    assert File.read!(new) == "in the way"
  end

  test "a session whose record is not on the machine: said before the move, and it starts fresh from its notes",
       ctx do
    agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop", "machine_id" => ctx.second.id})
    # It says it has a session, and the machine has no record of one.
    Loopyard.Store.put(%{agent | session_id: "sess-gone"})

    plan = back_plan(agent, ctx)
    assert plan["session_size"]["files"] == 0
    assert plan["ok"]

    assert Enum.any?(
             plan["checks"],
             &(&1["ok"] == nil and &1["text"] =~ "it starts fresh from its notes")
           )

    assert :ok = Agents.move_machine(agent.id, plan)

    eventually(
      fn -> Agents.get(agent.id).machine_id == ctx.machine.id end,
      "the agent being on the new machine"
    )

    assert Agents.get(agent.id).session_id == nil
    {_, detail} = Enum.find(notes(agent.id), &(elem(&1, 0) =~ "Continued on"))
    assert detail =~ "it starts fresh from its notes"
    :ok = Agents.send_message(agent.id, "hello")

    eventually(
      fn -> said(agent.id) |> Enum.any?(&(&1 =~ "echo:")) end,
      "an answer on the new machine"
    )
  end

  test "mid-task: it notes where it is, stops, is carried, and is started there to continue",
       ctx do
    # Its turn does not end by itself in the time it is given.
    was = Application.get_env(:loopyard, :update_finish_ms)
    Application.put_env(:loopyard, :update_finish_ms, 300)

    on_exit(fn ->
      if was,
        do: Application.put_env(:loopyard, :update_finish_ms, was),
        else: Application.delete_env(:loopyard, :update_finish_ms)
    end)

    agent = moving_agent(ctx)
    :ok = Agents.send_message(agent.id, "slow build")
    eventually(fn -> match?([%{status: :running}], items(agent.id, :tool)) end, "a running tool")
    session = Agents.get(agent.id).session_id

    assert :ok = Agents.move_machine(agent.id, plan(agent, ctx), :drain)

    assert {:error, "A move is already under way."} =
             Agents.move_machine(agent.id, plan(agent, ctx))

    arrived(agent, ctx)

    # Asked for its note on the old machine, and it wrote one there.
    told =
      for %{kind: :note, text: text} <- Agents.view(agent.id).items, is_binary(text), do: text

    assert Enum.any?(told, &(&1 =~ "note of where it is"))
    assert Enum.any?(said(agent.id), &(&1 =~ "turn 2"))
    assert Agents.get(agent.id).session_id == session
    assert listing(ctx.to) == listing(ctx.from)

    # Started on the new machine, to be told it moved once it is up.
    assert phase(agent.id) == :starting
    assert Agents.get(agent.id).incarnation == 2
    assert Agents.get(agent.id).arrival_note == nil

    assert %{"finish" => :done, "stop" => :done, "place" => :done, "start" => :live} =
             steps(agent.id)
  end

  test "a move that fails after the agent was stopped leaves it running where it was, and nothing on the new machine",
       ctx do
    agent = moving_agent(ctx)
    :ok = Agents.send_message(agent.id, "slow build")
    eventually(fn -> match?([%{status: :running}], items(agent.id, :tool)) end, "a running tool")
    plan = plan(agent, ctx)
    # Someone makes the folder on the new machine after the checks passed.
    File.mkdir_p!(ctx.to)
    File.write!(Path.join(ctx.to, "theirs.txt"), "already here")
    before = listing(ctx.from)

    assert :ok = Agents.move_machine(agent.id, plan, :now)

    eventually(
      fn -> Enum.any?(notes(agent.id), &(elem(&1, 0) =~ "It was not moved")) end,
      "the move failing"
    )

    assert [{text, _}] = Enum.filter(notes(agent.id), &(elem(&1, 0) =~ "It was not moved"))
    assert text =~ "appeared on #{ctx.second.name} meanwhile"
    assert text =~ "it is still on #{ctx.machine.name}, as it was"
    assert Agents.get(agent.id).machine_id == ctx.machine.id
    assert File.ls!(ctx.to) == ["theirs.txt"]
    assert listing(ctx.from) == before
    assert Moves.kept(agent.id) == nil
    assert Agents.view(agent.id).move.outcome |> elem(0) == :failed
    # What was under way when it failed is not shown as done: one step
    # failed, and nothing is said about starting on the new machine.
    failed = Agents.view(agent.id).move.steps
    assert [_one] = Enum.filter(failed, &(&1.state == :failed))
    assert is_integer(Agents.view(agent.id).move.took)
    assert %{state: :skipped, detail: nil} = Enum.find(failed, &(&1.id == "start"))

    # It was working, so it is started again where it was and told the move did not happen.
    eventually(
      fn -> phase(agent.id) in [:ready, :working] and Agents.get(agent.id).incarnation == 2 end,
      "the agent running again on the old machine"
    )

    :ok = Agents.send_message(agent.id, "still there?")

    eventually(
      fn -> Enum.any?(said(agent.id), &(&1 =~ "echo:")) end,
      "an answer on the old machine"
    )

    # And the same move, with the way clear, then goes through.
    File.rm_rf!(ctx.to)
    eventually(fn -> phase(agent.id) == :ready end, "the agent being ready")
    assert :ok = Agents.move_machine(agent.id, plan(agent, ctx))
    arrived(agent, ctx)
    assert listing(ctx.to) == before
  end

  describe "finishing up is the drain an update of the machine uses (Loopyard.Agents.Pause)" do
    setup do
      keys = [:update_interrupt_ms, :update_finish_ms]
      was = Map.new(keys, &{&1, Application.get_env(:loopyard, &1)})

      on_exit(fn ->
        for {key, value} <- was do
          if value,
            do: Application.put_env(:loopyard, key, value),
            else: Application.delete_env(:loopyard, key)
        end
      end)
    end

    defp pause_of(id) do
      [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, id)
      :sys.get_state(pid).pause
    end

    test "its waits are that drain's: an agent that does not settle in time is stopped as it is, and moved",
         ctx do
      Application.put_env(:loopyard, :update_finish_ms, 400)
      Application.put_env(:loopyard, :update_interrupt_ms, 400)
      agent = moving_agent(ctx)
      :ok = Agents.send_message(agent.id, "slow ignore once")

      eventually(
        fn -> match?([%{status: :running}], items(agent.id, :tool)) end,
        "a running tool"
      )

      assert :ok = Agents.move_machine(agent.id, plan(agent, ctx), :drain)
      # The pause is the move's: the screens are not told of an update.
      # Its turn is first given a while to finish by itself.
      assert %{why: :move, stage: :finishing} = pause_of(agent.id)
      assert Agents.view(agent.id).status.update == nil
      assert Agents.view(agent.id).status.finishing == false
      assert steps(agent.id)["finish"] == :live
      # How long that is waited for, and what then.
      view = Agents.view(agent.id).move
      assert view.line == "The agent is finishing what it is doing on #{ctx.machine.name}."
      assert (view.until - Loopyard.now()) in 0..400
      assert view.then == "it is interrupted and asked to note where it is"

      eventually(
        fn -> match?(%{stage: :interrupting}, pause_of(agent.id)) end,
        "the turn interrupted once its time ran out"
      )

      view = Agents.view(agent.id).move
      assert view.line =~ "being interrupted"
      assert view.then == "it is stopped as it is"

      arrived(agent, ctx)
      assert pause_of(agent.id) == nil
      assert %{"finish" => :done, "stop" => :done, "place" => :done} = steps(agent.id)
      # It never settled, so it was never asked for its note.
      refute Enum.any?(notes(agent.id), &(elem(&1, 0) =~ "note of where it is"))
      # Nothing of an update is kept with it, nor said in its conversation.
      assert Agents.get(agent.id).paused == nil
      refute Enum.any?(notes(agent.id), &(elem(&1, 0) =~ "update of its machine"))
    end

    test "a turn that ends by itself in that time is not interrupted, and nothing is said to it",
         ctx do
      Application.put_env(:loopyard, :update_finish_ms, 20_000)
      agent = moving_agent(ctx)
      plan = plan(agent, ctx)
      :ok = Agents.send_message(agent.id, "later please")
      eventually(fn -> phase(agent.id) == :working end, "the turn starting")

      assert :ok = Agents.move_machine(agent.id, plan, :drain)
      assert %{why: :move, stage: :finishing} = pause_of(agent.id)
      arrived(agent, ctx)
      assert Enum.any?(said(agent.id), &(&1 =~ "later:"))

      refute Enum.any?(
               Loopyard.Agents.Log.read(agent.id),
               &(&1["k"] == "in" and Jason.encode!(&1["m"]) =~ ~s("subtype":"interrupt"))
             )

      assert %{"finish" => :done, "stop" => :done, "place" => :done} = steps(agent.id)
      refute Enum.any?(notes(agent.id), &(elem(&1, 0) =~ "note of where it is"))
      refute Enum.any?(notes(agent.id), &(elem(&1, 0) =~ "interrupted"))
    end

    test "Stop now ends the wait at once", ctx do
      agent = moving_agent(ctx)
      :ok = Agents.send_message(agent.id, "slow ignore once")

      eventually(
        fn -> match?([%{status: :running}], items(agent.id, :tool)) end,
        "a running tool"
      )

      assert :ok = Agents.move_machine(agent.id, plan(agent, ctx), :drain)
      assert %{hurry: true} = Agents.view(agent.id).move
      assert :ok = Agents.move_hurry(agent.id)
      arrived(agent, ctx)
      assert %{"finish" => :done, "stop" => :done} = steps(agent.id)
    end
  end

  describe "asked while its machine is being updated" do
    defp held(ctx) do
      agent = moving_agent(ctx)
      :ok = Agents.send_message(agent.id, "hello")
      eventually(fn -> phase(agent.id) == :ready end, "the agent being ready")
      plan = plan(agent, ctx)
      # Its machine is brought up to date: the agent is held still.
      assert {:ok, _} = Agents.pause(agent.id)
      eventually(fn -> Agents.view(agent.id).status.update == :held end, "the agent held")
      {agent, plan}
    end

    test "the move waits, says so, and begins by itself when the update is over", ctx do
      {agent, plan} = held(ctx)

      assert :ok = Agents.move_machine(agent.id, plan)
      view = Agents.view(agent.id).move
      assert view.waiting =~ "#{ctx.machine.name} is being updated"
      assert view.outcome == :going and view.cancel and not view.hurry
      assert Enum.all?(view.steps, &(&1.state == :todo))
      assert Agents.get(agent.id).machine_id == ctx.machine.id
      refute File.exists?(ctx.to)

      assert {:error, "A move is already waiting" <> _} = Agents.move_machine(agent.id, plan)

      # The update is over.
      assert :ok = Agents.pick_up(agent.id)
      arrived(agent, ctx)
      assert Agents.view(agent.id).move.outcome == :done
      assert listing(ctx.to) == listing(ctx.from)
    end

    test "cancelled while it waits, nothing is begun", ctx do
      {agent, plan} = held(ctx)
      assert :ok = Agents.move_machine(agent.id, plan)
      assert :ok = Agents.move_cancel(agent.id)
      assert Agents.view(agent.id).move == nil
      assert :ok = Agents.pick_up(agent.id)
      eventually(fn -> Agents.view(agent.id).status.update == nil end, "the update over")
      Process.sleep(300)
      assert Agents.get(agent.id).machine_id == ctx.machine.id
      refute File.exists?(ctx.to)
    end
  end

  test "cancelled while it finishes up, it simply stays; a move kept through a restart is put back",
       ctx do
    agent = moving_agent(ctx)
    :ok = Agents.send_message(agent.id, "slow ignore once")
    eventually(fn -> match?([%{status: :running}], items(agent.id, :tool)) end, "a running tool")

    plan = plan(agent, ctx)
    assert :ok = Agents.move_machine(agent.id, plan, :drain)
    assert %{hurry: true, cancel: true} = Agents.view(agent.id).move
    assert steps(agent.id)["finish"] == :live
    assert :ok = Agents.move_cancel(agent.id)
    assert Agents.view(agent.id).move == nil
    assert Enum.any?(notes(agent.id), &(elem(&1, 0) =~ "was cancelled. Nothing was changed"))
    assert Agents.get(agent.id).machine_id == ctx.machine.id
    refute File.exists?(ctx.to)

    # A server that stops before the agent had ended for its move: nothing
    # had changed, and the agent's server says so as it comes back.
    Moves.keep(agent.id, plan, "carrying")
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, _, _, _}

    eventually(
      fn -> Enum.any?(notes(agent.id), &(elem(&1, 0) =~ "stopped when Loopyard restarted")) end,
      "the move being put back"
    )

    assert Moves.kept(agent.id) == nil
    assert Agents.get(agent.id).machine_id == ctx.machine.id
  end

  test "a server that stops while the folder is carried goes on with it as it comes back", ctx do
    File.write!(Path.join(ctx.from, "big"), :crypto.strong_rand_bytes(60_000_000))
    before = listing(ctx.from)
    agent = moving_agent(ctx)
    :ok = Agents.send_message(agent.id, "slow build")
    eventually(fn -> match?([%{status: :running}], items(agent.id, :tool)) end, "a running tool")
    session = Agents.get(agent.id).session_id
    assert :ok = Agents.move_machine(agent.id, plan(agent, ctx), :now)

    # The agent has ended for it, and some of it has arrived.
    eventually(fn -> arriving(ctx.tmp) != [] end, "the folder on its way")

    assert {%{"stopped" => %{"continue" => true, "was_running" => true}}, "carrying"} =
             Moves.kept(agent.id)

    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, _, _, _}

    arrived(agent, ctx)
    assert listing(ctx.to) == before
    assert Agents.get(agent.id).session_id == session
    # Its steps are there, and it is started to continue, as it would have been.
    assert %{"stop" => :done, "place" => :done} = steps(agent.id)
    assert Agents.get(agent.id).incarnation == 2
    assert Agents.get(agent.id).arrival_note == nil
    # Kept until it has started there: until then it can still be put back.
    assert {%{"back" => %{"folder" => was}}, "starting"} = Moves.kept(agent.id)
    assert was == ctx.from
  end

  test "a server that stops when all of it is in place but has not kept that: it goes on, and it is moved once",
       ctx do
    agent = moving_agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> phase(agent.id) == :ready end, "the agent being ready")
    session = Agents.get(agent.id).session_id
    plan = plan(agent, ctx)

    # The whole move, but for the agent hearing of it.
    Moves.start(plan, self())
    id = plan["id"]
    assert_receive {:move_event, ^id, {:done, _}}, 20_000
    assert listing(ctx.to) == listing(ctx.from)
    Agents.stop(agent.id)
    eventually(fn -> phase(agent.id) == :idle end, "the agent stopped")

    stopped = %{
      "was_running" => true,
      "continue" => false,
      "mid_turn" => false,
      "drained" => false,
      "refused" => false,
      "interrupted" => [],
      "background" => [],
      "times" => %{}
    }

    Moves.keep(agent.id, Map.put(plan, "stopped", stopped), "carrying")
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    Process.exit(pid, :kill)

    arrived(agent, ctx)
    assert listing(ctx.to) == listing(ctx.from)
    assert Agents.get(agent.id).session_id == session
    eventually(fn -> arriving(ctx.tmp) == [] end, "nothing waiting there")
  end

  test "new runner code waits for a move, on either machine: it would cut the folder off", ctx do
    alias Loopyard.Updates.Machine
    File.write!(Path.join(ctx.from, "big"), :crypto.strong_rand_bytes(60_000_000))
    agent = moving_agent(ctx)
    :ok = Agents.send_message(agent.id, "slow ignore once")
    eventually(fn -> match?([%{status: :running}], items(agent.id, :tool)) end, "a running tool")

    # This server has another program for both of them.
    name = LoopyardRunner.Update.build_name()
    served = Path.join(Loopyard.path("downloads"), name)
    File.mkdir_p!(Path.dirname(served))
    File.write!(served, "#!/bin/sh\nid=\"srv-B\"\nexit 0\n")
    on_exit(fn -> File.rm(served) end)
    row = %{"id" => Agents.proc_id(Agents.get(agent.id)), "kept" => true}

    for {id, rows} <- [{ctx.machine.id, [row]}, {ctx.second.id, []}] do
      Machines.learned(id, &Map.merge(&1, %{"build" => "run-A", "program" => name}))
      Machines.vitals(id, %{"procs" => rows})
      eventually(fn -> match?(%{software: %{}}, Machine.look(id)) end, "being behind")
      eventually(fn -> Machine.ready?(id) end, "its vitals")
      assert Machine.drained?(id) and Machine.waits_on(id) == nil
    end

    assert :ok = Agents.move_machine(agent.id, plan(agent, ctx), :drain)

    for id <- [ctx.machine.id, ctx.second.id] do
      refute Machine.ready?(id)
      refute Machine.drained?(id)
      assert Machine.waits_on(id) == {:move, "shop"}
      assert Machine.drain(id, :roll) == {:pass_over, "waiting"}
    end

    # And a runner told to restart once nothing would be cut counts it.
    assert LoopyardRunner.Pack.under_way() == 0
    assert :ok = Agents.hurry(agent.id)
    eventually(fn -> LoopyardRunner.Pack.under_way() > 0 end, "the folder on its way", 4_000)
    assert LoopyardRunner.Procs.waits() =~ "of a folder would be cut off"
    eventually(fn -> Agents.get(agent.id).machine_id == ctx.second.id end, "the move", 4_000)
    eventually(fn -> LoopyardRunner.Pack.under_way() == 0 end, "nothing on its way")
    eventually(fn -> Machine.drained?(ctx.machine.id) end, "the machine free")

    eventually(
      fn -> not match?({:move, _}, Machine.waits_on(ctx.second.id)) end,
      "the other free"
    )
  end

  test "a move that had put everything in place when the server stopped is finished as it comes back",
       ctx do
    agent = moving_agent(ctx)
    plan = plan(agent, ctx)

    result = %{
      "folder" => ctx.to,
      "left" => [],
      "beside" => [],
      "resumed" => false,
      "bytes" => 10,
      "files" => 1
    }

    _ = Agents.view(agent.id)
    Moves.keep(agent.id, Map.put(plan, "result", result), "placed")
    [{pid, _}] = Registry.lookup(Loopyard.Agents.Registry, agent.id)
    Process.exit(pid, :kill)

    arrived(agent, ctx)
    assert Agents.get(agent.id).folder == ctx.to
    # Forgotten once the agent's record says where it is: a moment after.
    eventually(fn -> Moves.kept(agent.id) == nil end, "the kept move forgotten")
    assert Enum.any?(notes(agent.id), &(elem(&1, 0) =~ "Continued on"))
  end

  test "a machine on an older Loopyard is not offered, with why", ctx do
    agent = moving_agent(ctx)

    Machines.learned(
      ctx.second.id,
      &Map.update(&1, "services", %{}, fn s -> Map.delete(s, "pack") end)
    )

    eventually(fn -> Moves.why_not(ctx.second.id) != nil end)

    assert Moves.why_not(ctx.second.id) == "It needs its update first."
    plan = plan(agent, ctx)
    assert plan["ok"] == false
    assert plan["problem"] == "#{ctx.second.name} cannot take it: It needs its update first."
    assert Moves.why_not("no-such-machine") == "It is offline."
  end

  describe "a start folder that holds several projects" do
    defp git(dir, args) do
      env = [{"GIT_CONFIG_GLOBAL", "/dev/null"}, {"GIT_CONFIG_SYSTEM", "/dev/null"}]

      id = [
        "-c",
        "user.name=T",
        "-c",
        "user.email=t@example.com",
        "-c",
        "init.defaultBranch=main"
      ]

      {out, 0} = System.cmd("git", id ++ args, cd: dir, env: env, stderr_to_stdout: true)
      out
    end

    defp repo(dir) do
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, "README.md"), Path.basename(dir))
      git(dir, ~w(init -q))
      git(dir, ~w(add -A))
      git(dir, ~w(commit -qm first))
      dir
    end

    setup ctx do
      org = Path.join(ctx.tmp, "old/org")
      shop = repo(Path.join(org, "shop"))
      repo(Path.join(org, "site"))
      repo(Path.join(org, "tools"))
      git(shop, ["worktree", "add", "-q", "-b", "one", Path.join(org, "shop-one")])
      git(shop, ["worktree", "add", "-q", "-b", "two", Path.join(org, "shop-two")])
      File.write!(Path.join(org, "shop-one/work.txt"), "uncommitted work\n")
      File.write!(Path.join(org, "CLAUDE.md"), "notes from the old machine\n")
      File.write!(Path.join(org, "todo.txt"), "t\n")
      %{org: org, there: Path.join(ctx.tmp, "new/org")}
    end

    defp org_plan(agent, ctx, opts \\ %{}),
      do:
        Agents.move_plan(
          agent.id,
          ctx.second.id,
          Map.merge(
            %{"path" => ctx.there, "touched" => [Path.join(ctx.org, "shop-one/work.txt")]},
            opts
          )
        )

    test "only what the agent worked in is chosen, and it arrives beside what is there already",
         ctx do
      agent = moving_agent(ctx, ctx.org)
      # The new machine has the folder already, with other things in it.
      File.mkdir_p!(Path.join(ctx.there, "site"))

      File.write!(
        Path.join(ctx.there, "site/their-own.txt"),
        "an unrelated folder of the same name"
      )

      File.write!(Path.join(ctx.there, "CLAUDE.md"), "notes already on the new machine\n")
      File.write!(Path.join(ctx.there, "todo.txt"), "t\n")

      plan = org_plan(agent, ctx)
      assert plan["one"] == false
      assert plan["going"] == ["shop-one"]
      rows = Map.new(plan["units"], &{&1["path"], &1})

      assert rows["shop-one"]["chosen"] and rows["shop-one"]["wrote"] and
               rows["shop-one"]["git"] == "worktree"

      refute rows["shop"]["chosen"]
      assert rows["site"]["taken"] and not rows["shop-one"]["taken"]
      assert plan["ok"] == true
      assert Enum.any?(plan["checks"], &(&1["text"] =~ "arrives as a repository of its own"))

      # Choosing the one that is there as something else is refused for that folder.
      taken = org_plan(agent, ctx, %{"chosen" => ["shop-one", "site"]})
      assert taken["ok"] == false

      assert Enum.any?(
               taken["checks"],
               &(&1["ok"] == false and &1["text"] =~ "never written over: site")
             )

      before = listing(Path.join(ctx.org, "shop-one"))
      main_before = listing(Path.join(ctx.org, "shop"))
      assert :ok = Agents.move_machine(agent.id, plan)
      arrived(agent, ctx)

      # Its start folder is the same place there; only the chosen project came.
      assert Agents.full_folder(Agents.get(agent.id)) == ctx.there

      assert Enum.sort(File.ls!(ctx.there)) == [
               "CLAUDE.arrived.md",
               "CLAUDE.md",
               "shop-one",
               "site",
               "todo.txt"
             ]

      assert File.read!(Path.join(ctx.there, "CLAUDE.md")) == "notes already on the new machine\n"

      assert File.read!(Path.join(ctx.there, "CLAUDE.arrived.md")) ==
               "notes from the old machine\n"

      assert File.ls!(Path.join(ctx.there, "site")) == ["their-own.txt"]

      # The worktree is a repository of its own there, with the same work in it.
      arrived = Path.join(ctx.there, "shop-one")
      assert File.dir?(Path.join(arrived, ".git"))
      assert git(arrived, ~w(status --porcelain)) == "?? work.txt\n"
      assert git(arrived, ~w(rev-parse --abbrev-ref HEAD)) == "one\n"

      strip = fn l ->
        Map.reject(l, fn {name, _} -> name == ".git" or String.starts_with?(name, ".git/") end)
      end

      assert strip.(listing(arrived)) == strip.(before)

      # Nothing changed on the old machine: not the worktree, not the repository it is of.
      assert listing(Path.join(ctx.org, "shop-one")) == before
      assert listing(Path.join(ctx.org, "shop")) == main_before
      assert git(Path.join(ctx.org, "shop"), ~w(worktree list)) =~ "shop-one"

      {_, detail} = Enum.find(notes(agent.id), &(elem(&1, 0) =~ "Continued on"))

      assert detail =~
               "CLAUDE.md was there already and differs: the one that came is CLAUDE.arrived.md"
    end
  end

  describe "a worktree whose repository is on the new machine too" do
    # Both machines are this disk, so the repository found "there" is the
    # one the worktree is of: enough to see the mothership plan and carry
    # a joining worktree. Two machines with a repository each are in the
    # runner's own tests and in the chaos run.
    setup ctx do
      Application.put_env(:loopyard_runner, :pack_git, true)
      on_exit(fn -> Application.put_env(:loopyard_runner, :pack_git, false) end)
      main = repo(Path.join(ctx.tmp, "old/org/app"))
      tree = Path.join(ctx.tmp, "old/org/app-wt")
      git(main, ["worktree", "add", "-q", "-b", "wt", tree])
      File.write!(Path.join(tree, "staged.txt"), "staged\n")
      git(tree, ~w(add staged.txt))
      File.write!(Path.join(tree, "README.md"), "changed, not staged\n")
      %{main: main, tree: tree, to: Path.join(ctx.tmp, "new/app-wt")}
    end

    test "its branch is checked out there already: said in the summary, and Move is refused",
         ctx do
      agent = moving_agent(ctx, ctx.tree)
      plan = plan(agent, ctx)
      assert plan["ok"] == false

      assert Enum.any?(
               plan["checks"],
               &(&1["ok"] == false and
                   &1["text"] =~ "Branch wt is checked out on #{ctx.second.name} already")
             )

      assert {:error, _} = Agents.move_machine(agent.id, plan)
      refute File.exists?(ctx.to)
    end

    test "it joins the repository there: only its own files travel, and git is not run in it",
         ctx do
      # Not on a branch, so nothing clashes with the worktree it leaves.
      git(ctx.tree, ~w(checkout -q --detach))
      agent = moving_agent(ctx, ctx.tree)
      {own, _} = LoopyardRunner.Pack.worktree(ctx.tree)
      index = File.read!(Path.join(own, "index"))
      status = git(ctx.tree, ~w(status --porcelain=v1))
      plan = plan(agent, ctx)
      assert plan["ok"] == true

      assert Enum.any?(
               plan["checks"],
               &(&1["text"] =~ "it joins the same repository" and
                   &1["text"] =~ "every commit is there already")
             )

      [unit] = plan["units"]
      assert unit["bytes"] < unit["whole"]

      assert :ok = Agents.move_machine(agent.id, plan)
      arrived(agent, ctx)

      assert "gitdir: " <> admin = File.read!(Path.join(ctx.to, ".git"))
      admin = String.trim(admin)
      assert Path.dirname(admin) == Path.join(ctx.main, ".git/worktrees")
      assert File.read!(Path.join(admin, "index")) == index
      assert git(ctx.to, ~w(status --porcelain=v1)) == status
      assert status =~ "A  staged.txt" and status =~ " M README.md"
      assert git(ctx.main, ~w(worktree list)) =~ ctx.to
      assert arriving(ctx.tmp) == []
    end
  end

  test "what the agent worked in is read from its steps" do
    items = [
      %{kind: :tool, name: "Write", input: %{"file_path" => "/org/shop-one/a.txt"}},
      %{kind: :tool, name: "Edit", input: %{"file_path" => "notes/b.txt"}},
      %{
        kind: :tool,
        name: "Bash",
        input: %{"command" => "cd /org/site && mix test; git -C ../tools status"}
      },
      %{
        kind: :tool,
        name: "Bash",
        input: %{"command" => "git worktree add /org/shop-three -b three"}
      },
      %{kind: :tool, name: "Read", input: %{"file_path" => "/org/readonly/c.txt"}},
      %{kind: :text, text: "cd /org/ignored"}
    ]

    assert Moves.touched(items, "/org") == [
             "/org/shop-one/a.txt",
             "/org/notes/b.txt",
             "/org/site",
             "/tools",
             "/org/shop-three"
           ]
  end
end
