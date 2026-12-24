defmodule LoopyardRunner.ProcTest do
  # Real OS processes; not async so the process-table assertions are stable.
  use ExUnit.Case, async: false

  alias LoopyardRunner.{OS, Proc, Procs}

  setup do
    # Short: a keeper's socket is in it (`LoopyardRunner.Keeper.dir/1`).
    dir = Path.join("/tmp", "lyrt-#{System.unique_integer([:positive])}")

    File.mkdir_p!(dir)

    on_exit(fn ->
      LoopyardRunner.Procs.end_all(state_dir: Path.join(dir, "state"))
      remove(dir, 40)
    end)

    {:ok, dir: dir}
  end

  # A process that is being stopped as the test ends may still be writing here.
  defp remove(dir, tries) do
    case File.rm_rf(dir) do
      {:error, _reason, _file} when tries > 0 ->
        Process.sleep(50)
        remove(dir, tries - 1)

      _ ->
        :ok
    end
  end

  defp start(ctx, cmd, args, opts \\ []) do
    id = "t#{System.unique_integer([:positive])}"
    test = self()

    spec = %{
      cmd: cmd,
      args: args,
      cwd: Keyword.get(opts, :cwd, ctx.dir),
      env: Keyword.get(opts, :env, %{})
    }

    reply =
      Procs.start(id, spec,
        sink: &send(test, &1),
        state_dir: Path.join(ctx.dir, "state"),
        tree_watch: Keyword.get(opts, :tree_watch, LoopyardRunner.TreeWatch),
        tree_ms: Keyword.get(opts, :tree_ms, 3_000)
      )

    on_exit(fn -> Proc.stop(id) end)
    {id, reply}
  end

  defp lines(id, acc \\ []) do
    receive do
      {:output, ^id, _seq, line} -> lines(id, [line | acc])
      {:exited, ^id, _seq, _status, _tail} -> Enum.reverse(acc)
    after
      5_000 -> flunk("the process did not exit; got #{inspect(Enum.reverse(acc))}")
    end
  end

  defp gone?(pid) do
    Enum.any?(1..40, fn _ ->
      OS.alive([pid]) == [] or (Process.sleep(50) && false)
    end)
  end

  test "checks for an expected tool helper after startup and ignores stale timers", ctx do
    {id, {:started, _, _}} = start(ctx, "/bin/cat", [], env: %{"LOOPYARD_EXPECT_TOOLS" => "1"})
    [{pid, _}] = Registry.lookup(LoopyardRunner.Registry, id)
    assert :sys.get_state(pid).tools == :expected
    Proc.input(id, 1, "hello")
    assert_receive {:output, ^id, 1, "hello"}, 2_000
    timer = :sys.get_state(pid).tools
    assert is_reference(timer)
    send(pid, {:tools_lost, timer})
    assert Proc.vitals(pid)["tools_connected"] == false
    assert Proc.watch_tools(id) == :watch_tools
    send(pid, {:tools_lost, timer})
    assert Proc.vitals(pid)["tools_connected"] == true
  end

  test "blocked tree sampling cannot block ownership checks or input, and a failed sample never retires an agent",
       ctx do
    owner = self()

    sample = fn ->
      send(owner, {:sampling, self()})

      receive do
        :release -> :unavailable
      after
        5_000 -> :unavailable
      end
    end

    sampler =
      start_supervised!({LoopyardRunner.TreeWatch, name: :stalled_sampler, sample: sample})

    {id, {:started, _, root}} = start(ctx, "/bin/cat", [], tree_ms: 60_000, tree_watch: sampler)
    [{pid, _}] = Registry.lookup(LoopyardRunner.Registry, id)
    send(pid, :watch)
    assert_receive {:sampling, ^sampler}, 2_000
    assert Proc.os_pid(id) == root
    assert Proc.watch_tools(id) == :watch_tools
    Proc.input(id, 1, "still running")
    assert_receive {:output, ^id, 1, "still running"}, 2_000
    old = :sys.get_state(pid).sample
    send(sampler, :release)
    :sys.get_state(sampler)
    send(pid, {:tree, old, :gone})
    assert :sys.get_state(pid).orphan_looks == 0
    assert Proc.os_pid(id) == root
  end

  test "a busy owner cannot block identity checks, and an exited port is never reused", ctx do
    {id, {:started, _, root}} = start(ctx, "/bin/cat", [])
    [{pid, held}] = Registry.lookup(LoopyardRunner.Registry, id)
    assert is_port(held) or held == {:kept, root}
    :ok = :sys.suspend(pid)

    try do
      assert Proc.os_pid(id) == root
      assert LoopyardRunner.Ports.owns?(id, root)
      refute LoopyardRunner.Ports.owns?(id, 1)
    after
      :ok = :sys.resume(pid)
    end

    Proc.stop(id)
    assert_receive {:exited, ^id, _, _, _}, 10_000
    assert Proc.os_pid(id) == nil
    refute LoopyardRunner.Ports.owns?(id, root)
  end

  test "periodic checks share one listing, including previously seen children" do
    owner = self()

    sample = fn ->
      send(owner, :listed)
      {MapSet.new([3, 4, 5, 6, 8]), %{3 => [4], 4 => [5]}}
    end

    sampler = start_supervised!({LoopyardRunner.TreeWatch, name: :batch_sampler, sample: sample})

    for root <- [3, 8] do
      spawn(fn ->
        LoopyardRunner.TreeWatch.check(sampler, root, [6, 7], root)

        receive do
          m -> send(owner, m)
        after
          2_000 -> :ok
        end
      end)
    end

    assert_receive :listed, 2_000
    assert_receive {:tree, 3, {:running, [5, 4, 6]}}, 2_000
    assert_receive {:tree, 8, {:running, [6]}}, 2_000
    refute_received :listed
  end

  test "one exit snapshot keeps reparented children, discards gone pids and skips unrelated work" do
    # The root exited before the last sample. 14 was seen earlier, before
    # it was reparented. 19 belongs to another agent.
    snapshot = {MapSet.new([1, 12, 13, 14, 19]), %{1 => [14, 19], 11 => [12], 12 => [13]}}
    assert OS.remaining(snapshot, 11, [12, 14, 15]) == [13, 12, 14]
    assert OS.remaining(:unavailable, 11, [14]) == []
    assert OS.remaining(snapshot, 1, [14]) == []
    assert OS.branch(snapshot, 11, [14]) == :gone
  end

  test "carries input in and numbered lines out", ctx do
    {id, {:started, id, os_pid}} = start(ctx, "/bin/cat", [])
    assert os_pid > 1

    Proc.input(id, 1, "one")
    assert_receive {:taken, ^id, 1}, 2_000
    assert_receive {:output, ^id, 1, "one"}, 2_000
    Proc.input(id, 2, "two")
    assert_receive {:taken, ^id, 2}, 2_000
    assert_receive {:output, ^id, 2, "two"}, 2_000

    assert {id, 2, os_pid} in Procs.rows()
  end

  test "a line of input is written once however often it is sent, and never out of order",
       ctx do
    {id, {:started, _, _}} = start(ctx, "/bin/cat", [])

    Proc.input(id, 1, "one")
    assert_receive {:taken, ^id, 1}, 2_000
    assert_receive {:output, ^id, 1, "one"}, 2_000

    # Sent again because the word that it was written never arrived.
    Proc.input(id, 1, "one")
    assert_receive {:taken, ^id, 1}, 2_000

    # Ahead of a line that has not come: held back, and the count says so.
    Proc.input(id, 3, "three")
    assert_receive {:taken, ^id, 1}, 2_000
    refute_receive {:output, ^id, _, _}, 200

    Proc.input(id, 2, "two")
    Proc.input(id, 3, "three")
    assert_receive {:taken, ^id, 3}, 2_000
    assert_receive {:output, ^id, 2, "two"}, 2_000
    assert_receive {:output, ^id, 3, "three"}, 2_000
    refute_receive {:output, ^id, _, _}, 200
  end

  test "keeps output until acknowledged and sends it again on resume", ctx do
    {id, {:started, _, _}} = start(ctx, "/bin/cat", [])
    for {line, n} <- Enum.with_index(~w(a b c), 1), do: Proc.input(id, n, line)

    for {line, seq} <- Enum.with_index(~w(a b c), 1),
        do: assert_receive({:output, ^id, ^seq, ^line}, 2_000)

    Proc.resume(id, 0)

    for {line, seq} <- Enum.with_index(~w(a b c), 1),
        do: assert_receive({:output, ^id, ^seq, ^line}, 2_000)

    Proc.ack(id, 2)
    Proc.resume(id, 2)
    assert_receive {:output, ^id, 3, "c"}, 2_000
    refute_receive {:output, ^id, _, _}, 200
  end

  test "after a new connection nothing it prints goes ahead of what it is asked to say again",
       ctx do
    # The link's side: a new connection lets nothing of a process through
    # until the process itself has begun to say it again.
    alias LoopyardRunner.Link
    new = MapSet.new()
    assert {:keep, ^new} = Link.passes(new, {:output, "p", 7, "live"})
    assert {:keep, ^new} = Link.passes(new, {:exited, "p", 8, 0, ""})
    assert {:send, ^new} = Link.passes(new, {:taken, "p", 1})
    assert {:keep, flowing} = Link.passes(new, {:flowing, "p"})
    assert {:send, _} = Link.passes(flowing, {:output, "p", 2, "again"})
    assert {:keep, _} = Link.passes(flowing, {:output, "q", 1, "another's"})

    # The process's side: it says so before the first line again, and as it
    # starts.
    {id, {:started, _, _}} = start(ctx, "/bin/cat", [])
    assert_receive {:flowing, ^id}
    Proc.input(id, 1, "a")
    assert_receive {:output, ^id, 1, "a"}, 2_000
    Proc.resume(id, 0)
    assert_receive {tag, ^id} when tag == :flowing, 2_000
    assert_receive {:output, ^id, 1, "a"}, 2_000
  end

  test "the exit is the last numbered item, replays like a line, and ends the proc once acknowledged",
       ctx do
    {id, {:started, _, _}} = start(ctx, "/bin/sh", ["-c", "echo hi; exit 3"])
    assert_receive {:output, ^id, 1, "hi"}, 2_000
    assert_receive {:exited, ^id, 2, 3, ""}, 2_000

    Proc.resume(id, 0)
    assert_receive {:output, ^id, 1, "hi"}, 2_000
    assert_receive {:exited, ^id, 2, 3, ""}, 2_000

    # Input to a process that has ended is dropped, not a crash.
    Proc.input(id, 1, "too late")
    refute_receive {:taken, ^id, _}, 200
    assert [{pid, _}] = Registry.lookup(LoopyardRunner.Registry, id)
    ref = Process.monitor(pid)

    Proc.ack(id, 2)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}, 2_000
    assert :gone == Proc.input(id, 1, "nobody home")
  end

  test "stderr never mixes into the stream; its tail rides with the exit", ctx do
    {id, {:started, _, _}} = start(ctx, "/bin/sh", ["-c", "echo out; echo oops >&2; exit 1"])
    assert_receive {:output, ^id, 1, "out"}, 2_000
    assert_receive {:exited, ^id, 2, 1, tail}, 2_000
    assert tail =~ "oops"
  end

  test "a coding agent's version is said first in its stderr, so an early end still names it",
       ctx do
    own = Application.get_env(:loopyard_runner, :claude_versions_dir)
    File.mkdir_p!(own)
    build = Path.join(own, "2.1.401")
    File.write!(build, "#!/bin/sh\necho broken >&2\nexit 3\n")
    File.chmod!(build, 0o755)
    on_exit(fn -> File.rm(build) end)

    {id, {:started, _, _}} = start(ctx, build, [])
    assert_receive {:exited, ^id, _seq, 3, tail}, 3_000
    assert tail =~ ~r/\ARunning claude 2.1.401.\nbroken/
  end

  test "starts from a clean environment plus what the mothership gave", ctx do
    System.put_env("ANTHROPIC_API_KEY", "leaked-from-the-machine")
    System.put_env("LOOPYARD_RUNNER_TOKEN", "the-join-token")

    on_exit(fn ->
      System.delete_env("ANTHROPIC_API_KEY")
      System.delete_env("LOOPYARD_RUNNER_TOKEN")
    end)

    {id, {:started, _, _}} =
      start(ctx, "/usr/bin/env", [], env: %{"CLAUDE_CODE_OAUTH_TOKEN" => "given"})

    env = lines(id)

    assert "CLAUDE_CODE_OAUTH_TOKEN=given" in env
    assert Enum.any?(env, &String.starts_with?(&1, "HOME="))
    assert Enum.any?(env, &String.starts_with?(&1, "PATH="))
    refute Enum.any?(env, &String.starts_with?(&1, "ANTHROPIC_API_KEY="))
    refute Enum.any?(env, &String.starts_with?(&1, "LOOPYARD_RUNNER_TOKEN="))
  end

  test "runs in the folder it was given", ctx do
    {id, {:started, _, _}} = start(ctx, "/bin/pwd", [])
    assert [dir] = lines(id)
    assert Path.basename(dir) == Path.basename(ctx.dir)
  end

  test "a line of several megabytes arrives whole", ctx do
    {id, {:started, _, _}} =
      start(ctx, "/bin/sh", ["-c", ~s(head -c 3000000 /dev/zero | tr '\\0' x; echo; echo after)])

    assert [big, "after"] = lines(id)
    assert byte_size(big) == 3_000_000
    assert big == String.duplicate("x", 3_000_000)
  end

  test "stop ends the process and a background child in its own process group", ctx do
    {id, {:started, _, root}} =
      start(ctx, "/bin/sh", ["-c", "set -m; sleep 4321 & echo $!; exec cat"])

    assert_receive {:output, ^id, 1, child}, 2_000
    child = String.to_integer(child)

    # The case that makes signalling a process group useless: the child is in
    # a group of its own, as a command Claude starts in the background is.
    assert pgid(child) != pgid(root)
    assert child in OS.descendants(root)

    # The child inherited the output pipe, which is exactly what hides the
    # root's death from the port; the stop must not wait out the kill timer.
    Proc.stop(id)
    assert_receive {:exited, ^id, 2, _status, _tail}, 2_000
    assert gone?(root)
    assert gone?(child)
  end

  test "a process that dies on its own does not leave its children behind", ctx do
    {id, {:started, _, root}} =
      start(ctx, "/bin/sh", ["-c", "set -m; sleep 4322 & echo $!; exec cat"], tree_ms: 50)

    assert_receive {:output, ^id, 1, child}, 2_000
    child = String.to_integer(child)
    # Long enough for the tree to have been looked at once.
    Process.sleep(300)

    System.cmd("kill", ["-9", Integer.to_string(root)])
    assert_receive {:exited, ^id, 2, _status, _tail}, 3_000
    assert gone?(child)
  end

  test "a folder that is not there yet is made: it is a new project", ctx do
    fresh = Path.join(ctx.dir, "new/project")
    {id, {:started, _, _}} = start(ctx, "/bin/pwd", [], cwd: fresh)
    assert_receive {:output, ^id, 1, where}, 2_000
    assert Path.basename(where) == "project"
    assert File.dir?(fresh)
  end

  test "says why it could not start", ctx do
    # A folder cannot be made underneath a file.
    assert {_, {:start_failed, _, "cannot use /etc/hosts/project: " <> _}} =
             start(ctx, "/bin/cat", [], cwd: "/etc/hosts/project")

    assert {_, {:start_failed, _, "no-such-program-xyz is not installed on this machine"}} =
             start(ctx, "no-such-program-xyz", [])
  end

  test "asking to start a running process again starts nothing", ctx do
    {id, {:started, id, os_pid}} = start(ctx, "/bin/cat", [])

    assert {:started, ^id, ^os_pid} =
             Procs.start(id, %{cmd: "/bin/cat", args: [], cwd: ctx.dir, env: %{}})
  end

  test "vitals describe each process in plain data", ctx do
    {id, {:started, _, os_pid}} = start(ctx, "/bin/cat", [])
    Proc.input(id, 1, "x")
    assert_receive {:output, ^id, 1, "x"}, 2_000

    {first, look} = LoopyardRunner.Vitals.report()

    assert %{"id" => ^id, "seq" => 1, "exited" => false, "rss_kb" => rss, "tree_cpu" => nil} =
             Enum.find(first["procs"], &(&1["os_pid"] == os_pid))

    assert is_integer(rss)
    assert is_integer(first["cpus"]) and first["cpus"] > 0
    refute Map.has_key?(first, "cpu")

    # Measured against the look before it, the next report has CPU figures.
    Process.sleep(50)
    {report, _look} = LoopyardRunner.Vitals.report(look)

    assert %{"tree_cpu" => cpu, "tree_procs" => 1} =
             Enum.find(report["procs"], &(&1["os_pid"] == os_pid))

    assert is_float(cpu) and cpu >= 0
    assert is_float(report["cpu"])

    # Each core's own use, a whole percent, one per logical CPU.
    assert [_ | _] = cores = report["per_cpu"]
    assert length(cores) == report["cpus"]
    assert Enum.all?(cores, &(is_integer(&1) and &1 in 0..100))

    assert Loopyard.Wire.Shapes.plain?(report)
  end

  test "what the runner says about its machine is plain data the wire accepts" do
    facts = OS.facts()

    assert Loopyard.Wire.Shapes.plain?(facts)

    # A Mac knows whether it may look at its own screen, and who to allow if not.
    if :os.type() == {:unix, :darwin} do
      assert is_boolean(facts["screen_capture"])
      assert is_binary(facts["screen_capture_app"])
    end
  end

  defp pgid(pid) do
    {out, 0} = System.cmd("ps", ["-o", "pgid=", "-p", Integer.to_string(pid)])
    out |> String.trim() |> String.to_integer()
  end

  describe "held by a keeper" do
    # The runner stopping, as a switch or a restart stops it: its
    # processes are let go of, not ended.
    defp runner_stops(id) do
      [{pid, _}] = Registry.lookup(LoopyardRunner.Registry, id)
      :ok = DynamicSupervisor.terminate_child(LoopyardRunner.ProcSupervisor, pid)
    end

    defp runner_starts(ctx, opts \\ []) do
      test = self()

      Procs.adopt([sink: &send(test, &1), state_dir: Path.join(ctx.dir, "state")] ++ opts)
    end

    test "a process outlives its runner and is taken back with its numbers, both ways", ctx do
      {id, {:started, _, root}} = start(ctx, "/bin/cat", [])
      assert Proc.kept?(id)
      Proc.input(id, 1, "one")
      Proc.input(id, 2, "two")
      assert_receive {:output, ^id, 1, "one"}, 5_000
      assert_receive {:output, ^id, 2, "two"}, 5_000
      assert_receive {:taken, ^id, 2}, 5_000
      # The mothership has stored line 1.
      Proc.ack(id, 1)
      Process.sleep(100)

      runner_stops(id)
      refute Proc.here?(id)
      assert OS.alive([root]) == [root]
      # Typed while no runner ran: nothing reads it until one does.
      assert [^id] = runner_starts(ctx)
      assert Proc.kept?(id)
      # Read again from where line 1 ended: line 2, numbered the same.
      assert_receive {:output, ^id, 2, "two"}, 5_000
      # Only then is it at line 2 again: it starts from what was stored.
      assert {^id, 2, ^root} = Enum.find(Procs.rows(), &(elem(&1, 0) == id))
      # The mothership asks for what it does not have: line 2 again, never 1.
      Proc.resume(id, 1)
      assert_receive {:output, ^id, 2, "two"}, 5_000
      refute_receive {:output, ^id, 1, _}, 300
      # A line it sends again is not written again; the next one is.
      Proc.input(id, 2, "two")
      assert_receive {:taken, ^id, 2}, 5_000
      Proc.input(id, 3, "three")
      assert_receive {:output, ^id, 3, "three"}, 5_000
      refute_receive {:output, ^id, _, "two"}, 300
    end

    test "what it printed while no runner ran arrives after, numbered on", ctx do
      {id, {:started, _, _}} =
        start(ctx, "/bin/sh", [
          "-c",
          "read go; i=0; while [ $i -lt 5 ]; do i=$((i+1)); echo n$i; done; cat"
        ])

      Proc.input(id, 1, "go")
      assert_receive {:output, ^id, 1, "n1"}, 5_000
      Proc.ack(id, 1)
      Process.sleep(200)
      runner_stops(id)
      assert [^id] = runner_starts(ctx)
      Proc.resume(id, 1)
      for n <- 2..5, do: assert_receive({:output, ^id, ^n, "n" <> _}, 5_000)
      refute_receive {:output, ^id, 1, _}, 300
    end

    test "a line cut in two by the runner stopping arrives whole, once", ctx do
      {id, {:started, _, _}} =
        start(ctx, "/bin/sh", ["-c", "read go; printf 'abc'; read more; printf 'def\\n'; cat"])

      Proc.input(id, 1, "go")
      Process.sleep(300)
      runner_stops(id)
      [^id] = runner_starts(ctx)
      Proc.input(id, 2, "more")
      assert_receive {:output, ^id, 1, "abcdef"}, 5_000
    end

    test "an end while no runner ran is said after, with its status and stderr", ctx do
      {id, {:started, _, _}} =
        start(ctx, "/bin/sh", ["-c", "read go; echo last; echo oops >&2; exit 3"])

      runner_stops(id)
      # Taken back, then the process ends.
      [^id] = runner_starts(ctx)
      Proc.input(id, 1, "go")
      assert_receive {:output, ^id, 1, "last"}, 5_000
      assert_receive {:exited, ^id, 2, 3, tail}, 5_000
      assert tail =~ "oops"
      # Not acknowledged before the next runner: said again, the same.
      runner_stops(id)
      [^id] = runner_starts(ctx)
      Proc.resume(id, 0)
      assert_receive {:output, ^id, 1, "last"}, 5_000
      assert_receive {:exited, ^id, 2, 3, tail}, 5_000
      assert tail =~ "oops"
      Proc.ack(id, 2)
      assert wait(fn -> not Proc.here?(id) end)
      {:ok, keep} = LoopyardRunner.Keeper.dir(Path.join(ctx.dir, "state"))
      assert wait(fn -> LoopyardRunner.Keeper.list(keep) == [] end)
    end

    test "a keeper that dies takes the process with it, and the end is said", ctx do
      {id, {:started, _, root}} = start(ctx, "/bin/sh", ["-c", "sleep 300 & exec sleep 301"])
      Process.sleep(200)
      below = OS.descendants(root)
      # The keeper is the process's parent.
      {ppid, 0} = System.cmd("ps", ["-o", "ppid=", "-p", Integer.to_string(root)])
      keeper = ppid |> String.trim() |> String.to_integer()
      assert keeper != String.to_integer(System.pid())
      System.cmd("kill", ["-KILL", Integer.to_string(keeper)])
      assert_receive {:exited, ^id, 1, 137, _}, 5_000
      assert gone?(root)
      assert Enum.all?(below, &gone?/1)
    end

    test "stop ends a kept process and everything below it, as before", ctx do
      {id, {:started, _, root}} = start(ctx, "/bin/sh", ["-c", "sleep 300 & exec sleep 301"])
      Process.sleep(200)
      below = OS.descendants(root)
      Proc.stop(id)
      assert_receive {:exited, ^id, 1, status, _}, 10_000
      assert status in [143, -1]
      assert gone?(root)
      assert Enum.all?(below, &gone?/1)
    end

    test "kept processes do not hold a switch; one being installed or a port would", ctx do
      {_id, {:started, _, _}} = start(ctx, "/bin/cat", [])
      assert Procs.running() >= 1
      assert Procs.unkept() == 0
    end

    test "one nothing asks for, once linked, is ended after its minutes", ctx do
      {id, {:started, _, root}} = start(ctx, "/bin/cat", [])
      runner_stops(id)
      [^id] = runner_starts(ctx, claim_ms: 20, linked?: fn -> true end)
      assert_receive {:exited, ^id, _, _, _}, 10_000
      assert gone?(root)
    end

    test "one the mothership asks for is kept", ctx do
      {id, {:started, _, root}} = start(ctx, "/bin/cat", [])
      runner_stops(id)
      [^id] = runner_starts(ctx, claim_ms: 50, linked?: fn -> true end)
      Proc.resume(id, 0)
      refute_receive {:exited, ^id, _, _, _}, 1_500
      assert OS.alive([root]) == [root]
    end

    test "end_all leaves nothing running", ctx do
      {_a, {:started, _, a}} = start(ctx, "/bin/cat", [])
      {b, {:started, _, bp}} = start(ctx, "/bin/cat", [])
      runner_stops(b)
      Procs.end_all(state_dir: Path.join(ctx.dir, "state"))
      assert gone?(a)
      assert gone?(bp)
    end
  end

  defp wait(fun, tries \\ 100) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(50) && wait(fun, tries - 1)
    end
  end
end
