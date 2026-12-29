defmodule Loopyard.MovesSourcesTest do
  # The folder a move leaves where it came from (`Loopyard.Moves.Sources`):
  # kept until the agent has started on the new machine and a day more,
  # then removed, unless something says it should stay; and what a move
  # back is put together from.
  use Loopyard.Case, async: false

  import Loopyard.Moving
  alias Loopyard.{CutProxy, Moves}
  alias Loopyard.Moves.Sources

  setup ctx do
    Loopyard.Shapes.watch()
    {:ok, moving(ctx)}
  end

  # Moved while it was at work, and up on the second machine.
  defp moved(ctx) do
    agent = working(ctx)
    assert :ok = Agents.move_machine(agent.id, plan(agent, ctx), :now)
    at(agent.id, :starting)
    assert Sources.for_agent(agent.id) == []
    up_there(agent.id, ctx)
    eventually(fn -> match?([_], Sources.for_agent(agent.id)) end, "what it left being known")
    agent
  end

  defp entry(agent), do: agent.id |> Sources.for_agent() |> hd()

  defp becomes(agent, stage) do
    eventually(fn -> entry(agent)["stage"] == stage end, "what it left being #{stage}", 400)
    entry(agent)
  end

  # As when its time has come.
  defp due(agent) do
    id = entry(agent)["id"]

    Moves.edit(Loopyard.path(["moves", "sources.json"]), [], fn entries ->
      for e <- entries,
          do: if(e["id"] == id, do: Map.merge(e, %{"until" => 1, "look_at" => 1}), else: e)
    end)

    GenServer.cast(Sources, :look)
  end

  # Looked at once since it started there: nothing keeps it.
  defp looked(agent) do
    eventually(fn -> entry(agent)["look_at"] == entry(agent)["until"] end, "it being looked at")
  end

  test "it is kept for a day from when the agent started there, then removed", ctx do
    before = listing(ctx.from)
    agent = moved(ctx)
    entry = becomes(agent, "kept")
    looked(agent)
    assert_in_delta entry["until"], Loopyard.now() + 86_400_000, 60_000

    assert Sources.line(entry) ==
             "The folder on #{ctx.machine.name} is still there, as it was. It is removed in 24 hours."

    assert listing(ctx.from) == before

    due(agent)
    entry = becomes(agent, "gone")
    assert Sources.line(entry) =~ "was removed"
    eventually(fn -> not File.exists?(ctx.from) end, "it being gone")
    assert listing(ctx.to) == before
  end

  test "an agent that has not started there yet: it waits for that", ctx do
    agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop"})
    assert :ok = Agents.move_machine(agent.id, plan(agent, ctx))
    eventually(fn -> match?([_], Sources.for_agent(agent.id)) end)
    assert %{"stage" => "waits"} = entry(agent)
    assert Sources.line(entry(agent)) =~ "It is kept until shop has started on"
    assert {:error, _} = Sources.remove(entry(agent)["id"])
    due(agent)
    Process.sleep(300)
    assert File.exists?(ctx.from)

    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> phase(agent.id) == :starting end)
    up_there(agent.id, ctx)
    becomes(agent, "kept")
  end

  test "moved on and on: what it left on each machine is there to keep or remove", ctx do
    {third, link} = joined("third-#{System.unique_integer([:positive])}")
    start_supervised!({LoopyardRunner.Link, Keyword.put(link, :name, :third_link)}, id: :third)
    eventually(fn -> Machines.attached?(third.id) end)
    on_exit(fn -> Machines.remove(third.id) end)

    agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop"})
    assert :ok = Agents.move_machine(agent.id, plan(agent, ctx))
    eventually(fn -> Agents.get(agent.id).machine_id == ctx.second.id end)
    eventually(fn -> match?([_], Sources.for_agent(agent.id)) end)

    on = Agents.move_plan(agent.id, third.id, %{"path" => Path.join(ctx.tmp, "third/shop")})
    assert on["ok"], inspect(on["checks"])
    assert :ok = Agents.move_machine(agent.id, on)
    eventually(fn -> Agents.get(agent.id).machine_id == third.id end)
    eventually(fn -> length(Sources.for_agent(agent.id)) == 2 end)

    assert Map.new(Sources.for_agent(agent.id), &{&1["machine"], &1["path"]}) ==
             %{ctx.machine.id => ctx.from, ctx.second.id => ctx.to}

    # Each stays its own: the one no longer wanted goes, the other does not.
    for entry <- Sources.for_agent(agent.id), do: Sources.keep(entry["id"])

    assert Enum.all?(
             Sources.for_agent(agent.id),
             &(Sources.line(&1) =~ "It stays, as you asked.")
           )

    [first] = for e <- Sources.for_agent(agent.id), e["machine"] == ctx.machine.id, do: e
    assert :ok = Sources.remove(first["id"])
    eventually(fn -> not File.exists?(ctx.from) end, "the first being gone")
    assert File.exists?(ctx.to)
    # Moved back to where it still is: only what differs would go.
    back = Agents.move_plan(agent.id, ctx.second.id, %{"path" => ctx.to})
    assert back["ok"], inspect(back["checks"])
  end

  test "Keep it, and Remove it now", ctx do
    agent = moved(ctx)
    becomes(agent, "kept")
    looked(agent)
    id = entry(agent)["id"]
    Sources.keep(id)
    due(agent)
    Process.sleep(300)
    assert File.exists?(ctx.from)
    assert Sources.line(entry(agent)) =~ "It stays, as you asked."

    assert :ok = Sources.remove(id)
    becomes(agent, "gone")
    eventually(fn -> not File.exists?(ctx.from) end, "it being gone")
  end

  test "its machine is away when it is due: removed once it is back, also by a server started since",
       ctx do
    # It leaves the second machine here, for the first.
    agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop", "machine_id" => ctx.second.id})
    plan = Agents.move_plan(agent.id, ctx.machine.id, %{"path" => ctx.to})
    assert :ok = Agents.move_machine(agent.id, plan)
    eventually(fn -> match?([_], Sources.for_agent(agent.id)) end)
    CutProxy.cut(ctx.proxy)
    eventually(fn -> not Machines.attached?(ctx.second.id) end, "it being away", 800)
    :ok = Agents.send_message(agent.id, "hello")
    becomes(agent, "kept")
    due(agent)
    assert Sources.line(entry(agent)) =~ "removed as soon as #{ctx.second.name} is back"

    pid = Process.whereis(Sources)
    Process.exit(pid, :kill)
    eventually(fn -> Process.whereis(Sources) not in [nil, pid] end)
    CutProxy.mend(ctx.proxy)
    eventually(fn -> Machines.attached?(ctx.second.id) end, "it being back", 800)
    GenServer.cast(Sources, :look)
    becomes(agent, "gone")
    refute File.exists?(ctx.from)
  end

  describe "it stays, and says why" do
    test "when it changed since", ctx do
      agent = moved(ctx)
      becomes(agent, "kept")
      looked(agent)
      File.write!(Path.join(ctx.from, "lib/shop.ex"), "someone's work\n")
      due(agent)
      entry = becomes(agent, "stays")
      assert Sources.line(entry) =~ "it changed since the move (lib/shop.ex)"
      refute Sources.removable?(entry)
      assert File.read!(Path.join(ctx.from, "lib/shop.ex")) == "someone's work\n"
    end

    test "when something in it was not carried", ctx do
      {_, 0} = System.cmd("mkfifo", [Path.join(ctx.from, "pipe")])
      agent = moved(ctx)
      assert Sources.line(becomes(agent, "stays")) =~ "could not be carried (pipe)"
      assert File.exists?(ctx.from)
    end

    test "while another agent works in it, an archived one too; then it has a day from there",
         ctx do
      other = agent(ctx, %{"folder" => Path.join(ctx.from, "lib"), "name" => "Robin"})
      :ok = Agents.archive(other.id)
      agent = moved(ctx)
      assert Sources.line(becomes(agent, "stays")) =~ "Robin also works in it"

      Loopyard.Store.put(%{Agents.get(other.id) | folder: "/tmp"})
      due(agent)
      entry = becomes(agent, "kept")
      assert entry["until"] > Loopyard.now() + 80_000_000
    end

    test "when an agent started above it worked in it", ctx do
      above = agent(ctx, %{"folder" => Path.dirname(ctx.from), "name" => "Kim"})
      file = Path.join(ctx.from, "lib/shop.ex")
      input = %{"file_path" => file}
      tool = %{"type" => "tool_use", "id" => "t1", "name" => "Write", "input" => input}
      message = %{"id" => "m1", "role" => "assistant", "content" => [tool]}
      line = %{"type" => "assistant", "uuid" => "u1", "message" => message}
      log = Agents.Log.open(above.id)
      Agents.Log.append(log, %{"k" => "out", "n" => 900, "i" => 1, "s" => 1, "m" => line})
      agent = moved(ctx)
      assert Sources.line(becomes(agent, "stays")) =~ "Kim also works in it"
    end
  end

  # The old machine hears nothing until `fun` is done, while it is asked.
  defp unheard(agent, fun) do
    link = Process.whereis(LoopyardRunner.Link)
    :ok = :sys.suspend(link)
    due(agent)
    Process.sleep(400)
    fun.()
    :sys.resume(link)
  end

  defp aside(ctx),
    do: Path.wildcard(Path.join(ctx.tmp, "**/.loopyard-*"), match_dot: true)

  describe "while it is being removed" do
    setup ctx do
      agent = moved(ctx)
      becomes(agent, "kept")
      looked(agent)
      %{agent: agent, id: entry(agent)["id"], before: listing(ctx.from)}
    end

    test "Keep it stops it, for as long as it is offered", ctx do
      unheard(ctx.agent, fn -> assert :ok = Sources.keep(ctx.id) end)
      Process.sleep(500)
      assert Sources.line(entry(ctx.agent)) =~ "It stays, as you asked."
      assert listing(ctx.from) == ctx.before

      # Asked for, and thought better of.
      :sys.suspend(Sources)
      assert :ok = Sources.remove(ctx.id)
      assert Sources.keepable?(entry(ctx.agent))
      assert :ok = Sources.keep(ctx.id)
      :sys.resume(Sources)
      Process.sleep(500)
      assert Sources.line(entry(ctx.agent)) =~ "It stays, as you asked."
      assert listing(ctx.from) == ctx.before
    end

    test "once its machine was told to, Keep it is not offered, and says so", ctx do
      test = self()

      holding =
        Task.async(fn ->
          LoopyardRunner.Pack.placing(fn ->
            send(test, :held)
            receive do: (:go -> :ok)
          end)
        end)

      assert_receive :held, 5_000
      due(ctx.agent)
      entry = becomes(ctx.agent, "removing")
      refute Sources.keepable?(entry) or Sources.removable?(entry) or Sources.there?(entry)
      assert {:error, line} = Sources.keep(ctx.id)
      assert line =~ "is being removed"
      assert %{"stage" => "removing"} = entry(ctx.agent)
      # Nor may an agent be made there.
      new = %{"folder" => ctx.from, "machine_id" => ctx.machine.id, "account_id" => ctx.a.id}
      assert {:error, line} = Agents.create(new)
      assert line =~ "is being removed"
      send(holding.pid, :go)
      Task.await(holding)
      becomes(ctx.agent, "gone")
      refute File.exists?(ctx.from)
    end

    test "a move of its agent that begins meanwhile has it to itself", ctx do
      plan = %{"id" => "m", "from" => ctx.second.id, "to" => ctx.machine.id}
      unheard(ctx.agent, fn -> Moves.keep(ctx.agent.id, plan, "carrying") end)
      Process.sleep(800)
      assert listing(ctx.from) == ctx.before
      assert %{"stage" => "kept"} = entry(ctx.agent)
      Moves.forget(ctx.agent.id)
      due(ctx.agent)
      becomes(ctx.agent, "gone")
    end

    test "an agent that begins to work there meanwhile keeps it", ctx do
      unheard(ctx.agent, fn -> agent(ctx, %{"folder" => ctx.from, "name" => "Robin"}) end)
      assert Sources.line(becomes(ctx.agent, "stays")) =~ "Robin also works in it"
      assert listing(ctx.from) == ctx.before
      assert aside(ctx) == []
    end

    test "not before the new machine says that it has what was carried", ctx do
      CutProxy.cut(ctx.proxy)
      eventually(fn -> not Machines.attached?(ctx.second.id) end, "it being away", 800)
      due(ctx.agent)
      line = Sources.line(becomes(ctx.agent, "stays"))
      assert line =~ "#{ctx.second.name} is not here to say that it has what was carried."
      assert listing(ctx.from) == ctx.before

      # Back, and the folder there is not.
      CutProxy.mend(ctx.proxy)
      eventually(fn -> Machines.attached?(ctx.second.id) end, "it being back", 800)
      File.rename!(ctx.to, ctx.to <> "-elsewhere")
      due(ctx.agent)

      eventually(fn ->
        Sources.line(entry(ctx.agent)) =~
          "what was carried is not on #{ctx.second.name} any more."
      end)

      assert listing(ctx.from) == ctx.before

      # There again: a day from now, and then it goes.
      File.rename!(ctx.to <> "-elsewhere", ctx.to)
      due(ctx.agent)
      assert becomes(ctx.agent, "kept")["until"] > Loopyard.now() + 80_000_000
      due(ctx.agent)
      becomes(ctx.agent, "gone")
    end
  end

  describe "a reason that passes" do
    # What it left is due, and the machine it is on cannot say it has it.
    defp cannot_say(ctx) do
      agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop"})
      assert :ok = Agents.move_machine(agent.id, plan(agent, ctx))
      eventually(fn -> match?([_], Sources.for_agent(agent.id)) end)
      Sources.started(agent.id, ctx.second.id)
      becomes(agent, "kept")
      looked(agent)
      updated = before_lists(ctx.second.id)
      due(agent)
      assert Sources.line(becomes(agent, "stays")) =~ "#{ctx.second.name} needs its update"
      {agent, updated}
    end

    test "is not said of the machine the agent has left; it has its day, and can be removed",
         ctx do
      {agent, _} = cannot_say(ctx)
      assert Sources.removable?(entry(agent)) and Sources.keepable?(entry(agent))
      {third, link} = joined("third-#{System.unique_integer([:positive])}")
      start_supervised!({LoopyardRunner.Link, Keyword.put(link, :name, :third_link)}, id: :third)
      eventually(fn -> Machines.attached?(third.id) end)
      on_exit(fn -> Machines.remove(third.id) end)
      on = Agents.move_plan(agent.id, third.id, %{"path" => Path.join(ctx.tmp, "third/shop")})
      assert :ok = Agents.move_machine(agent.id, on)
      eventually(fn -> Agents.get(agent.id).machine_id == third.id end)
      mine = fn -> Enum.find(Sources.for_agent(agent.id), &(&1["machine"] == ctx.machine.id)) end
      eventually(fn -> mine.()["stage"] == "kept" end)
      refute Sources.line(mine.()) =~ ctx.second.name
      assert Sources.removable?(mine.())
      assert :ok = Sources.remove(mine.()["id"])
      eventually(fn -> mine.()["stage"] == "gone" end)
      refute File.exists?(ctx.from)
      assert File.exists?(Path.join(ctx.tmp, "third/shop/lib/shop.ex"))
    end

    test "is looked at again as that machine comes back from its update", ctx do
      {agent, updated} = cannot_say(ctx)
      updated.()
      restart_runner(:second, ctx)
      becomes(agent, "kept")
      assert File.exists?(ctx.from)
    end

    test "and as a page that shows it is opened", ctx do
      {agent, updated} = cannot_say(ctx)
      updated.()
      # Not again and again: it was looked at a moment ago.
      Sources.look_again(agent: agent.id)
      Process.sleep(300)
      assert %{"stage" => "stays"} = entry(agent)
      setting(:loopyard, :move_look_again_ms, 0)
      Sources.look_again(agent: agent.id)
      becomes(agent, "kept")
    end

    test "Remove it now looks at once, and says again why not", ctx do
      {agent, updated} = cannot_say(ctx)
      assert :ok = Sources.remove(entry(agent)["id"])
      assert Sources.line(becomes(agent, "stays")) =~ "#{ctx.second.name} needs its update"
      assert File.exists?(ctx.from)
      updated.()
      assert :ok = Sources.remove(entry(agent)["id"])
      becomes(agent, "gone")
      refute File.exists?(ctx.from)
    end
  end

  describe "what is left to say of it" do
    setup do
      setting(:loopyard, :move_look_again_ms, 0)
    end

    test "one that was removed is said for an hour", ctx do
      agent = moved(ctx)
      becomes(agent, "kept")
      assert :ok = Sources.remove(entry(agent)["id"])
      becomes(agent, "gone")

      hour = fn ago ->
        Moves.edit(Loopyard.path(["moves", "sources.json"]), [], fn entries ->
          for e <- entries, do: Map.put(e, "at", Loopyard.now() - ago)
        end)

        GenServer.cast(Sources, :look)
        :sys.get_state(Sources)
        Sources.for_agent(agent.id)
      end

      assert [_] = hour.(3_500_000)
      assert [] = hour.(3_700_000)
    end

    test "one whose folder was removed by hand is said to be gone, whatever kept it", ctx do
      for how <- [:asked, :changed, :waits] do
        from = Path.join(ctx.tmp, "hand-#{how}/shop")
        File.mkdir_p!(Path.dirname(from))
        {_, 0} = System.cmd("cp", ["-Rp", ctx.from, from])
        ctx = %{ctx | from: from, to: Path.join(ctx.tmp, "hand-#{how}/new")}
        agent = agent(ctx, %{"folder" => from, "name" => "shop"})
        assert :ok = Agents.move_machine(agent.id, plan(agent, ctx))
        eventually(fn -> match?([_], Sources.for_agent(agent.id)) end)

        case how do
          :asked ->
            :ok = Sources.keep(entry(agent)["id"])

          :changed ->
            Sources.started(agent.id, ctx.second.id)
            becomes(agent, "kept")
            looked(agent)
            File.write!(Path.join(from, "new"), "someone's")
            due(agent)
            becomes(agent, "stays")

          :waits ->
            :ok
        end

        :ok = Agents.archive(agent.id)
        File.rm_rf!(from)
        Sources.look_again()
        assert Sources.line(becomes(agent, "gone")) =~ "is not there any more."
        assert Sources.forgettable?(entry(agent))
        assert :ok = Sources.forget(entry(agent)["id"])
        assert Sources.for_agent(agent.id) == []
      end
    end

    test "of an archived agent: kept, removed or forgotten, and never what the look would keep",
         ctx do
      agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop"})
      assert :ok = Agents.move_machine(agent.id, plan(agent, ctx))
      eventually(fn -> match?([_], Sources.for_agent(agent.id)) end)
      refute Sources.removable?(entry(agent))
      assert {:error, _} = Sources.forget(entry(agent)["id"])
      :ok = Agents.archive(agent.id)
      assert Sources.line(entry(agent)) =~ "is archived, so it is not removed by itself"
      refute Sources.movable?(entry(agent))
      assert Sources.keepable?(entry(agent)) and Sources.removable?(entry(agent))

      # Asked for, and looked at all the same.
      File.write!(Path.join(ctx.from, "new"), "someone's")
      assert :ok = Sources.remove(entry(agent)["id"])
      assert Sources.line(becomes(agent, "stays")) =~ "it changed since the move (new)"
      assert File.exists?(ctx.from)
      refute Sources.removable?(entry(agent))

      # Nothing else is to become of it: forgotten, and the folder stays.
      assert Sources.forgettable?(entry(agent))
      assert :ok = Sources.forget(entry(agent)["id"])
      assert Sources.for_agent(agent.id) == []
      assert File.read!(Path.join(ctx.from, "new")) == "someone's"
      eventually(fn -> not Enum.any?(Moves.told(), &match?([_, "source_forget", _], &1)) end)
    end

    test "of an archived agent, one that is as it was is removed when asked", ctx do
      agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop"})
      assert :ok = Agents.move_machine(agent.id, plan(agent, ctx))
      eventually(fn -> match?([_], Sources.for_agent(agent.id)) end)
      :ok = Agents.archive(agent.id)
      assert :ok = Sources.remove(entry(agent)["id"])
      becomes(agent, "gone")
      refute File.exists?(ctx.from)
      assert File.exists?(Path.join(ctx.to, "lib/shop.ex"))
    end
  end

  test "the folder itself has the mode it had, there and back", ctx do
    for {mode, n} <- Enum.with_index([0o755, 0o750, 0o555]) do
      from = Path.join(ctx.tmp, "modes#{n}/old/shop")
      File.mkdir_p!(from)
      File.write!(Path.join(from, "a"), "a")
      File.chmod!(from, mode)
      ctx = %{ctx | from: from, to: Path.join(ctx.tmp, "modes#{n}/new/shop")}
      agent = agent(ctx, %{"folder" => from, "name" => "shop"})
      assert :ok = Agents.move_machine(agent.id, plan(agent, ctx))
      eventually(fn -> Agents.get(agent.id).machine_id == ctx.second.id end)
      assert Bitwise.band(File.stat!(ctx.to).mode, 0o7777) == mode

      back = Agents.move_plan(agent.id, ctx.machine.id)
      assert back["ok"], inspect(back["checks"])
      assert :ok = Agents.move_machine(agent.id, back)
      eventually(fn -> Agents.get(agent.id).machine_id == ctx.machine.id end)
      assert Bitwise.band(File.stat!(from).mode, 0o7777) == mode
      for dir <- [from, ctx.to], do: File.chmod(dir, 0o755)
    end
  end

  describe "moving back" do
    setup ctx do
      # Not to be squeezed, so that what is sent shows in the bytes.
      File.write!(Path.join(ctx.from, "big"), :crypto.strong_rand_bytes(6_000_000))
      :ok
    end

    defp there(ctx) do
      agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop"})
      assert :ok = Agents.move_machine(agent.id, plan(agent, ctx))
      eventually(fn -> match?([_], Sources.for_agent(agent.id)) end)
      agent
    end

    defp back(agent, ctx) do
      # No place is said: it goes to what it left.
      plan = Agents.move_plan(agent.id, ctx.machine.id)
      assert plan["to_base"] == ctx.from
      plan
    end

    defp carried(id, sent \\ nil) do
      receive do
        {:move_event, ^id, {:progress, p}} -> carried(id, p["send"]["bytes"])
        {:move_event, ^id, over} -> {over, sent}
      after
        20_000 -> flunk("it never ended")
      end
    end

    test "nothing that is there still is sent again", ctx do
      agent = there(ctx)
      before = listing(ctx.from)
      plan = back(agent, ctx)
      assert plan["ok"], inspect(plan["checks"])
      assert Enum.any?(plan["checks"], &(&1["text"] =~ "still there, as it was: only what"))
      Moves.start(plan, self())
      {{:done, _}, sent} = carried(plan["id"])
      assert sent < 5_000
      assert listing(ctx.from) == before
    end

    test "with the work done meanwhile; what it was made from is no more, and the other folder is what is left",
         ctx do
      agent = there(ctx)
      File.write!(Path.join(ctx.to, "lib/shop.ex"), "more work\n")
      assert :ok = Agents.move_machine(agent.id, back(agent, ctx))
      eventually(fn -> Agents.get(agent.id).machine_id == ctx.machine.id end, "it being back")
      assert Agents.full_folder(Agents.get(agent.id)) == ctx.from
      assert File.read!(Path.join(ctx.from, "lib/shop.ex")) == "more work\n"
      assert listing(ctx.from) == listing(ctx.to)

      eventually(fn -> match?([%{"machine" => _}], Sources.for_agent(agent.id)) end)
      assert entry(agent)["machine"] == ctx.second.id
      aside = fn -> Path.wildcard(Path.join(ctx.tmp, "**/.loopyard-*"), match_dot: true) end
      eventually(fn -> aside.() == [] end, "nothing being left aside")
    end

    test "one that changed since is said, and not written over", ctx do
      agent = there(ctx)
      File.write!(Path.join(ctx.from, "lib/shop.ex"), "someone's work\n")
      plan = back(agent, ctx)
      refute plan["ok"]

      assert Enum.any?(
               plan["checks"],
               &(&1["ok"] == false and &1["text"] =~ "it changed since the move (lib/shop.ex)")
             )
    end

    test "one another agent works in by now is said, and not replaced", ctx do
      agent = there(ctx)
      agent(ctx, %{"folder" => Path.join(ctx.from, "lib"), "name" => "Robin"})
      plan = back(agent, ctx)
      refute plan["ok"]
      line = "is what it left there, and Robin also works in it. Nothing is written over it"
      assert Enum.any?(plan["checks"], &(&1["ok"] == false and &1["text"] =~ line))
    end

    test "nor is one where an agent began to work since it was planned", ctx do
      agent = there(ctx)
      plan = back(agent, ctx)
      assert plan["ok"]
      other = agent(ctx, %{"folder" => ctx.from, "name" => "Robin"})
      File.write!(Path.join(ctx.to, "lib/shop.ex"), "more work\n")
      before = {listing(ctx.from), File.stat!(ctx.from).inode}
      :ok = Agents.move_machine(agent.id, plan)
      eventually(fn -> match?(%{outcome: {:failed, _}}, Agents.view(agent.id).move) end)
      assert %{outcome: {:failed, line}} = Agents.view(agent.id).move
      assert line =~ "Robin"
      assert {listing(ctx.from), File.stat!(ctx.from).inode} == before
      assert Agents.get(agent.id).machine_id == ctx.second.id
      assert Agents.full_folder(Agents.get(other.id)) == ctx.from
      assert %{"stage" => _} = entry(agent)
      let_go(agent.id, %{ctx | second: ctx.machine, machine: ctx.second})
      eventually(fn -> aside(ctx) == [] end, "nothing being left aside")
    end

    # Its runner has not taken its update: it knows nothing of what was left.
    test "to a machine that needs its update: it is its own copy, and that is said", ctx do
      agent = there(ctx)
      before_lists(ctx.machine.id)
      plan = back(agent, ctx)
      refute plan["ok"]
      line = Enum.find(plan["checks"], &(&1["ok"] == false))["text"]
      assert line =~ "is this agent's own copy, left there when it moved away."
      assert line =~ "#{ctx.machine.name} needs its update before it can look at it"
      assert line =~ "rename that folder there first, or choose another path"
    end

    test "to a folder that was sent before there were lists: it is known by its hash", ctx do
      agent = there(ctx)
      lists = Path.join([LoopyardRunner.state_dir(), "moves", "sent", "*"])
      for file <- Path.wildcard(lists), do: File.rm!(file)
      plan = back(agent, ctx)
      assert plan["ok"], inspect(plan["checks"])
      assert Enum.any?(plan["checks"], &(&1["text"] =~ "still there, as it was"))

      # And one that is not what was sent is not.
      for file <- Path.wildcard(lists), do: File.rm!(file)
      File.write!(Path.join(ctx.from, "lib/shop.ex"), "someone's work\n")
      plan = back(agent, ctx)
      refute plan["ok"]
      line = Enum.find(plan["checks"], &(&1["ok"] == false))["text"]
      assert line =~ "has no list of what was sent, so whether it is as it was cannot be checked"
    end

    test "one that was to be kept: it is said that it takes its place", ctx do
      agent = there(ctx)
      Sources.keep(entry(agent)["id"])
      plan = back(agent, ctx)
      assert plan["ok"]
      assert Enum.any?(plan["checks"], &(&1["text"] =~ "You asked to keep what it left on"))
    end

    test "cancelled on the way back, what it left is as it was", ctx do
      agent = there(ctx)
      before = listing(ctx.from)
      plan = back(agent, ctx)
      pid = Moves.start(plan, self())
      {{:done, _}, _} = carried(plan["id"])
      # In place, and then given up: the agent did not start.
      Moves.stop(pid, plan)
      eventually(fn -> Moves.owed() |> Enum.all?(&(List.last(&1) != plan["id"])) end)
      assert listing(ctx.from) == before
      assert %{"stage" => "waits"} = entry(agent)
    end
  end
end
