defmodule Loopyard.MovesCutTest do
  # A move that is cut off (a machine's link drops, or it is cancelled) and
  # made again: two runners in this VM, each linked over TLS through a proxy
  # that cuts it when told. Nothing is left of the first, and the second
  # arrives whole, however soon it comes.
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
    File.write!(Path.join(from, "big"), random(8_000_000))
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

  for side <- [:old, :new] do
    test "the #{side} machine's link drops while it is sending: nothing moved, nothing left, and it can be made again",
         ctx do
      proxy = ctx.proxies[unquote(side)]
      before = listing(ctx.from)
      plan = plan(ctx)
      CutProxy.cut_after(proxy, 4_000_000)
      Moves.start(plan, self())
      assert_receive {:cut, ^proxy}, 10_000
      assert [{:failed, line} | _] = events(plan["id"])
      assert line =~ "The link to #{ctx[unquote(side)].name} ended"
      refute File.exists?(ctx.to)
      assert listing(ctx.from) == before
      CutProxy.mend(proxy)
      eventually(fn -> Moves.owed() == [] end, "nothing owed", 800)
      nothing_left(ctx)
      refute File.exists?(Path.dirname(ctx.to))

      # The same plan again: it goes.
      eventually(fn -> Machines.attached?(ctx[unquote(side)].id) end, "it is back", 800)
      Moves.start(plan, self())
      assert [{:done, _} | _] = events(plan["id"])
      assert listing(ctx.to) == before
      nothing_left(ctx)
    end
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
    nothing_left(ctx)
  end
end
