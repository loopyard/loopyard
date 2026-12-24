defmodule Loopyard.UpgradeTrialTest do
  # Trying a runner's new program and going back from it, by the real
  # launcher (`rel/launcher.sh`) packed as `mix package` packs it (on a Mac
  # inside its signed native program, `rel/macos/`), around a stand-in for
  # Erlang: each program's "erl" says which build ran, then
  # exits at once or keeps running, as its build is told to. launchd's
  # KeepAlive is the test starting the installed program again after it
  # ends, as launchd would; nothing here touches launchd.
  use ExUnit.Case, async: true

  alias LoopyardRunner.Upgrade

  setup do
    dir = Path.join(System.tmp_dir!(), "trial-#{System.unique_integer([:positive])}")
    bin = Path.join(dir, "bin")
    File.mkdir_p!(bin)
    File.chmod!(bin, 0o700)
    exe = Path.join(bin, "loopyard")

    on_exit(fn ->
      stop_all(dir)
      File.rm_rf!(dir)
    end)

    {:ok, dir: dir, exe: exe}
  end

  # A packed program of build `id` whose Erlang does `mode`: "exit" (ends at
  # once, as a program that crashes as it starts) or "run" (keeps going
  # until it is ended). Its file, like `mix package` writes it: on a Mac the
  # native program, or with `:script` as every system's was before it.
  defp packed(ctx, id, mode, how \\ Loopyard.TestProgram.how()) do
    stage = Path.join(ctx.dir, "stage-#{id}")
    File.mkdir_p!(Path.join(stage, "erts-0/bin"))

    File.write!(Path.join(stage, "erts-0/bin/erl"), """
    #!/bin/sh
    echo "$LOOPYARD_BUILD $LOOPYARD_EXE $$" >>"$HOME/ran"
    case "#{mode}" in
      exit) exit 3 ;;
      run) exec sleep 600 ;;
    esac
    """)

    File.chmod!(Path.join(stage, "erts-0/bin/erl"), 0o755)
    Loopyard.TestProgram.pack(stage, id, how)
  end

  defp install(ctx, bytes) do
    File.write!(ctx.exe, bytes)
    File.chmod!(ctx.exe, 0o755)
  end

  # The new program, verified and staged as the runner leaves it, and the
  # trial written down: from A to `id`, with `deadline` seconds.
  defp staged(ctx, bytes, id, deadline) do
    File.write!(Upgrade.next(ctx.exe), bytes)
    File.chmod!(Upgrade.next(ctx.exe), 0o700)
    sha = :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
    :ok = Upgrade.ready(ctx.exe, "A", id, sha, deadline)
    sha
  end

  # `loopyard runner start` at the installed path, as launchd starts it:
  # in the background, its pid.
  defp start(ctx, words \\ ["runner", "start"]) do
    {pid, 0} =
      System.cmd(
        "/bin/sh",
        ["-c", ~s("$0" "$@" </dev/null >>"$HOME/out" 2>&1 & echo $!), ctx.exe | words],
        env: env(ctx)
      )

    String.trim(pid)
  end

  defp env(ctx),
    do: [
      {"HOME", ctx.dir},
      {"XDG_DATA_HOME", Path.join(ctx.dir, "data")},
      {"LOOPYARD_EXE_AS", nil},
      {"LOOPYARD_BUILD", nil},
      {"LOOPYARD_EXE", nil}
    ]

  # The builds that ran, in order, with the program they were named as and
  # their pids.
  defp ran(ctx) do
    case File.read(Path.join(ctx.dir, "ran")) do
      {:ok, text} -> for line <- String.split(text, "\n", trim: true), do: String.split(line)
      _ -> []
    end
  end

  defp builds(ctx), do: Enum.map(ran(ctx), &hd/1)

  defp alive?(pid), do: match?({_, 0}, System.cmd("kill", ["-0", pid], stderr_to_stdout: true))

  defp wait_until(fun, what, ms \\ 30_000) do
    cond do
      fun.() -> :ok
      ms <= 0 -> flunk("#{what} never happened")
      true -> Process.sleep(100) && wait_until(fun, what, ms - 100)
    end
  end

  # Started, and ended: launchd would start it again now.
  defp run_through(ctx) do
    pid = start(ctx)
    wait_until(fn -> not alive?(pid) end, "the program ending")
  end

  defp stop_all(dir) do
    with {:ok, text} <- File.read(Path.join(dir, "ran")) do
      for line <- String.split(text, "\n", trim: true),
          [_, _, pid] <- [String.split(line)],
          do: System.cmd("kill", ["-9", pid], stderr_to_stdout: true)
    end
  end

  test "a new program that ends as it starts: back on the old one at the next start, once",
       ctx do
    install(ctx, packed(ctx, "A", "run"))
    sha = staged(ctx, packed(ctx, "B", "exit"), "B", 60)

    run_through(ctx)
    assert builds(ctx) == ["B"]
    # Named for the place it takes once good, not where it was staged.
    assert [["B", exe, _]] = ran(ctx)
    assert exe == ctx.exe
    assert File.exists?(Upgrade.trying(ctx.exe))

    # launchd starts it again: the old program runs, the new is refused.
    pid = start(ctx)
    wait_until(fn -> length(ran(ctx)) == 2 end, "a second start")
    assert builds(ctx) == ["B", "A"]
    assert alive?(pid)
    refute File.exists?(Upgrade.next(ctx.exe))
    refute File.exists?(Upgrade.trying(ctx.exe))
    assert Upgrade.refused?(ctx.exe, sha)

    assert %{"state" => "failed", "build" => "B", "from" => "A", "went_back" => true} =
             report = Upgrade.report(ctx.exe, "A")

    assert report["reason"] == "it stopped before the server acknowledged it"

    # Started again and again (KeepAlive after a crash): no loop, always A.
    System.cmd("kill", ["-9", pid])

    for n <- 3..5 do
      again = start(ctx)
      wait_until(fn -> length(ran(ctx)) == n end, "start #{n}")
      System.cmd("kill", ["-9", again])
    end

    assert builds(ctx) == ["B", "A", "A", "A", "A"]
  end

  test "a new program that runs but is never acknowledged is ended at the deadline", ctx do
    install(ctx, packed(ctx, "A", "run"))
    staged(ctx, packed(ctx, "B", "run"), "B", 2)

    pid = start(ctx)
    wait_until(fn -> builds(ctx) == ["B"] end, "the new program starting")
    assert alive?(pid)

    # The watch ends it: TERM, as launchd's own stop does.
    wait_until(fn -> not alive?(pid) end, "the watch ending it", 15_000)
    assert File.exists?(Upgrade.expired(ctx.exe))

    start(ctx)
    wait_until(fn -> builds(ctx) == ["B", "A"] end, "the old program again")

    assert Upgrade.report(ctx.exe, "A")["reason"] ==
             "the server did not acknowledge it within 2 seconds"
  end

  test "seen by the server, its kernel not linked where the one before was: gone back from, and why",
       ctx do
    install(ctx, packed(ctx, "A", "run"))
    next = packed(ctx, "B", "run")
    staged(ctx, next, "B", 2)
    :ok = Upgrade.ready(ctx.exe, "A", "B", "sha", 2, true)
    pid = start(ctx)
    wait_until(fn -> builds(ctx) == ["B"] end, "the new program starting")
    assert Upgrade.waits_for(ctx.exe, true) == nil
    assert Upgrade.waits_for(ctx.exe, false) == "its kernel did not link to the server"
    wait_until(fn -> not alive?(pid) end, "the watch ending it", 15_000)

    start(ctx)
    wait_until(fn -> builds(ctx) == ["B", "A"] end, "the old program again")
    assert Upgrade.report(ctx.exe, "A")["reason"] == "its kernel did not link to the server"
  end

  test "killed mid-trial: back on the old one; a later trial is not ended by the old watch",
       ctx do
    install(ctx, packed(ctx, "A", "run"))
    staged(ctx, packed(ctx, "B", "run"), "B", 3)

    pid = start(ctx)
    wait_until(fn -> builds(ctx) == ["B"] end, "the new program starting")
    System.cmd("kill", ["-9", pid])
    wait_until(fn -> not alive?(pid) end, "it ending")

    a = start(ctx)
    wait_until(fn -> builds(ctx) == ["B", "A"] end, "the old program again")
    assert Upgrade.report(ctx.exe, "A")["reason"] =~ "stopped before"
    System.cmd("kill", ["-9", a])

    # Another trial at once, with a longer deadline: the first trial's
    # watch wakes during it and leaves it alone.
    staged(ctx, packed(ctx, "C", "run"), "C", 60)
    c = start(ctx)
    wait_until(fn -> builds(ctx) == ["B", "A", "C"] end, "the next trial starting")
    Process.sleep(4_000)
    assert alive?(c)
    assert File.exists?(Upgrade.trying(ctx.exe))
  end

  test "acknowledged: it takes the place, the old one is kept, the watch does nothing", ctx do
    old = packed(ctx, "A", "run")
    new = packed(ctx, "B", "run")
    install(ctx, old)
    staged(ctx, new, "B", 2)

    pid = start(ctx)
    wait_until(fn -> builds(ctx) == ["B"] end, "the new program starting")

    # What the new runner does when the server says it is good.
    assert Upgrade.on_trial?(ctx.exe, "B")
    assert :ok = Upgrade.promote(ctx.exe)
    assert File.read!(ctx.exe) == new
    assert File.read!(Upgrade.previous(ctx.exe)) == old

    Process.sleep(3_500)
    assert alive?(pid)
    refute File.exists?(Upgrade.refused(ctx.exe))

    # Started again later, it is the new program, with nothing to try.
    System.cmd("kill", ["-9", pid])
    start(ctx)
    wait_until(fn -> builds(ctx) == ["B", "B"] end, "the new program from its place")
  end

  # The one time a machine goes from the script it has to the native program.
  test "from a program that is a script to the native one, and back from a bad one", ctx do
    install(ctx, packed(ctx, "A", "run", :script))
    staged(ctx, packed(ctx, "B", "exit"), "B", 60)
    run_through(ctx)
    a = start(ctx)
    wait_until(fn -> builds(ctx) == ["B", "A"] end, "the script again")
    System.cmd("kill", ["-9", a])

    staged(ctx, packed(ctx, "C", "run"), "C", 60)
    c = start(ctx)
    wait_until(fn -> builds(ctx) == ["B", "A", "C"] end, "the next one tried")
    assert :ok = Upgrade.promote(ctx.exe)
    assert LoopyardRunner.Programs.build_of(ctx.exe) == "C"
    assert LoopyardRunner.Programs.build_of(Upgrade.previous(ctx.exe)) == "A"
    System.cmd("kill", ["-9", c])
    c = start(ctx)
    wait_until(fn -> builds(ctx) == ["B", "A", "C", "C"] end, "the native one from its place")
    System.cmd("kill", ["-9", c])

    # A server put back on the build before gives its machines that one.
    staged(ctx, packed(ctx, "D", "run", :script), "D", 60)
    d = start(ctx)
    wait_until(fn -> List.last(builds(ctx)) == "D" end, "a script after the native one")
    assert :ok = Upgrade.promote(ctx.exe)
    System.cmd("kill", ["-9", d])
    start(ctx)
    wait_until(fn -> Enum.take(builds(ctx), -2) == ["D", "D"] end, "the script from its place")
    assert LoopyardRunner.Programs.build_of(ctx.exe) == "D"
  end

  test "acknowledged, the switch cut short: the next start finishes it", ctx do
    old = packed(ctx, "A", "run")
    new = packed(ctx, "B", "run")
    install(ctx, old)
    File.write!(Upgrade.next(ctx.exe), new)
    File.chmod!(Upgrade.next(ctx.exe), 0o700)
    File.write!(Upgrade.good(ctx.exe), "from=A\nto=B\n")

    start(ctx)
    wait_until(fn -> builds(ctx) == ["B"] end, "the new program")
    assert File.read!(ctx.exe) == new
    assert File.read!(Upgrade.previous(ctx.exe)) == old
    refute File.exists?(Upgrade.good(ctx.exe))
  end

  test "only `runner start` tries a new program", ctx do
    install(ctx, packed(ctx, "A", "exit"))
    staged(ctx, packed(ctx, "B", "exit"), "B", 60)

    {_, _} = System.cmd(ctx.exe, ["runner", "acp"], env: env(ctx), stderr_to_stdout: true)
    assert builds(ctx) == ["A"]
    assert File.exists?(Upgrade.trial(ctx.exe))
  end

  test "a trial whose program is missing is refused, and the old one runs", ctx do
    install(ctx, packed(ctx, "A", "exit"))
    staged(ctx, "x", "B", 60)
    File.rm!(Upgrade.next(ctx.exe))

    run_through(ctx)
    assert builds(ctx) == ["A"]
    assert Upgrade.report(ctx.exe, "A")["reason"] == "the new program was not where it was put"
  end
end
