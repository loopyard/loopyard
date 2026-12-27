defmodule Loopyard.MachineUpgradeTest do
  # A machine taking this server's build over the machine link: the real
  # runner link (`LoopyardRunner.Link`) dialling the test server's real
  # listener over TLS, each end held to its key. The server's program for
  # the machine is a stand-in kept in its downloads (`Loopyard.Builds`);
  # the runner's installed program is a file in a folder of the test's
  # own. Stopping to switch is a message to the test (`restart:`), and
  # launchd is "kept" by a function: nothing here stops this VM or touches
  # launchd. One runner link per VM, so not async.
  use Loopyard.Case, async: false

  alias Loopyard.{Builds, RunnerLink}
  alias LoopyardRunner.Upgrade

  @part Upgrade.part_bytes()

  setup ctx do
    # The runner the case started says no build: it is left out of this.
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the plain runner going")

    dir = Path.join(System.tmp_dir!(), "upgrade-link-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    exe = Path.join(dir, "loopyard")
    File.write!(exe, "#!/bin/sh\necho installed\n")
    File.chmod!(exe, 0o755)

    downloads = Loopyard.path("downloads")
    File.mkdir_p!(downloads)
    served = Path.join(downloads, LoopyardRunner.Update.build_name())

    on_exit(fn ->
      File.rm(served)
      File.rm_rf(dir)
    end)

    {:ok, exe: exe, served: served}
  end

  # The server's program: a script that says it is `build` when asked,
  # padded out to `size` bytes.
  defp serve(ctx, build, size) do
    script = """
    #!/bin/sh
    id="#{build}"
    [ "$1" = version ] && echo "loopyard 2.0.0 (build #{build})"
    exit 0
    """

    bytes = script <> "#" <> :binary.copy("#", size - byte_size(script) - 1)
    File.write!(ctx.served, bytes)
    bytes
  end

  defp runner(ctx, opts \\ []) do
    test = self()

    link =
      ctx.link
      |> Keyword.merge(
        exe: ctx.exe,
        build: "run-A",
        kept: fn -> true end,
        restart: fn -> send(test, :restarted) end,
        deadline_s: 30,
        name: :upgrading
      )
      |> Keyword.merge(opts)

    pid = start_supervised!({LoopyardRunner.Link, link}, id: :upgrading)
    eventually(fn -> Machines.attached?(ctx.machine.id) end, "the runner attaching")
    pid
  end

  defp update(ctx), do: Machines.facts(ctx.machine.id)["update"]

  test "a machine on another build takes the server's over the link, and switches when idle",
       ctx do
    bytes = serve(ctx, "srv-B", 5 * @part + 321)
    runner(ctx)

    assert Machines.facts(ctx.machine.id)["build"] == "run-A"
    assert Machines.facts(ctx.machine.id)["program"] == LoopyardRunner.Update.build_name()

    assert_receive :restarted, 60_000
    assert File.read!(Upgrade.next(ctx.exe)) == bytes

    assert %{"from" => "run-A", "to" => "srv-B", "deadline" => "30", "sha" => sha} =
             Upgrade.record(Upgrade.trial(ctx.exe))

    assert sha == Builds.offer(LoopyardRunner.Update.build_name()).sha
    eventually(fn -> match?(%{"state" => "switching"}, update(ctx)) end, "the page told")
    # The program in place is the one that runs until the new one proves itself.
    assert File.read!(ctx.exe) == "#!/bin/sh\necho installed\n"
  end

  test "a runner on the server's build is offered nothing", ctx do
    serve(ctx, "run-A", 2 * @part)
    runner(ctx)
    Process.sleep(1_500)
    refute File.exists?(Upgrade.partial(ctx.exe))
    refute File.exists?(Upgrade.next(ctx.exe))
    refute_received :restarted
  end

  describe "while agents run" do
    setup do
      cwd = System.tmp_dir!()
      # Its own name (one that ended lingers until its end is taken), as
      # an install is named: the server stops a process it does not know
      # when the runner attaches, but leaves installs alone. What it says
      # goes nowhere.
      hold = "install-upgrade-hold-#{System.unique_integer([:positive])}"

      # Started as a system with no keeper starts it (Windows): a port,
      # which a switch would end, so the switch waits for it.
      Application.put_env(:loopyard_runner, :system, LoopyardRunner.Systems.None)

      LoopyardRunner.Procs.start(
        hold,
        %{cmd: "/bin/sleep", args: ["120"], cwd: cwd, env: %{}},
        sink: fn _ -> :ok end
      )

      Application.delete_env(:loopyard_runner, :system)
      refute LoopyardRunner.Proc.kept?(hold)

      on_exit(fn -> LoopyardRunner.Proc.stop(hold) end)
      eventually(fn -> LoopyardRunner.Procs.running() >= 1 end, "the process running")
      {:ok, hold: hold}
    end

    test "it waits, and says for how many; it switches once they end", ctx do
      serve(ctx, "srv-B", 3 * @part)
      runner(ctx)

      eventually(
        fn -> match?(%{"state" => "waiting", "agents" => 1}, update(ctx)) end,
        "the machine waiting",
        2_400
      )

      refute_received :restarted
      LoopyardRunner.Proc.stop(ctx.hold)
      assert_receive :restarted, 30_000
    end

    test "Update now switches at once, stopping them", ctx do
      serve(ctx, "srv-B", 3 * @part)
      runner(ctx)

      eventually(
        fn -> match?(%{"state" => "waiting"}, update(ctx)) end,
        "the machine waiting",
        2_400
      )

      assert :ok = Machines.offer_build(ctx.machine.id, :now)
      assert_receive :restarted, 30_000
      assert length(LoopyardRunner.Procs.rows()) >= 1
    end
  end

  test "agents a keeper holds do not hold a switch back: it goes at once, saying they run on",
       ctx do
    hold = "install-upgrade-kept-#{System.unique_integer([:positive])}"

    LoopyardRunner.Procs.start(
      hold,
      %{cmd: "/bin/sleep", args: ["120"], cwd: System.tmp_dir!(), env: %{}},
      sink: fn _ -> :ok end
    )

    on_exit(fn -> LoopyardRunner.Proc.stop(hold) end)
    assert LoopyardRunner.Proc.kept?(hold)
    assert LoopyardRunner.Procs.waits_for() == 0

    serve(ctx, "srv-B", 3 * @part)
    runner(ctx)
    assert_receive :restarted, 60_000

    eventually(
      fn -> match?(%{"state" => "switching", "kept" => n} when n >= 1, update(ctx)) end,
      "the page told how many run on"
    )

    assert LoopyardRunner.Proc.kept?(hold)
  end

  test "a build refused here is said and not taken, until Try again", ctx do
    bytes = serve(ctx, "srv-B", 2 * @part)
    sha = :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

    File.write!(
      Upgrade.refused(ctx.exe),
      "from=run-A\nto=srv-B\nsha=#{sha}\nclaim=1.1\nreason=it stopped before the server acknowledged it\n"
    )

    runner(ctx)

    eventually(
      fn -> match?(%{"state" => "failed", "went_back" => true}, update(ctx)) end,
      "the refusal said"
    )

    Process.sleep(1_500)
    refute File.exists?(Upgrade.partial(ctx.exe))
    refute_received :restarted

    assert :ok = Machines.offer_build(ctx.machine.id, :retry)
    assert_receive :restarted, 60_000
    refute File.exists?(Upgrade.refused(ctx.exe))
  end

  test "a different build than the one refused is taken", ctx do
    File.write!(
      Upgrade.refused(ctx.exe),
      "from=run-A\nto=srv-old\nsha=#{String.duplicate("a", 64)}\nreason=no\n"
    )

    serve(ctx, "srv-B", 2 * @part)
    runner(ctx)
    assert_receive :restarted, 60_000
    refute File.exists?(Upgrade.refused(ctx.exe))
  end

  test "acknowledged, the new build is on trial until it has stayed up for a while", ctx do
    Application.put_env(:loopyard_runner, :settle_ms, 2_000)
    on_exit(fn -> Application.put_env(:loopyard_runner, :settle_ms, 0) end)
    File.write!(Upgrade.next(ctx.exe), "the new program")
    File.write!(Upgrade.trying(ctx.exe), "from=run-A\nto=srv-B\nclaim=1.1\n")
    serve(ctx, "srv-B", 2 * @part)

    runner(ctx, build: "srv-B")
    Process.sleep(1_000)
    # Ended here, the launcher would find its trial and go back.
    assert File.exists?(Upgrade.trying(ctx.exe))
    eventually(fn -> File.read!(ctx.exe) == "the new program" end, "the switch")
  end

  test "the new build on trial is acknowledged when it attaches, and becomes the program",
       ctx do
    File.write!(Upgrade.next(ctx.exe), "the new program")
    File.write!(Upgrade.trying(ctx.exe), "from=run-A\nto=srv-B\nclaim=1.1\n")
    serve(ctx, "srv-B", 2 * @part)

    runner(ctx, build: "srv-B")

    eventually(fn -> File.read!(ctx.exe) == "the new program" end, "the switch")
    assert File.read!(Upgrade.previous(ctx.exe)) == "#!/bin/sh\necho installed\n"
    refute File.exists?(Upgrade.trying(ctx.exe))
    eventually(fn -> update(ctx) == %{} end, "the page told it is done")
  end

  test "a transfer cut on the wire resumes, and the program arrives whole", ctx do
    bytes = serve(ctx, "srv-B", 24 * 1_048_576)
    {:ok, door} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, door_port} = :inet.port(door)
    {_host, port} = ctx.link[:link]
    cuts = :counters.new(1, [])
    spawn_link(fn -> cutting(door, port, cuts) end)

    runner(ctx, link: {"127.0.0.1", door_port})

    assert_receive :restarted, 120_000
    assert :counters.get(cuts, 1) == 1

    assert Upgrade.hash(Upgrade.next(ctx.exe)) ==
             :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
  end

  # A door in front of the machine link that cuts its first connection once
  # 2 MB have come down it, and carries the rest whole.
  defp cutting(door, port, cuts) do
    with {:ok, near} <- :gen_tcp.accept(door) do
      {:ok, far} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])
      cut? = :counters.get(cuts, 1) == 0
      if cut?, do: :counters.add(cuts, 1, 1)
      up = spawn(fn -> pipe(near, far, :infinity) end)
      down = spawn(fn -> pipe(far, near, if(cut?, do: 2 * 1_048_576, else: :infinity)) end)
      :ok = :gen_tcp.controlling_process(near, up)
      :ok = :gen_tcp.controlling_process(far, down)
      cutting(door, port, cuts)
    end
  end

  defp pipe(from, to, left) do
    case :gen_tcp.recv(from, 0) do
      {:ok, data} ->
        :gen_tcp.send(to, data)
        left = if left == :infinity, do: left, else: left - byte_size(data)

        if left != :infinity and left <= 0 do
          :gen_tcp.close(from)
          :gen_tcp.close(to)
        else
          pipe(from, to, left)
        end

      _ ->
        :gen_tcp.close(to)
    end
  end

  describe "what the server sends" do
    defmodule Probe do
      @behaviour Tether.Handler
      @impl true
      def handle_cast(message, peer), do: send(peer.assigns.test, {:said, message})
    end

    defp probe(ctx, facts) do
      {:ok, client} =
        Tether.connect(
          transport: :tls,
          host: "127.0.0.1",
          port: RunnerLink.link_port(),
          anyone: true,
          socket: [certs_keys: LoopyardRunner.MachineKey.certs_keys(ctx.link[:key])],
          protocol: Loopyard.Wire.Shapes.protocol(),
          versions: Loopyard.Wire.Shapes.versions(),
          handler: Probe,
          hello: %{machine: ctx.machine.name, run: "probe"},
          assigns: %{test: self()},
          max_frame_bytes: Loopyard.Wire.Shapes.max_frame_bytes()
        )

      eventually(fn -> match?({:ok, %{status: :up}}, Tether.info(client)) end, "the link up")
      :ok = Tether.cast(client, {:hello, ctx.machine.name, Loopyard.Wire.version(), [], facts})
      on_exit(fn -> Tether.stop(client) end)
      client
    end

    test "a runner from before builds (no build in its hello) is sent nothing new", ctx do
      serve(ctx, "srv-B", 2 * @part)
      probe(ctx, %{"os" => "unix/darwin"})
      assert_receive {:said, {:relay_at, _}}, 5_000
      refute_receive {:said, {:run_build, _, _, _, _}}, 1_500
      refute_received {:said, {:build_good, _}}
    end

    test "a runner on another build is offered the server's, by size and hash", ctx do
      bytes = serve(ctx, "srv-B", 2 * @part + 5)
      program = LoopyardRunner.Update.build_name()
      probe(ctx, %{"build" => "run-A", "program" => program})
      sha = :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
      size = byte_size(bytes)
      assert_receive {:said, {:run_build, "srv-B", ^sha, ^size, :idle}}, 10_000
    end

    # A kernel carries Tether, so one on a Tether before streams (revision
    # 5) is another kernel build: its program is replaced, never only its
    # bundle, and until it is its ports say it needs its update
    # (`Loopyard.PortStreamsTest`).
    test "a runner on a kernel with a Tether before streams is offered the program", ctx do
      bytes = serve(ctx, "srv-B", 2 * @part + 5)
      program = LoopyardRunner.Update.build_name()
      own = LoopyardKernel.about()

      facts = %{
        "build" => "run-A",
        "program" => program,
        "kernel" => %{
          "build" => "0123456789abcdef",
          "otp" => own["otp"],
          "erts" => own["erts"],
          "elixir" => own["elixir"],
          "bundle" => String.duplicate("a", 64)
        }
      }

      assert Machines.program_differs?(facts)
      # The machine link as a Tether before streams speaks it: revision 5.
      registrar = Tether.Listener.name(RunnerLink.network(), :registrar)
      :sys.replace_state(registrar, &put_in(&1.peer.revisions, [5]))
      on_exit(fn -> :sys.replace_state(registrar, &put_in(&1.peer.revisions, nil)) end)
      client = probe(ctx, facts)
      assert {:ok, %{revision: 5}} = Tether.info(client)
      sha = :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
      size = byte_size(bytes)
      assert_receive {:said, {:run_build, "srv-B", ^sha, ^size, :idle}}, 10_000
      refute RunnerLink.streams?(RunnerLink.peer(Machines.runner(ctx.machine.id)))

      # One on this server's own kernel is never offered the program: its
      # runner comes as a bundle over the kernel link.
      refute Machines.program_differs?(put_in(facts, ["kernel", "build"], own["build"]))
    end

    test "a runner on trial is told its build is good", ctx do
      serve(ctx, "srv-B", 2 * @part)
      program = LoopyardRunner.Update.build_name()

      probe(ctx, %{
        "build" => "srv-B",
        "program" => program,
        "update" => %{"state" => "trying", "build" => "srv-B"}
      })

      assert_receive {:said, {:build_good, "srv-B"}}, 10_000
      refute_receive {:said, {:run_build, _, _, _, _}}, 1_000
    end
  end
end
