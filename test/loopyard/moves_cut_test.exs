defmodule Loopyard.MovesCutTest do
  # A move that is cut off: two runners in this VM, each linked over TLS
  # through a proxy that cuts it when told. It waits and goes on with what is
  # missing; put back after too long, the same move made again does that too;
  # cancelled, nothing is left of it.
  use Loopyard.Case, async: false

  alias Loopyard.{CutProxy, Moves}

  setup ctx do
    tmp =
      LoopyardRunner.Roots.real(
        Path.join(System.tmp_dir!(), "ly-cut-#{System.unique_integer([:positive])}")
      )

    File.mkdir_p!(tmp)
    on_exit(fn -> File.rm_rf(tmp) end)
    {old, old_proxy} = behind_proxy(:old)
    {new, new_proxy} = behind_proxy(:new)

    claude_was = Application.get_env(:loopyard_runner, :claude_dir)
    Application.put_env(:loopyard_runner, :claude_dir, Path.join(tmp, "claude"))

    on_exit(fn ->
      Application.put_env(:loopyard_runner, :claude_dir, claude_was)
    end)

    from = Path.join(tmp, "old/shop")
    File.mkdir_p!(Path.join(from, "lib/deep"))
    for n <- 1..40, do: File.write!(Path.join(from, "lib/deep/f#{n}"), random(200_000))
    File.write!(Path.join(from, "z-big"), random(8_000_000))
    File.ln_s!("lib/deep", Path.join(from, "link"))

    agent = agent(ctx, %{"folder" => from, "name" => "shop", "machine_id" => old.id})
    to = Path.join(tmp, "new/shop")

    Map.merge(ctx, %{
      tmp: tmp,
      from: from,
      to: to,
      agent: agent,
      old: old,
      new: new,
      proxies: %{old: old_proxy, new: new_proxy}
    })
  end

  defp random(n), do: :crypto.strong_rand_bytes(n)

  defp behind_proxy(name) do
    {machine, link} = joined("#{name}-#{System.unique_integer([:positive])}")
    proxy = start_supervised!({CutProxy, link[:link]}, id: {:proxy, name})
    link = Keyword.merge(link, name: :"link_#{name}", link: CutProxy.address(proxy))
    start_supervised!({LoopyardRunner.Link, link}, id: {:link, name})
    eventually(fn -> Machines.attached?(machine.id) end, "#{name} attached")
    on_exit(fn -> Machines.remove(machine.id) end)
    {machine, proxy}
  end

  defp plan(ctx) do
    plan = Agents.move_plan(ctx.agent.id, ctx.new.id, %{"path" => ctx.to})
    assert plan["ok"], inspect(plan["checks"])
    plan
  end

  defp listing(dir) do
    for path <- Path.wildcard(Path.join(dir, "**"), match_dot: true), into: %{} do
      stat = File.lstat!(path, time: :posix)
      bytes = if stat.type == :regular, do: :crypto.hash(:sha256, File.read!(path))
      {Path.relative_to(path, dir), {stat.type, stat.mode, bytes}}
    end
  end

  # Every event of the move until it is over, the last first.
  defp events(id, seen \\ []) do
    receive do
      {:move_event, ^id, {:progress, _} = event} -> events(id, [event | seen])
      {:move_event, ^id, over} -> [over | seen]
    after
      30_000 -> flunk("the move never ended: #{inspect(Enum.take(seen, 3))}")
    end
  end

  defp nothing_left(ctx) do
    eventually(
      fn ->
        LoopyardRunner.Pack.under_way() == 0 and LoopyardRunner.Pack.Away.left() == [] and
          Path.wildcard(Path.join(ctx.tmp, "**/.loopyard-*"), match_dot: true) == []
      end,
      "nothing of it being left",
      400
    )
  end

  # Each part's bytes over the link, as last said of it.
  defp sent(events) do
    for {:progress, %{"unit" => n, "send" => %{"bytes" => bytes}}} <- Enum.reverse(events),
        into: %{},
        do: {n, bytes}
  end

  defp waits(ms) do
    Application.put_env(:loopyard, :move_wait_ms, ms)
    on_exit(fn -> Application.delete_env(:loopyard, :move_wait_ms) end)
  end

  for side <- [:old, :new] do
    test "the #{side} machine's link drops while it is sending: it waits, and goes on with what is missing",
         ctx do
      proxy = ctx.proxies[unquote(side)]
      name = ctx[unquote(side)].name
      before = listing(ctx.from)
      plan = plan(ctx)
      CutProxy.cut_after(proxy, 6_000_000)
      Moves.start(plan, self())
      assert_receive {:cut, ^proxy}, 10_000
      assert_receive {:move_event, _, {:progress, %{"paused" => [^name]}}}, 10_000
      refute File.exists?(ctx.to)
      CutProxy.mend(proxy)
      assert [{:done, _} | seen] = events(plan["id"])
      assert listing(ctx.to) == before
      assert listing(ctx.from) == before
      # 16 MB that does not compress, 6 of them before the cut. What was on
      # its way then is sent twice, and no more than that: a stream's window
      # (4 MB), and what the connections hold.
      assert sent(seen)[1] in 16_000_000..22_000_000
      # Never more there than was read, and never more than all of it.
      for {:progress, %{"whole" => whole, "all" => all}} <- seen do
        assert whole["read"] >= all["bytes"] and whole["files"] >= all["files"]
        assert all["bytes"] <= all["of"]
      end

      assert Moves.left(ctx.agent.id) == nil
      Moves.settle(ctx.new.id, plan["id"])
      nothing_left(ctx)
    end

    test "the #{side} machine stays away: nothing moved, and the same move made again sends only the rest",
         ctx do
      waits(1_500)
      proxy = ctx.proxies[unquote(side)]
      name = ctx[unquote(side)].name
      before = listing(ctx.from)
      plan = plan(ctx)
      assert plan["arrived"] == 0
      CutProxy.cut_after(proxy, 10_000_000)
      Moves.start(plan, self())
      assert [{:failed, line} | _] = events(plan["id"])
      assert line =~ "The link to #{name} ended"
      assert line =~ "It was waited for 1 seconds."
      refute File.exists?(ctx.to)
      assert listing(ctx.from) == before
      assert %{"to" => to} = Moves.left(ctx.agent.id)
      assert to == ctx.new.id

      CutProxy.mend(proxy)
      eventually(fn -> Machines.attached?(ctx[unquote(side)].id) end, "it is back", 800)
      again = plan(ctx)
      assert again["id"] == plan["id"]
      assert again["arrived"] > 3_500_000
      assert Enum.any?(again["checks"], &(&1["text"] =~ "of it there from the last try"))
      Moves.start(again, self())
      assert [{:done, _} | seen] = events(plan["id"])
      assert sent(seen)[1] < 13_500_000
      assert listing(ctx.to) == before
      assert Moves.left(ctx.agent.id) == nil
    end
  end

  test "a machine that is away before anything was sent: how much it will be is said", ctx do
    plan = plan(ctx)
    CutProxy.cut(ctx.proxies.new)
    eventually(fn -> not Machines.attached?(ctx.new.id) end, "it being away", 800)
    Moves.start(plan, self())
    assert_receive {:move_event, _, {:progress, %{"paused" => [_]} = said}}, 10_000

    assert said["all"] == %{
             "bytes" => 0,
             "files" => 0,
             "of" => plan["bytes"],
             "of_files" => plan["files"]
           }

    CutProxy.mend(ctx.proxies.new)
    assert [{:done, _} | _] = events(plan["id"])
  end

  # A stream moves about half its window in each round trip, and the machine
  # that receives has a say in it: with a runner at Tether's own 1 MB these
  # 16 MB take 7 seconds.
  test "a machine far away: the round trip is not what it goes at", ctx do
    plan = plan(ctx)
    CutProxy.far(ctx.proxies.new, 100)
    from = Loopyard.now()
    Moves.start(plan, self())
    assert [{:done, _} | _] = events(plan["id"])
    assert Loopyard.now() - from < 6_000
    assert File.exists?(ctx.to)
  end

  test "it drops every time at the same place: that does not go on for ever", ctx do
    waits(3_000)
    proxy = ctx.proxies.new
    File.write!(Path.join(ctx.from, "a-first"), random(7_000_000))
    plan = plan(ctx)
    test = self()

    # Back at once each time, and cut again before one more file is through.
    spawn_link(fn ->
      for n <- [9_000_000 | List.duplicate(400_000, 50)] do
        CutProxy.cut_after(proxy, n)
        receive do: ({:cut, ^proxy} -> :ok)
        send(test, :cut_again)
        CutProxy.mend(proxy)
      end
    end)

    Moves.start(plan, self())
    assert [{:failed, _} | _] = events(plan["id"])
    assert_received :cut_again
    refute File.exists?(ctx.to)
  end

  test "what is said of a move that left something there", ctx do
    plan = plan(ctx)
    Moves.leave(plan, 0)
    assert Moves.kept_line(ctx.agent.id, "there") == ""
    Moves.leave(plan, 4_000)
    assert Moves.kept_line(ctx.agent.id, "there") =~ "kept on there for a day"
  end

  test "cancelled while it waits: nothing is left, and the machine that was away is told when it is back",
       ctx do
    plan = plan(ctx)
    CutProxy.cut_after(ctx.proxies.new, 8_000_000)
    pid = Moves.start(plan, self())
    assert_receive {:move_event, _, {:progress, %{"paused" => [_]}}}, 10_000
    send(pid, {:cancel, plan["id"]})
    assert [{:failed, "Cancelled."} | _] = events(plan["id"])
    assert Moves.left(ctx.agent.id) == nil
    assert Moves.owed() == [[ctx.new.id, plan["id"]]]
    CutProxy.mend(ctx.proxies.new)
    eventually(fn -> Moves.owed() == [] end, "nothing owed", 800)
    nothing_left(ctx)
    refute File.exists?(Path.dirname(ctx.to))
  end

  test "to another machine instead: what the first try left is taken away", ctx do
    waits(1_000)
    plan = plan(ctx)
    CutProxy.cut_after(ctx.proxies.new, 8_000_000)
    Moves.start(plan, self())
    assert [{:failed, _} | _] = events(plan["id"])
    CutProxy.mend(ctx.proxies.new)
    eventually(fn -> Machines.attached?(ctx.new.id) end, "it is back", 800)
    # To this machine, as far as the mothership is concerned another one.
    there = Path.join(ctx.tmp, "other/shop")
    other = Agents.move_plan(ctx.agent.id, ctx.machine.id, %{"path" => there})
    assert other["ok"] and other["id"] != plan["id"]
    Moves.start(other, self())
    assert [{:done, _} | _] = events(other["id"])
    assert listing(there) == listing(ctx.from)
    eventually(fn -> Moves.owed() == [] end, "nothing owed", 800)
    Moves.settle(ctx.machine.id, other["id"])
    nothing_left(ctx)
  end

  test "cancelled while it is written there, and the same move made at once again: it arrives whole",
       ctx do
    plan = plan(ctx)

    for _ <- 1..3 do
      pid = Moves.start(plan, self())

      assert_receive {:move_event, _, {:progress, %{"unpack" => %{"files" => n}}}} when n > 0,
                     10_000

      send(pid, {:cancel, plan["id"]})
      assert [{:failed, "Cancelled."} | _] = events(plan["id"])
    end

    Moves.start(plan, self())
    assert [{:done, _} | _] = events(plan["id"])
    eventually(fn -> Moves.owed() == [] end, "nothing owed")
    # Nothing that was still to be taken away took this one's.
    Process.sleep(500)
    assert listing(ctx.to) == listing(ctx.from)
    Moves.settle(ctx.new.id, plan["id"])
    nothing_left(ctx)
  end

  test "how fast it goes is how fast what has arrived goes up", ctx do
    # Half of it is deflated to nothing, so that what is sent is not what arrives.
    from = Path.join(ctx.tmp, "old/half")
    File.mkdir_p!(from)
    zeros = :binary.copy(<<0>>, 100_000)
    for n <- 1..200, do: File.write!(Path.join(from, "f#{n}"), random(100_000) <> zeros)
    agent = agent(ctx, %{"folder" => from, "name" => "half", "machine_id" => ctx.old.id})
    plan = Agents.move_plan(agent.id, ctx.new.id, %{"path" => Path.join(ctx.tmp, "new/half")})
    assert plan["ok"], inspect(plan["checks"] || plan["problem"])
    CutProxy.pace(ctx.proxies.new, 2_000_000)
    Moves.start(plan, self())
    said = heard_all(plan["id"], [])

    # As one who counts along: over the last eight seconds.
    checked =
      for {at, bytes, rate} <- said,
          bytes < plan["bytes"],
          {then, was, _} = Enum.find(Enum.reverse(said), fn {t, _, _} -> t >= at - 8_000 end),
          at - then > 6_500 do
        assert_in_delta rate, (bytes - was) * 1000 / (at - then), 900_000
        rate
      end

    assert length(checked) > 5
    assert_in_delta Enum.sum(checked) / length(checked), 4_000_000, 900_000
  end

  # The last first.
  defp heard_all(id, said) do
    receive do
      {:move_event, ^id, {:progress, %{"all" => all} = p}} ->
        rate = p["rate"] || p["send"]["rate"]
        heard_all(id, [{System.monotonic_time(:millisecond), all["bytes"], rate} | said])

      {:move_event, ^id, over} ->
        assert {:done, _} = over
        said
    after
      30_000 -> flunk("it never ended #{inspect(Process.info(self(), :messages), limit: 40)}")
    end
  end
end
