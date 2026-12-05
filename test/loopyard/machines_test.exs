defmodule Loopyard.MachinesTest do
  # The real runner link to the test endpoint, so not async. The runner's
  # roots are application config, set and cleared by the tests that need them.
  use Loopyard.Case, async: false

  setup do
    on_exit(fn -> Application.delete_env(:loopyard_runner, :roots) end)
    dir = Path.join(System.tmp_dir!(), "machines-roots-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "allowed"))
    File.mkdir_p!(Path.join(dir, "outside"))
    on_exit(fn -> File.rm_rf(dir) end)
    {:ok, roots} = LoopyardRunner.Roots.parse([Path.join(dir, "allowed")])
    {:ok, dir: LoopyardRunner.Roots.real(dir), roots: roots}
  end

  defp reattach(ctx) do
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the runner leaving")
    start_supervised!({LoopyardRunner.Link, ctx.link})
    eventually(fn -> Machines.attached?(ctx.machine.id) end, "the runner attaching")
    # It says its folders a moment after it attaches; on a busy machine that
    # moment is long enough to be caught between the two.
    said = Application.get_env(:loopyard_runner, :roots)
    eventually(fn -> Machines.roots(ctx.machine.id) == said end, "the runner's folders arriving")
  end

  test "a runner says its folders when it attaches and the machine keeps them", ctx do
    # The test runner was started without roots, as an older runner would be.
    assert Machines.roots(ctx.machine.id) == nil

    Application.put_env(:loopyard_runner, :roots, ctx.roots)
    reattach(ctx)
    assert Machines.roots(ctx.machine.id) == ctx.roots
    assert Machines.get(ctx.machine.id).home == System.user_home()

    # Kept while the runner is away.
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the runner leaving")
    assert Machines.roots(ctx.machine.id) == ctx.roots

    # A runner that does not say them leaves them unknown again.
    Application.delete_env(:loopyard_runner, :roots)
    start_supervised!({LoopyardRunner.Link, ctx.link})
    eventually(fn -> Machines.attached?(ctx.machine.id) end, "the runner attaching")
    eventually(fn -> Machines.roots(ctx.machine.id) == nil end, "the folders being unknown again")
    assert Machines.roots("no-such-machine") == nil
  end

  test "an agent cannot be made outside the machine's folders, and can anywhere when they are unknown",
       ctx do
    attrs = %{"machine_id" => ctx.machine.id, "account_id" => ctx.a.id}
    outside = Path.join(ctx.dir, "outside")

    assert {:ok, agent} = Agents.create(Map.put(attrs, "folder", outside))
    Agents.archive(agent.id)

    Application.put_env(:loopyard_runner, :roots, ctx.roots)
    reattach(ctx)

    assert {:error, text} = Agents.create(Map.put(attrs, "folder", outside))
    assert text =~ "outside the folders agents may use on #{ctx.machine.name}"
    assert text =~ hd(ctx.roots)

    assert {:error, _} =
             Agents.create(Map.put(attrs, "folder", Path.join(ctx.dir, "allowed/../outside")))

    assert {:error, _} = Agents.create(Map.put(attrs, "folder", "relative"))

    assert {:ok, agent} =
             Agents.create(Map.put(attrs, "folder", Path.join(hd(ctx.roots), "new-project")))

    Agents.archive(agent.id)
  end

  test "the runner refuses to start a process outside its folders, and says why", ctx do
    # The server does not know the roots (the link said none), so only the
    # runner stands in the way.
    agent = agent(ctx, %{"folder" => Path.join(ctx.dir, "outside")})
    Application.put_env(:loopyard_runner, :roots, ctx.roots)

    :ok = Agents.send_message(agent.id, "hello")

    note =
      eventually(
        fn -> Enum.find(items(agent.id, :note), &(&1.text =~ "Could not start")) end,
        "the refusal"
      )

    assert note.text =~ "is outside the folders this runner may start agents in"
    assert note.text =~ hd(ctx.roots)
    assert said(agent.id) == []
  end
end
