defmodule Loopyard.MovesTurnsTest do
  # Many moves at once: how many of them go on at one machine, who is next,
  # and that a slow machine holds up nobody else.
  use Loopyard.Case, async: false

  import Loopyard.Moving
  alias Loopyard.Moves
  alias Loopyard.Moves.{Queue, Sources, Turns}

  # A process that asks for a turn and says what it was told.
  defp asks(name, machines) do
    test = self()

    pid =
      spawn_link(fn ->
        send(test, {name, Turns.ask(machines)})

        receive do
          :move_turn -> send(test, {name, :go})
        end

        Process.sleep(:infinity)
      end)

    assert_receive {^name, said}
    {pid, said}
  end

  defp ends(pid) do
    Process.unlink(pid)
    Process.exit(pid, :kill)
  end

  describe "turns" do
    test "two at a machine, the rest in the order they asked; an end gives its turn on" do
      {a, :go} = asks(:a, ["m1", "m2"])
      {b, :go} = asks(:b, ["m1", "m3"])
      {_c, :wait} = asks(:c, ["m1", "m4"])
      {_d, :wait} = asks(:d, ["m1", "m2"])
      # Nobody else is held up by them.
      {_e, :go} = asks(:e, ["m5", "m6"])
      # m4 is wanted by one that asked before.
      {_f, :wait} = asks(:f, ["m4", "m7"])

      ends(a)
      assert_receive {:c, :go}
      assert_receive {:f, :go}
      refute_receive {:d, :go}, 50
      ends(b)
      assert_receive {:d, :go}
    end

    test "one that is on its way already has its turn whatever others have" do
      {_a, :go} = asks(:a, ["h1", "h2"])
      {_b, :go} = asks(:b, ["h1", "h2"])
      Turns.hold(["h1", "h2"])
      assert Turns.ask(["h1", "h2"]) == :go
      {_c, :wait} = asks(:c, ["h1", "h2"])
      Turns.done()
      refute_receive {:c, :go}, 50
    end
  end

  describe "agents" do
    setup ctx do
      Loopyard.Shapes.watch()
      {:ok, moving(ctx)}
    end

    defp busy(ctx, n) do
      from = Path.join(ctx.tmp, "many#{n}/old/shop")
      File.mkdir_p!(from)
      File.write!(Path.join(from, "f"), :crypto.strong_rand_bytes(200_000))
      ctx = %{ctx | from: from, to: Path.join(ctx.tmp, "many#{n}/new/shop")}
      {working(ctx), ctx}
    end

    defp starting(ids), do: Enum.filter(ids, &(stage(&1) == :starting))

    test "eight at once: two are carried, the others go on working until it is their turn, and all arrive",
         ctx do
      all = for n <- 1..8, do: busy(ctx, n)
      ids = for {agent, _} <- all, do: agent.id
      for {agent, at} <- all, do: :ok = Agents.move_machine(agent.id, plan(agent, at), :now)

      eventually(fn -> length(starting(ids)) == 2 end, "the first two there", 1_600)
      waiting = for id <- ids, stage(id) == :queued, do: id
      assert length(waiting) == 6

      for id <- waiting do
        assert phase(id) == :working
        assert Agents.view(id).move.line =~ "go first"
      end

      # One that waits is cancelled, and goes on as if nothing had been said.
      [left | _] = Enum.reverse(waiting)
      assert :ok = Agents.move_cancel(left)
      assert phase(left) == :working and Moves.kept(left) == nil

      # One whose server starts again keeps wanting to go.
      [again | _] = waiting
      restart(again)

      for _ <- 1..7 do
        eventually(fn -> starting(ids) != [] end, "the next there", 1_600)
        assert length(starting(ids)) <= 2
        up_there(hd(starting(ids)), ctx)
        eventually(fn -> length(starting(ids)) <= 2 end)
        Process.sleep(50)
      end

      for {agent, at} <- all, agent.id != left do
        eventually(fn -> Agents.view(agent.id).move[:outcome] == :done end, "it arrived", 1_600)
        assert Agents.get(agent.id).machine_id == ctx.second.id
        assert listing(at.to) == listing(at.from)
      end

      assert Agents.get(left).machine_id == ctx.machine.id
      assert :sys.get_state(Turns).turns == []
    end

    test "the queue answers while it looks at a machine, and one may be cancelled then", ctx do
      agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop"})
      plan = Queue.plan([agent.id], ctx.second.id, Path.join(ctx.tmp, "new"))
      assert plan["ok"], inspect(plan)
      # The agent's server is what is slow here.
      :sys.suspend(server(agent.id))
      assert :ok = Queue.start(plan)
      eventually(fn -> match?([%{"looking" => true}], Queue.get()["items"]) end)
      assert :ok = Queue.cancel(agent.id)
      assert %{"running" => false, "items" => [%{"said" => "Cancelled."}]} = Queue.get()
      :sys.resume(server(agent.id))
      eventually(fn -> :sys.get_state(Queue).looking == nil end)
      eventually(fn -> not match?(%{outcome: :going}, Agents.view(agent.id).move) end)
      put_back(agent.id, ctx)
      assert :ok = Queue.clear()
    end

    test "a machine that does not answer holds up only what was left on it", ctx do
      ref = make_ref()
      :sys.replace_state(Sources, &put_in(&1.busy[ref], {"other", "a-slow-machine"}))

      agent = working(ctx)
      :ok = Agents.move_machine(agent.id, plan(agent, ctx), :now)
      at(agent.id, :starting)
      up_there(agent.id, ctx)
      eventually(fn -> match?([%{"stage" => "kept"}], Sources.for_agent(agent.id)) end)
      [entry] = Sources.for_agent(agent.id)
      assert :ok = Sources.remove(entry["id"])
      eventually(fn -> not File.exists?(ctx.from) end, "it removed", 800)

      :sys.replace_state(Sources, fn s -> %{s | busy: Map.delete(s.busy, ref)} end)
    end
  end
end
