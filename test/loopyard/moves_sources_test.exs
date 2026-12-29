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
               &(&1["ok"] == false and &1["text"] =~ "it changed since: lib/shop.ex")
             )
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
