defmodule Loopyard.RollGateTest do
  # After a deploy a machine is offered this server's runner code only
  # once its turn in the pass has come (`Loopyard.Updates.may_take?/1`):
  # the real gates, at the kernel link (a bundle) and at the machine link
  # (a program), with the real `Loopyard.Updates` rolling by itself. The
  # order, a machine going back and machines that are off are in
  # `updates_test.exs`, over stand-in machines. One runner link per VM, so
  # not async.
  use Loopyard.Case, async: false

  alias Loopyard.{Bundle, FakeKernel, KernelLink, Kernels, Updates}
  alias LoopyardRunner.Upgrade

  setup do
    for {key, value} <- [update_roll: true, update_roll_settle_ms: 0] do
      was = Application.get_env(:loopyard, key)
      Application.put_env(:loopyard, key, value)
      on_exit(fn -> Application.put_env(:loopyard, key, was) end)
    end

    :ok
  end

  # What its runner says with its vitals: nothing there a switch would cut.
  defp idle(ctx), do: Machines.vitals(ctx.machine.id, %{"procs" => []})

  defp pass, do: Updates.view().pass

  describe "a bundle, over the kernel link" do
    setup do
      dir = Path.join(System.tmp_dir!(), "roll-gate-#{System.unique_integer([:positive])}")
      lib = &List.to_string(:code.lib_dir(&1))
      Bundle.cut(lib, dir, name: "after the deploy", apps: [:hpax], start: [])
      Application.put_env(:loopyard, :bundle, dir)

      on_exit(fn ->
        Application.delete_env(:loopyard, :bundle)
        File.rm_rf!(dir)
      end)

      :ok
    end

    test "kept, and served no part, until its turn; then asked to say hello again and offered it",
         ctx do
      hash = Bundle.current().hash
      before = String.duplicate("b", 64)
      # The deploy is noticed: every machine waits for its turn.
      Updates.look()
      refute Updates.may_take?(ctx.machine.id)

      peer = FakeKernel.dial({"127.0.0.1", KernelLink.kernel_port()}, ctx.link[:key])
      on_exit(fn -> Process.alive?(peer) && Tether.stop(peer) end)
      assert FakeKernel.up?(peer)

      # It runs the bundle before, and says hello as it links after the
      # deploy: told to keep it, and no part of the new one is its to have.
      assert {:ok, :keep} = FakeKernel.hello(peer, before, :good)

      assert {:ok, :no_such_part} =
               Tether.call(peer, {:part, hd(Bundle.current().layers).hash, 0})

      eventually(fn -> match?(%{running: ^before}, Kernels.get(ctx.machine.id)) end)

      # It has not said what runs there yet, so nothing is begun.
      Updates.look()
      assert pass() == nil or pass().at == nil
      refute Updates.may_take?(ctx.machine.id)
      refute_received {:kernel, :ask_again}

      # Nothing there would be cut: its turn comes by itself.
      idle(ctx)

      eventually(
        fn -> Updates.look() == :ok and Updates.may_take?(ctx.machine.id) end,
        "its turn"
      )

      assert_receive {:kernel, :ask_again}, 5_000
      assert %{by: :roll, at: at, step: :switching} = pass()
      assert at == ctx.machine.id

      assert {:ok, {:run, offer}} = FakeKernel.hello(peer, before, :good)
      assert offer["hash"] == hash
      assert Keel.stack_id([Keel.Transfer.sha(FakeKernel.fetch(peer, offer))]) == hash

      # It runs it, and its runner is attached: proven, and the roll is done.
      assert {:ok, :keep} = FakeKernel.hello(peer, hash, :good)

      eventually(
        fn -> Updates.look() == :ok and match?(%{state: :done, by: :roll}, pass()) end,
        "the roll being done"
      )

      assert ctx.machine.id in pass().moved
    end
  end

  describe "a program, over the machine link" do
    setup ctx do
      stop_supervised!(LoopyardRunner.Link)
      eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the plain runner going")

      dir = Path.join(System.tmp_dir!(), "roll-gate-link-#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      File.chmod!(dir, 0o700)
      exe = Path.join(dir, "loopyard")
      File.write!(exe, "#!/bin/sh\necho installed\n")
      File.chmod!(exe, 0o755)

      downloads = Loopyard.path("downloads")
      File.mkdir_p!(downloads)
      served = Path.join(downloads, LoopyardRunner.Update.build_name())

      # As a packed program names its build, to the server and when asked.
      script = """
      #!/bin/sh
      id="srv-B"
      [ "$1" = version ] && echo "loopyard 2.0.0 (build srv-B)"
      exit 0
      """

      File.write!(served, script <> :binary.copy("#", 2 * Upgrade.part_bytes()))

      on_exit(fn ->
        File.rm(served)
        File.rm_rf(dir)
      end)

      {:ok, exe: exe}
    end

    test "not offered as it attaches; offered at its turn, and taken", ctx do
      test = self()
      Updates.look()

      link =
        Keyword.merge(ctx.link,
          exe: ctx.exe,
          build: "run-A",
          kept: fn -> true end,
          restart: fn -> send(test, :restarted) end,
          deadline_s: 30,
          name: :rolling
        )

      start_supervised!({LoopyardRunner.Link, link}, id: :rolling)
      eventually(fn -> Machines.attached?(ctx.machine.id) end, "the runner attaching")
      assert Machines.facts(ctx.machine.id)["build"] == "run-A"

      # Behind, and held back: nothing is sent to it.
      Process.sleep(1_500)
      Updates.look()
      refute Updates.may_take?(ctx.machine.id)
      refute File.exists?(Upgrade.partial(ctx.exe))
      refute File.exists?(Upgrade.next(ctx.exe))
      refute_received :restarted
      assert Machines.facts(ctx.machine.id)["update"] == nil

      idle(ctx)

      eventually(
        fn -> Updates.look() == :ok and Updates.may_take?(ctx.machine.id) end,
        "its turn"
      )

      assert_receive :restarted, 60_000
      assert File.exists?(Upgrade.next(ctx.exe))
      assert %{by: :roll, step: :switching} = pass()
    end
  end
end
