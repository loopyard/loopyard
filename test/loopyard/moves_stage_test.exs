defmodule Loopyard.MovesStageTest do
  # Every stage a move can be in (`Loopyard.Moves.Stage`), what ends each,
  # and that it always ends in one of two ways.
  use Loopyard.Case, async: false

  import Loopyard.Moving
  alias Loopyard.{CutProxy, Moves}
  alias Loopyard.Moves.Stage

  describe "the declaration" do
    test "every stage has a line, a time, a rule for Cancel and one for a restart" do
      plan = %{"from_name" => "One", "to_name" => "Two"}

      for kind <- Stage.kinds(), stage <- Stage.all(kind) do
        spec = Stage.spec(kind, stage)
        who = "#{kind} #{stage}"
        assert String.length(Stage.line(kind, stage, plan)) > 10, who
        refute Stage.line(kind, stage, plan) =~ "%{", who
        assert Stage.timeout(kind, stage) in 1_000..50_000_000, who
        assert Map.has_key?(spec, :cancel), who
        assert spec.cancel in [:drop, :stay, :wait, :put_back, nil], who
        assert spec.over in [:put_back, :stay, :gone, :hold, :cancel, :stop, :arrived], who
        # Nothing is packed because a process is only taken to have ended.
        refute kind == :machine and spec.over == :gone, who
        assert spec.restart in [:again, :on, :put_back, :arrived], who

        if spec.over in [:put_back, :stay, :cancel],
          do: assert(Stage.late(kind, stage, plan), who)
      end

      # Only a move that is being cancelled cannot be.
      assert [:cancelling] =
               Enum.filter(Stage.all(:machine), &(Stage.cancel(:machine, &1) == nil))
    end

    test "every stage can be reached, leads only to ones there are, and to an end" do
      for kind <- Stage.kinds() do
        all = Stage.all(kind)

        for stage <- all do
          next = Stage.spec(kind, stage).next
          assert next != [] and next -- (all ++ Stage.ends()) == []
          assert Enum.any?(reached(kind, [stage]), &(&1 in Stage.ends())), "#{stage}"
        end

        assert all -- reached(kind, Stage.begins(kind)) == []
      end
    end

    defp reached(kind, stages) do
      more =
        for stage <- stages,
            stage not in Stage.ends(),
            next <- Stage.spec(kind, stage).next,
            uniq: true,
            do: next

      all = Enum.uniq(stages ++ more)
      if length(all) == length(stages), do: all, else: reached(kind, all)
    end
  end

  setup ctx do
    if ctx[:describe] == "the declaration", do: :ok, else: {:ok, moving(ctx)}
  end

  describe "starting on the new machine" do
    setup do
      Loopyard.Shapes.watch()
    end

    defp starting(ctx) do
      agent = working(ctx)
      before = listing(ctx.from)
      assert :ok = Agents.move_machine(agent.id, plan(agent, ctx), :now)
      at(agent.id, :starting)
      assert Agents.get(agent.id).machine_id == ctx.second.id
      {agent, before}
    end

    test "it is over only when the agent is up there: then it is told, and only then settled",
         ctx do
      {agent, before} = starting(ctx)
      view = Agents.view(agent.id).move
      assert view.outcome == :going and view.cancel
      assert view.line =~ "The agent is starting on #{ctx.second.name}"
      refute said?(agent.id, "Continued on")

      up_there(agent.id, ctx)
      eventually(fn -> said?(agent.id, "Continued on") end, "the move being over")
      assert Agents.view(agent.id).move.outcome == :done
      assert Moves.kept(agent.id) == nil
      assert listing(ctx.to) == before and listing(ctx.from) == before
      assert told?(agent.id, "you now run on #{ctx.second.name}")
      told = fn -> not Enum.any?(Moves.told(), &(hd(&1) == ctx.second.id)) end
      eventually(told, "it being settled")
    end

    test "a start that fails there puts everything back, and the agent goes on where it was",
         ctx do
      {agent, before} = starting(ctx)
      proc = Agents.proc_id(Agents.get(agent.id))
      Agents.from_runner(ctx.second.id, {:start_failed, proc, "No such program."})

      put_back(agent.id, ctx)
      assert listing(ctx.from) == before
      assert %{outcome: {:failed, text}} = Agents.view(agent.id).move
      assert text =~ "It could not be started there. No such program."
      goes_on(agent)
    end

    test "a coding agent that ends as it starts there puts everything back too", ctx do
      {agent, _} = starting(ctx)
      proc = Agents.proc_id(Agents.get(agent.id))
      Agents.from_runner(ctx.second.id, {:exited, proc, 1, 143, "killed"})
      put_back(agent.id, ctx)
      goes_on(agent)
    end

    test "cancelled there: at once, and the agent goes on where it was", ctx do
      {agent, _} = starting(ctx)
      assert :ok = Agents.move_cancel(agent.id)
      assert Agents.get(agent.id).machine_id == ctx.machine.id
      put_back(agent.id, ctx)
      goes_on(agent)
    end

    test "it does not start in its time: put back", ctx do
      stages(%{starting: 700})
      {agent, _} = starting(ctx)
      put_back(agent.id, ctx)
      assert %{outcome: {:failed, text}} = Agents.view(agent.id).move
      assert text =~ "It did not start on #{ctx.second.name} within ten minutes."
      goes_on(agent)
    end

    test "that machine goes away: the page says who is waited for and until when, and Cancel works",
         ctx do
      {agent, _} = starting(ctx)
      CutProxy.cut(ctx.proxy)
      eventually(fn -> not Machines.attached?(ctx.second.id) end, "it being away", 800)
      eventually(fn -> not Agents.view(agent.id).status.online end)
      view = Agents.view(agent.id).move
      assert view.line =~ "as soon as #{ctx.second.name} is back"
      assert view.until > Loopyard.now()

      {us, :ok} = :timer.tc(fn -> Agents.move_cancel(agent.id) end)
      assert us < 1_000_000
      assert Agents.get(agent.id).machine_id == ctx.machine.id
      goes_on(agent)
      # What is there is owed, and taken away once it is back.
      assert [_] = for([at, _] = owed <- Moves.owed(), at == ctx.second.id, do: owed)
      assert File.exists?(ctx.to)
      CutProxy.mend(ctx.proxy)
      put_back(agent.id, ctx)
    end

    test "the server starts again meanwhile: it goes on, and is told as it would have been",
         ctx do
      {agent, _} = starting(ctx)
      restart(agent.id)
      at(agent.id, :starting)
      assert {_, "starting"} = Moves.kept(agent.id)
      up_there(agent.id, ctx)
      eventually(fn -> told?(agent.id, "you now run on #{ctx.second.name}") end, "it being told")
      assert Moves.kept(agent.id) == nil
    end

    test "the server starts again meanwhile, and then it is cancelled: put back", ctx do
      {agent, before} = starting(ctx)
      restart(agent.id)
      at(agent.id, :starting)
      assert :ok = Agents.move_cancel(agent.id)
      put_back(agent.id, ctx)
      assert listing(ctx.from) == before
      goes_on(agent)
    end

    test "archived there: it is put back first, and its record says where it was", ctx do
      {agent, _} = starting(ctx)
      assert :ok = Agents.archive(agent.id)
      assert %{archived: true, machine_id: at, folder: folder} = Agents.get(agent.id)
      assert at == ctx.machine.id and folder == ctx.from
      assert Moves.kept(agent.id) == nil
      nothing_there(ctx)
    end
  end

  # Told that the move did not happen, and at work again.
  defp goes_on(agent) do
    eventually(fn -> told?(agent.id, "did not happen") end, "it being told")
    eventually(fn -> phase(agent.id) in [:ready, :working] end, "it running where it was", 400)
    # Its next answer comes from there.
    :ok = Agents.send_message(agent.id, "still there?")
    eventually(fn -> Enum.any?(said(agent.id), &(&1 =~ "echo:")) end, "an answer", 400)
  end

  describe "coming to a stopping place" do
    test "cancelled once it was interrupted: it is told, and gets what was written meanwhile",
         ctx do
      setting(:loopyard, :update_finish_ms, 200)
      agent = working(ctx, "slow ignore once")
      assert :ok = Agents.move_machine(agent.id, plan(agent, ctx), :drain)

      eventually(
        fn -> match?(%{stage: :interrupting}, :sys.get_state(server(agent.id)).pause) end,
        "it being interrupted"
      )

      :ok = Agents.send_message(agent.id, "written meanwhile")
      assert :ok = Agents.move_cancel(agent.id)
      assert Agents.view(agent.id).move == nil
      assert told?(agent.id, "did not happen")
      :ok = Agents.interrupt(agent.id)
      eventually(fn -> Agents.view(agent.id).status.queued == 0 end, "nothing waiting", 400)
      put_back(agent.id, ctx)
    end

    test "cancelled as its process ends: said at once, and it starts again where it was", ctx do
      agent = working(ctx)
      :sys.suspend(LoopyardRunner.Link)
      plan = resumed_plan(agent, ctx)
      assert :ok = Agents.move_machine(agent.id, plan, :now)
      assert stage(agent.id) == :stopping
      assert :ok = Agents.move_cancel(agent.id)
      assert %{stage: :cancelling, cancelling: true, cancel: false} = Agents.view(agent.id).move
      assert :ok = Agents.move_cancel(agent.id)
      :sys.resume(LoopyardRunner.Link)
      put_back(agent.id, ctx)
      goes_on(agent)
    end

    # Worked out before its machine stopped answering.
    defp resumed_plan(agent, ctx) do
      :sys.resume(LoopyardRunner.Link)
      plan = plan(agent, ctx)
      :sys.suspend(LoopyardRunner.Link)
      plan
    end

    test "the server starts again once the stop was asked for: the move goes on", ctx do
      agent = working(ctx)
      plan = plan(agent, ctx)
      :sys.suspend(LoopyardRunner.Link)
      assert :ok = Agents.move_machine(agent.id, plan, :now)
      assert stage(agent.id) == :stopping
      restart(agent.id)
      assert stage(agent.id) == :stopping
      :sys.resume(LoopyardRunner.Link)
      at(agent.id, :starting)
      assert %{"stop" => :done} = Map.new(Agents.view(agent.id).move.steps, &{&1.id, &1.state})
    end

    test "cancelled as it ends, and the server starts again: it stays cancelled", ctx do
      agent = working(ctx)
      plan = plan(agent, ctx)
      :sys.suspend(LoopyardRunner.Link)
      assert :ok = Agents.move_machine(agent.id, plan, :now)
      assert :ok = Agents.move_cancel(agent.id)
      restart(agent.id)
      assert %{stage: :cancelling, line: "Cancelled." <> _} = Agents.view(agent.id).move
      :sys.resume(LoopyardRunner.Link)
      put_back(agent.id, ctx)
      assert said?(agent.id, "was cancelled. Everything was put back")
      goes_on(agent)
    end

    # The agent on the machine that can be cut off, moving to the first one.
    defp ending_there(ctx) do
      setting(:loopyard, :move_stop_again_ms, 100)
      agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop", "machine_id" => ctx.second.id})
      :ok = Agents.send_message(agent.id, "hello")
      eventually(fn -> phase(agent.id) == :starting end)
      up_there(agent.id, ctx)
      eventually(fn -> phase(agent.id) in [:ready, :working] end, "it being up")
      plan = Agents.move_plan(agent.id, ctx.machine.id, %{"path" => ctx.to})
      assert plan["ok"], inspect(plan["checks"] || plan["problem"])
      CutProxy.cut(ctx.proxy)
      assert :ok = Agents.move_machine(agent.id, plan, :now)
      eventually(fn -> not Machines.attached?(ctx.second.id) end, "it being away", 800)
      eventually(fn -> not Agents.view(agent.id).status.online end)
      agent
    end

    test "its machine is away: nothing is packed until it has said that the agent ended",
         ctx do
      agent = ending_there(ctx)
      pid = server(agent.id)
      view = Agents.view(agent.id).move
      assert view.stage == :stopping and view.cancel
      assert view.line =~ "Waiting for #{ctx.second.name} to say that the agent has ended there"
      assert view.until > Loopyard.now()

      # What was taken for its end before: that nothing was heard for a while.
      send(pid, {:pause_timeout, :sys.get_state(pid).pause.ref})
      send(pid, {:stop_timeout, :sys.get_state(pid).proc})
      Process.sleep(300)
      assert stage(agent.id) == :stopping

      # Back, it says so, asked again.
      CutProxy.mend(ctx.proxy)
      eventually(fn -> Agents.get(agent.id).machine_id == ctx.machine.id end, "it moved", 1_600)
      assert listing(ctx.to) == listing(ctx.from)
    end

    test "its machine stays away: given up, said, and it goes on once that is back", ctx do
      stages(%{stopping: 1_500, cancelling: 100})
      agent = ending_there(ctx)
      at(agent.id, :cancelling)
      Process.sleep(500)
      view = Agents.view(agent.id).move
      assert view.stage == :cancelling and view.until == nil
      assert view.line =~ "did not say that the agent had ended there, so nothing was sent."
      assert view.line =~ "as soon as that machine is back"
      stages(%{})
      CutProxy.mend(ctx.proxy)

      eventually(
        fn -> not match?(%{outcome: :going}, Agents.view(agent.id).move) end,
        "over",
        800
      )

      assert Agents.get(agent.id).machine_id == ctx.second.id

      assert said?(
               agent.id,
               "It was not moved to #{ctx.machine.name}: #{ctx.second.name} did not"
             )

      assert Moves.kept(agent.id) == nil
      refute File.exists?(ctx.to)
    end

    test "the server starts again once it was interrupted: put back, and it is told", ctx do
      setting(:loopyard, :update_finish_ms, 100)
      agent = working(ctx, "slow ignore once")
      assert :ok = Agents.move_machine(agent.id, plan(agent, ctx), :drain)
      eventually(fn -> match?({%{"asked" => "interrupt"}, _}, Moves.kept(agent.id)) end)
      restart(agent.id)
      eventually(fn -> said?(agent.id, "stopped when Loopyard restarted") end)
      assert told?(agent.id, "did not happen")
      put_back(agent.id, ctx)
    end

    test "it never settles: given up in the end, and it stays", ctx do
      stages(%{finishing: 400})
      agent = working(ctx)
      assert :ok = Agents.move_machine(agent.id, plan(agent, ctx), :drain)
      eventually(fn -> said?(agent.id, "did not come to a stopping place") end)
      put_back(agent.id, ctx)
      assert phase(agent.id) == :working
    end

    test "archived meanwhile: nothing of the move is kept", ctx do
      agent = working(ctx)
      assert :ok = Agents.move_machine(agent.id, plan(agent, ctx), :drain)
      assert stage(agent.id) == :finishing
      assert :ok = Agents.archive(agent.id)
      assert Moves.kept(agent.id) == nil
      assert Moves.recover_archived() == []
      assert Agents.get(agent.id).machine_id == ctx.machine.id
    end
  end

  describe "waiting for an update" do
    defp waiting(ctx) do
      agent = agent(ctx, %{"folder" => ctx.from, "name" => "shop"})
      :ok = Agents.send_message(agent.id, "hello")
      eventually(fn -> phase(agent.id) == :ready end, "the agent being ready")
      plan = plan(agent, ctx)
      assert {:ok, _} = Agents.pause(agent.id)
      eventually(fn -> Agents.view(agent.id).status.update == :held end, "the agent held")
      assert :ok = Agents.move_machine(agent.id, plan)
      agent
    end

    test "the server starts again: it still waits, and begins when the update is over", ctx do
      agent = waiting(ctx)
      restart(agent.id)
      assert %{stage: :waiting, waiting: line} = Agents.view(agent.id).move
      assert line =~ "is being updated"
      assert :ok = Agents.pick_up(agent.id)
      eventually(fn -> Agents.get(agent.id).machine_id == ctx.second.id end, "it moved", 800)
    end

    test "it is given up after an hour, and said", ctx do
      stages(%{waiting: 300})
      agent = waiting(ctx)
      eventually(fn -> said?(agent.id, "was still being updated after an hour") end)
      assert Agents.view(agent.id).move == nil and Moves.kept(agent.id) == nil
      # The update is not disturbed by it.
      assert Agents.view(agent.id).status.update == :held
      assert :ok = Agents.pick_up(agent.id)
      put_back(agent.id, ctx)
    end

    test "looked at again: said, and cancelled then it does not begin after all", ctx do
      agent = waiting(ctx)
      # What it asks the second machine is not answered for now.
      :sys.suspend(:second_link)
      assert :ok = Agents.pick_up(agent.id)
      at(agent.id, :looking)
      assert %{line: "Looking at both" <> _} = Agents.view(agent.id).move
      assert :ok = Agents.move_cancel(agent.id)
      assert Agents.view(agent.id).move == nil
      :sys.resume(:second_link)
      Process.sleep(1_500)
      put_back(agent.id, ctx)
    end
  end

  describe "the carrying" do
    setup ctx do
      File.write!(Path.join(ctx.from, "big"), :crypto.strong_rand_bytes(20_000_000))
      :ok
    end

    test "its process dies: the agent's server does not, and everything is put back", ctx do
      agent = working(ctx)
      assert :ok = Agents.move_machine(agent.id, plan(agent, ctx), :now)
      at(agent.id, :carrying)
      pid = server(agent.id)
      Process.exit(:sys.get_state(pid).move.task, :kill)
      put_back(agent.id, ctx)
      assert server(agent.id) == pid
      assert said?(agent.id, "It stopped unexpectedly on the way.")
      goes_on(agent)
    end

    test "it ends with the agent's server: two never carry the same", ctx do
      agent = working(ctx)
      assert :ok = Agents.move_machine(agent.id, plan(agent, ctx), :now)
      at(agent.id, :carrying)
      task = :sys.get_state(server(agent.id)).move.task
      restart(agent.id)
      eventually(fn -> not Process.alive?(task) end, "the first carrying being over")
      at(agent.id, :starting)
    end

    test "nothing is heard of it for too long: put back", ctx do
      stages(%{carrying: 500, paused: 500, placing: 500})
      agent = working(ctx)
      # The new machine takes the question and never answers.
      plan = plan(agent, ctx)
      :sys.suspend(:second_link)
      assert :ok = Agents.move_machine(agent.id, plan, :now)
      eventually(fn -> said?(agent.id, "It was not moved") end, "it being put back", 400)
      :sys.resume(:second_link)
      put_back(agent.id, ctx)
      goes_on(agent)
    end

    test "waiting for a machine, the page says for which and until when", ctx do
      agent = working(ctx)
      plan = plan(agent, ctx)
      CutProxy.cut_after(ctx.proxy, 4_000_000)
      assert :ok = Agents.move_machine(agent.id, plan, :now)
      at(agent.id, :paused)

      eventually(fn -> Agents.view(agent.id).move.line =~ "Waiting for #{ctx.second.name}" end)
      view = Agents.view(agent.id).move
      assert view.until > Loopyard.now() and view.until < Loopyard.now() + Moves.wait_ms() + 1_000
      assert view.all["of"] >= 20_000_000
      assert view.left_ms == nil
      CutProxy.mend(ctx.proxy)
      at(agent.id, :starting, 1_600)
    end
  end

  test "what a machine owes a move is asked for again until it is done", ctx do
    CutProxy.cut(ctx.proxy)
    eventually(fn -> not Machines.attached?(ctx.second.id) end, "it being away", 800)
    Moves.settle(ctx.second.id, "gone-by")
    Process.sleep(200)
    assert [ctx.second.id, "settle", "gone-by"] in Moves.told()
    CutProxy.mend(ctx.proxy)
    told = fn -> [ctx.second.id, "settle", "gone-by"] not in Moves.told() end
    eventually(told, "it having been told", 800)
  end
end
