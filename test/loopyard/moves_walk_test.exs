defmodule Loopyard.MovesWalkTest do
  # Whatever happens to a move, and in whatever order, it ends in one of two
  # ways: the agent is on the new machine with everything that was sent, or
  # it is where it was with nothing left on the new one. And giving one up
  # does not take long, however much was on its way.
  use Loopyard.Case, async: false

  import Loopyard.Moving
  alias Loopyard.{CutProxy, Moves}
  alias Loopyard.Moves.Sources

  @moduletag timeout: 600_000

  setup ctx do
    Loopyard.Shapes.watch()
    {:ok, moving(ctx)}
  end

  # More of them, or the one that failed: `LOOPYARD_WALKS=200`,
  # `LOOPYARD_WALK_SEED=...` (said when one fails).
  test "a random walk ends arrived, or put back", ctx do
    walks = String.to_integer(System.get_env("LOOPYARD_WALKS", "12"))
    first = String.to_integer(System.get_env("LOOPYARD_WALK_SEED", "#{:rand.uniform(1_000_000)}"))
    File.write!(Path.join(ctx.from, "big"), :crypto.strong_rand_bytes(8_000_000))

    ended =
      for n <- 1..walks do
        seed = first + n - 1
        :rand.seed(:exsss, {seed, seed, seed})

        try do
          walk(ctx, n)
        rescue
          error ->
            IO.puts("\nLOOPYARD_WALK_SEED=#{seed}: #{inspect(Process.get(:walked), limit: 200)}")
            record(Process.get(:walking))
            reraise error, __STACKTRACE__
        end
      end

    if System.get_env("LOOPYARD_TIMES"), do: IO.inspect(Enum.frequencies(ended), label: "walks")
  end

  # What the agent's server and its record say, for one that failed.
  defp record(nil), do: :ok

  defp record(id) do
    state = :sys.get_state(server(id))
    IO.inspect(Map.take(state, [:phase, :proc, :online, :stopping, :move, :pause]), limit: 40)

    IO.inspect(Agents.view(id).move, label: "seen", limit: 60)

    for m <- Machines.list(),
        do: IO.inspect({m.machine.name, Moves.why_not(m.machine.id)}, label: "machine")

    for entry <- id |> Agents.Log.read() |> Enum.take(-25),
        do: entry |> inspect(limit: 30, printable_limit: 160) |> String.slice(0, 260) |> IO.puts()
  end

  @events [:cut, :mend, :cancel, :hurry, :server, :runner, :old_runner, :write, :short, :nothing]

  defp walk(ctx, n) do
    # A folder of its own for each.
    from = Path.join(ctx.tmp, "walk#{n}/old/shop")
    File.mkdir_p!(Path.dirname(from))
    {_, 0} = System.cmd("cp", ["-Rp", ctx.from, from])
    ctx = %{ctx | from: from, to: Path.join(ctx.tmp, "walk#{n}/new/shop")}
    before = listing(from)
    Application.put_env(:loopyard, :move_stage_ms, %{})
    setting(:loopyard, :update_finish_ms, Enum.random([100, 400, 2_000]))

    busy? = :rand.uniform(4) > 1
    both_here(ctx)

    agent =
      if busy?,
        do: working(ctx, Enum.random(["slow build", "slow ignore once"])),
        else: agent(ctx, %{"folder" => from, "name" => "shop"})

    Process.put(:walking, agent.id)
    how = Enum.random([:drain, :now])
    fails? = :rand.uniform(4) == 1
    Process.put(:walked, [{:begun, busy?, how, fails?}])
    if :rand.uniform(3) == 1, do: CutProxy.cut_after(ctx.proxy, :rand.uniform(8_000_000))
    assert :ok = Agents.move_machine(agent.id, plan_here(agent, ctx), how)

    for _ <- 1..:rand.uniform(6) do
      Process.sleep(Enum.random([0, 5, 30, 120, 400]))
      event = Enum.random(@events)
      Process.put(:walked, [{event, stage(agent.id)} | Process.get(:walked)])
      happens(event, agent.id, ctx)
    end

    CutProxy.mend(ctx.proxy)
    over(agent.id, ctx, fails?, 2_400)
    Application.put_env(:loopyard, :move_stage_ms, %{})

    # What was sent is what is here, whatever happened.
    assert listing(from) == before
    assert Moves.kept(agent.id) == nil

    result =
      if Agents.get(agent.id).machine_id == ctx.second.id do
        assert Agents.full_folder(Agents.get(agent.id)) == ctx.to
        assert listing(ctx.to) == before
        assert [%{"machine" => _}] = Sources.for_agent(agent.id)
        if busy?, do: eventually(fn -> told?(agent.id, "you now run on") end, "it being told")
        assert Moves.left(agent.id) == nil
        :arrived
      else
        assert Sources.for_agent(agent.id) == []
        # What a move that waited too long keeps there for the next try is said.
        let_go(agent.id, ctx)
        put_back(agent.id, ctx)
        usable(agent.id, ctx)
        :put_back
      end

    Agents.archive(agent.id)
    result
  end

  # The link may be down as it is worked out: then once it is not.
  defp plan_here(agent, ctx) do
    plan = Agents.move_plan(agent.id, ctx.second.id, %{"path" => ctx.to})

    if plan["ok"] do
      plan
    else
      CutProxy.mend(ctx.proxy)
      eventually(fn -> Moves.why_not(ctx.second.id) == nil end, "it being there", 800)
      plan(agent, ctx)
    end
  end

  defp happens(:cut, _id, ctx), do: CutProxy.cut(ctx.proxy)
  defp happens(:mend, _id, ctx), do: CutProxy.mend(ctx.proxy)
  defp happens(:cancel, id, _ctx), do: Agents.move_cancel(id)
  defp happens(:hurry, id, _ctx), do: Agents.move_hurry(id)
  defp happens(:server, id, _ctx), do: restart(id)
  defp happens(:runner, _id, ctx), do: restart_runner(:second, ctx)

  defp happens(:old_runner, _id, ctx), do: restart_runner(:first, ctx)

  defp happens(:write, id, _ctx), do: Agents.send_message(id, "written meanwhile")

  # The stages entered from here on take too long soon.
  defp happens(:short, _id, _ctx) do
    ms = Enum.random([50, 300, 1_000])
    stages = [:finishing, :carrying, :paused, :placing, :starting]
    Application.put_env(:loopyard, :move_stage_ms, Map.new(stages, &{&1, ms}))
  end

  defp happens(:nothing, _id, _ctx), do: :ok

  # Until it is over; on the new machine, it comes up or it does not.
  defp over(id, ctx, fails?, tries) do
    case Agents.view(id).move do
      %{outcome: :going, stage: stage} ->
        if tries == 0, do: flunk("it hangs: #{stage}")

        if stage == :starting and phase(id) == :starting do
          proc = Agents.proc_id(Agents.get(id))

          if fails?,
            do: Agents.from_runner(ctx.second.id, {:start_failed, proc, "It cannot."}),
            else: up_there(id, ctx)
        end

        Process.sleep(50)
        over(id, ctx, fails?, tries - 1)

      _ ->
        :ok
    end
  end

  # The two runners share this VM's processes: the second, as it attaches,
  # names the first one's too, and is told to stop them as not its own. So
  # none is started while one of them is on its way back.
  defp both_here(ctx) do
    for m <- [ctx.machine, ctx.second],
        do: eventually(fn -> Moves.why_not(m.id) == nil end, "both machines", 800)
  end

  # At work where it was, or there for the next message.
  defp usable(id, ctx) do
    both_here(ctx)
    :ok = Agents.interrupt(id)
    :ok = Agents.send_message(id, "still there?")

    eventually(
      fn ->
        if phase(id) == :working, do: Agents.interrupt(id)
        # Stopped as "not its own" by the second runner, which came back a
        # moment after both were here (`both_here/1`): it starts again.
        if phase(id) == :idle, do: Agents.send_message(id, "still there?")
        Enum.any?(said(id), &(&1 =~ "echo:"))
      end,
      "an answer where it was",
      800
    )
  end

  # The folder an agent leaves is in use by another one, or comes to be; it is
  # kept, removed and moved back to, all at once. Whatever comes of it, each
  # agent's folder holds what that agent has in it: no file of one is ever
  # taken away or replaced, but by a move of its own that has put the same
  # elsewhere first.
  test "a random walk there and back, with another agent in the folder", ctx do
    walks = String.to_integer(System.get_env("LOOPYARD_WALKS", "12"))
    first = String.to_integer(System.get_env("LOOPYARD_WALK_SEED", "#{:rand.uniform(1_000_000)}"))

    seen =
      for n <- 1..walks do
        seed = first + n - 1
        :rand.seed(:exsss, {seed, seed, seed})

        try do
          back_walk(ctx, n)
        rescue
          error ->
            IO.puts("\nLOOPYARD_WALK_SEED=#{seed}: #{inspect(Process.get(:walked), limit: 200)}")
            IO.inspect(Sources.list(), limit: 80)
            reraise error, __STACKTRACE__
        end
      end

    if System.get_env("LOOPYARD_TIMES"),
      do: seen |> List.flatten() |> Enum.frequencies() |> IO.inspect(label: "there and back")
  end

  @there_and_back [:keep, :remove, :due, :back, :back, :cancel, :robin, :robin_writes] ++
                    [:work, :cut, :mend, :server, :started, :pause]

  defp back_walk(ctx, n) do
    CutProxy.mend(ctx.proxy)
    both_here(ctx)
    from = Path.join(ctx.tmp, "back#{n}/old/shop")
    File.mkdir_p!(Path.dirname(from))
    {_, 0} = System.cmd("cp", ["-Rp", ctx.from, from])
    ctx = %{ctx | from: from, to: Path.join(ctx.tmp, "back#{n}/new/shop")}
    agent = agent(ctx, %{"folder" => from, "name" => "shop"})
    Process.put(:walked, [])
    # Whose files are what: `:shop` those of the one that moves.
    Process.put(:files, %{shop: listing(from), robin: nil})
    if :rand.uniform(3) == 1, do: robin_comes(agent.id, ctx)
    assert :ok = Agents.move_machine(agent.id, plan(agent, ctx))
    settled(agent.id)
    assert Agents.get(agent.id).machine_id == ctx.second.id
    whole(agent.id, ctx)
    if :rand.uniform(4) > 1, do: Sources.started(agent.id, ctx.second.id)

    for _ <- 1..(6 + :rand.uniform(10)) do
      event = Enum.random(@there_and_back)
      came = there_and_back(event, agent.id, ctx)
      Process.put(:walked, [{event, came} | Process.get(:walked)])
      # Whatever goes on just now, both have what is theirs.
      if :rand.uniform(3) == 1, do: whole(agent.id, ctx)
      Process.sleep(Enum.random([0, 0, 5, 40, 200]))
    end

    CutProxy.mend(ctx.proxy)
    both_here(ctx)
    settled(agent.id)
    # What was being removed is, or is not.
    eventually(
      fn ->
        GenServer.cast(Sources, :look)
        for e <- Sources.for_agent(agent.id), e["stage"] in ["going", "removing"], do: hurry(e)
        not Enum.any?(Sources.for_agent(agent.id), &(&1["stage"] in ["going", "removing"]))
      end,
      "nothing being removed any more",
      800
    )

    whole(agent.id, ctx)
    # What was to be kept is.
    for %{"asked" => true, "folders" => folders} <- Sources.for_agent(agent.id),
        folder <- folders,
        do: assert(File.dir?(folder["path"]))

    out = Path.wildcard(Path.join(ctx.tmp, "back#{n}/**/.loopyard-*"), match_dot: true)
    let_go(agent.id, %{ctx | second: ctx.machine, machine: ctx.second})

    if out != [],
      do:
        eventually(
          fn ->
            Path.wildcard(Path.join(ctx.tmp, "back#{n}/**/.loopyard-*"), match_dot: true) == []
          end,
          "nothing being left aside",
          800
        )

    Agents.archive(agent.id)
    if robin = Process.get(:robin), do: Agents.archive(robin)
    Process.delete(:robin)
    for {event, came} <- Process.get(:walked), do: {event, came}
  end

  defp settled(id),
    do:
      eventually(
        fn -> not match?(%{outcome: :going}, Agents.view(id).move) end,
        "the move being over",
        2_400
      )

  # As when its time has come.
  defp hurry(entry) do
    Moves.edit(Loopyard.path(["moves", "sources.json"]), [], fn entries ->
      for e <- entries do
        if e["id"] == entry["id"] and e["stage"] in ["kept", "stays", "going", "removing"],
          do: Map.put(e, "look_at", 1),
          else: e
      end
    end)
  end

  # Every agent's folder is there and holds what is in it by its own doing.
  # A folder is out of the way for a moment while it is looked at, and is
  # changed for another in two steps.
  defp whole(id, ctx) do
    files = Process.get(:files)

    eventually(
      fn -> seen(Agents.full_folder(Agents.get(id))) == files.shop end,
      "the agent that moves having its files",
      800
    )

    if files.robin,
      do:
        eventually(
          fn -> seen(ctx.from) == files.robin end,
          "the other agent having its files",
          800
        )
  end

  defp going?(id), do: match?(%{outcome: :going}, Agents.view(id).move)

  # What is there, or nil as it is changed for another.
  defp seen(folder) do
    if File.dir?(folder), do: listing(folder)
  rescue
    _ -> nil
  end

  defp left(id), do: Enum.find(Sources.for_agent(id), &(&1["stage"] != "gone"))
  defp files(who, files), do: Process.put(:files, Map.put(Process.get(:files), who, files))

  # An agent that comes to work in the folder. What it then finds there is its own.
  defp robin_comes(id, ctx) do
    was = seen(ctx.from)

    new = %{
      "folder" => ctx.from,
      "name" => "Robin",
      "machine_id" => ctx.machine.id,
      "account_id" => ctx.a.id
    }

    with nil <- Process.get(:robin), {:ok, robin} <- Agents.create(new) do
      Process.put(:robin, robin.id)
      # A move back that was in the middle of taking the place has it, or not.
      if going?(id) do
        CutProxy.mend(ctx.proxy)
        settled(id)
      end

      LoopyardRunner.Pack.placing(fn -> :ok end)

      if File.dir?(ctx.from) do
        now = listing(ctx.from)
        assert now in [was, Process.get(:files).shop]
        files(:robin, now)
        :came
      else
        Agents.archive(robin.id)
        :nothing_there
      end
    else
      {:error, _} -> :refused
      _ -> :here
    end
  end

  defp there_and_back(:robin, id, ctx), do: robin_comes(id, ctx)

  # Not while the other one's move reads or takes the same folder: both are
  # at work in it then, and whose a file is could not be told.
  defp there_and_back(:robin_writes, id, ctx) do
    here? = Agents.full_folder(Agents.get(id)) == ctx.from

    if Process.get(:files).robin && not (here? and going?(id)) do
      File.write!(Path.join(ctx.from, "robin#{:rand.uniform(3)}"), "#{:rand.uniform(1_000)}")
      files(:robin, listing(ctx.from))
      if here?, do: files(:shop, listing(ctx.from))
      :wrote
    end
  end

  defp there_and_back(:keep, id, _ctx) do
    with %{} = entry <- left(id) do
      case Sources.keep(entry["id"]) do
        :ok -> :kept
        {:error, _} -> :too_late
      end
    end
  end

  defp there_and_back(:remove, id, _ctx) do
    with %{} = entry <- left(id),
         do: if(Sources.remove(entry["id"]) == :ok, do: :asked, else: :refused)
  end

  defp there_and_back(:due, id, _ctx) do
    with %{} = entry <- left(id) do
      Moves.edit(Loopyard.path(["moves", "sources.json"]), [], fn entries ->
        for e <- entries,
            do:
              if(e["id"] == entry["id"],
                do: Map.merge(e, %{"until" => 1, "look_at" => 1}),
                else: e
              )
      end)

      GenServer.cast(Sources, :look)
      :due
    end
  end

  defp there_and_back(:back, id, ctx) do
    agent = Agents.get(id)

    to =
      if agent.machine_id == ctx.second.id,
        do: {ctx.machine.id, ctx.from},
        else: {ctx.second.id, ctx.to}

    {machine, path} = to

    if going?(id) do
      :moving
    else
      plan = Agents.move_plan(id, machine, %{"path" => path})
      # Somebody comes, or it is removed, after it was worked out.
      if :rand.uniform(3) == 1 and machine == ctx.machine.id, do: robin_comes(id, ctx)
      if :rand.uniform(3) == 1, do: there_and_back(:due, id, ctx)

      if plan["ok"] and Agents.move_machine(id, plan) == :ok,
        do: {:began, machine == ctx.machine.id},
        else: :not_ok
    end
  end

  defp there_and_back(:cancel, id, _ctx), do: Agents.move_cancel(id) == :ok

  # Work is done where the agent is, when it is not on its way.
  defp there_and_back(:work, id, _ctx) do
    if going?(id) do
      :moving
    else
      folder = Agents.full_folder(Agents.get(id))

      # Where the two share it, it is the work of both.
      if folder != nil and File.dir?(folder) and not shared?(folder) do
        File.write!(Path.join(folder, "work#{:rand.uniform(3)}"), "#{:rand.uniform(1_000)}")
        files(:shop, listing(folder))
        :worked
      end
    end
  end

  defp there_and_back(:cut, _id, ctx), do: CutProxy.cut(ctx.proxy) && nil
  defp there_and_back(:mend, _id, ctx), do: CutProxy.mend(ctx.proxy) && nil
  defp there_and_back(:server, id, _ctx), do: restart(id) && nil

  defp there_and_back(:started, id, _ctx),
    do: Enum.find([Sources.started(id, Agents.get(id).machine_id)], &(&1 != :ok))

  defp there_and_back(:pause, _id, _ctx), do: Process.sleep(300) && nil

  defp shared?(folder) do
    robin = Process.get(:robin)
    robin != nil and Agents.full_folder(Agents.get(robin)) == folder
  end

  describe "how long it takes until the agent is at work again" do
    setup ctx do
      for d <- 1..40 do
        dir = Path.join(ctx.from, "d#{d}")
        File.mkdir_p!(dir)

        for n <- 1..100,
            do: File.write!(Path.join(dir, "f#{n}"), :crypto.strong_rand_bytes(2_000), [:raw])
      end

      agent = working(ctx)
      %{agent: agent, plan: plan(agent, ctx)}
    end

    # From the moment it is given up until it runs where it was.
    defp measured(ctx, what, give_up) do
      from = Loopyard.now()
      give_up.()
      assert Agents.get(ctx.agent.id).machine_id == ctx.machine.id
      said = Loopyard.now() - from

      eventually(
        fn -> phase(ctx.agent.id) in [:ready, :working] end,
        "it running where it was",
        400
      )

      took = Loopyard.now() - from

      if System.get_env("LOOPYARD_TIMES"),
        do: IO.puts("\n#{what}: over after #{said} ms, at work after #{took} ms")

      # A tenth of a second on a computer with nothing else to do.
      assert took < 5_000, "#{what}: #{took} ms"
      put_back(ctx.agent.id, ctx)
    end

    test "cancelled while 4000 files are on their way", ctx do
      assert :ok = Agents.move_machine(ctx.agent.id, ctx.plan, :now)

      eventually(
        fn ->
          match?(%{all: %{"files" => n}} when n > 500, Agents.view(ctx.agent.id).move)
        end,
        "some of it there",
        4_000
      )

      measured(ctx, "cancelled on the way", fn -> Agents.move_cancel(ctx.agent.id) end)
    end

    test "cancelled with all of them in place", ctx do
      assert :ok = Agents.move_machine(ctx.agent.id, ctx.plan, :now)
      at(ctx.agent.id, :starting, 4_000)
      measured(ctx, "cancelled in place", fn -> Agents.move_cancel(ctx.agent.id) end)
    end

    test "cancelled while the new machine is away", ctx do
      CutProxy.cut_after(ctx.proxy, 3_000_000)
      assert :ok = Agents.move_machine(ctx.agent.id, ctx.plan, :now)
      at(ctx.agent.id, :paused, 4_000)
      put = fn -> Agents.move_cancel(ctx.agent.id) end
      # What is there is taken away once it is back, which is not waited for.
      spawn(fn -> Process.sleep(2_500) && CutProxy.mend(ctx.proxy) end)
      measured(ctx, "cancelled while it is away", put)
    end

    test "it does not start there", ctx do
      assert :ok = Agents.move_machine(ctx.agent.id, ctx.plan, :now)
      at(ctx.agent.id, :starting, 4_000)
      proc = Agents.proc_id(Agents.get(ctx.agent.id))

      measured(ctx, "its start failed", fn ->
        Agents.from_runner(ctx.second.id, {:start_failed, proc, "It cannot."})
        eventually(fn -> Agents.get(ctx.agent.id).machine_id == ctx.machine.id end)
      end)
    end

    test "it cannot be put in place", ctx do
      File.mkdir_p!(Path.dirname(ctx.to))
      # Appears once all of it was carried: looked for at the last moment.
      spawn_link(fn ->
        eventually(
          fn ->
            match?(%{all: %{"files" => n}} when n > 3_000, Agents.view(ctx.agent.id).move)
          end,
          "most of it there",
          4_000
        )

        File.write!(ctx.to, "in the way")
      end)

      assert :ok = Agents.move_machine(ctx.agent.id, ctx.plan, :now)
      eventually(fn -> told?(ctx.agent.id, "did not happen") end, "it failing", 4_000)
      eventually(fn -> phase(ctx.agent.id) in [:ready, :working] end, "it running", 400)
      assert File.read!(ctx.to) == "in the way"
      File.rm!(ctx.to)
      # What had arrived is there for the next try, and it is said.
      assert %{"arrived" => n} = Moves.left(ctx.agent.id)
      assert n > 0 and said?(ctx.agent.id, "is kept on #{ctx.second.name} for a day")
      let_go(ctx.agent.id, ctx)
      put_back(ctx.agent.id, ctx)
    end
  end
end
