defmodule Loopyard.BinLiveTest do
  # bin/live, the owner's deploy of :4040, run against stand-ins: a
  # launchctl that records every call and keeps launchd's state in files
  # (one job to a name, as launchd does), a curl that answers while a good
  # build "runs", and sleep, lsof and date that do not wait or look. HOME is
  # a folder of the test's own, so nothing here touches this Mac's login
  # items, its builds or the live server.
  use ExUnit.Case, async: true

  alias LoopyardRunner.Login

  @script Path.expand("../../bin/live", __DIR__)

  @launchctl ~S"""
  #!/bin/sh
  s="$FAKE/state"
  echo "launchctl $*" >>"$FAKE/calls"
  label() { echo "${1##*/}"; }
  case "$1" in
    list) [ -e "$s/loaded-$2" ] || [ -e "$s/submitted-$2" ] || exit 113 ;;
    print)
      l=$(label "$2")
      if [ -e "$s/submitted-$l" ]; then echo "path = (submitted by launchctl[1])"
      elif [ -e "$s/loaded-$l" ]; then echo "path = $HOME/Library/LaunchAgents/$l.plist"
      else echo "Could not find service"; exit 113; fi ;;
    print-disabled) echo "disabled services = {"; cat "$s/disabled" 2>/dev/null; echo "}" ;;
    remove)
      [ -e "$s/submitted-$2" ] || [ -e "$s/loaded-$2" ] || exit 113
      rm -f "$s/submitted-$2" "$s/loaded-$2" "$FAKE/running" ;;
    bootout)
      l=$(label "$2"); [ -e "$s/loaded-$l" ] || exit 3
      rm -f "$s/loaded-$l" "$FAKE/running" ;;
    bootstrap)
      l=$(basename "$3" .plist)
      [ ! -e "$FAKE/refuse-bootstrap" ] || exit 5
      grep -q "\"$l\" => disabled" "$s/disabled" 2>/dev/null && exit 119
      { [ -e "$s/loaded-$l" ] || [ -e "$s/submitted-$l" ]; } && exit 5
      touch "$s/loaded-$l" "$FAKE/running" ;;
    submit)
      [ ! -e "$s/loaded-$3" ] && [ ! -e "$s/submitted-$3" ] || exit 5
      touch "$s/submitted-$3" "$FAKE/running" ;;
  esac
  exit 0
  """

  # Answers while something runs and the build in place is a good one.
  @curl ~S"""
  #!/bin/sh
  if [ -e "$FAKE/running" ] && grep -q good "$HOME/.local/bin/loopyard"; then printf 302; else printf 000; fi
  """

  @date ~S"""
  #!/bin/sh
  if [ "${1:-}" = "-u" ]; then
    n=$(($(cat "$FAKE/clock" 2>/dev/null || echo 0) + 1)); echo "$n" >"$FAKE/clock"
    printf '20261220-0000%02d\n' "$n"
  else exec /bin/date "$@"; fi
  """

  defp build(kind) do
    """
    #!/bin/sh
    # #{kind}
    case "${1:-} ${2:-}" in
      "server take")
        echo take >>"$FAKE/asked"
        exit "$(cat "$FAKE/take" 2>/dev/null || echo 1)" ;;
      "server format") cat "$FAKE/format" 2>/dev/null || exit 1 ;;
      "server undo") echo "undo $4" >>"$FAKE/asked" ;;
      "server "*) rm -f "$FAKE/running" ;;
      "--lan "*) touch "$FAKE/running" ;;
    esac
    """
  end

  setup do
    root = Path.join(System.tmp_dir!(), "bin-live-#{System.unique_integer([:positive])}")
    home = Path.join(root, "home")
    fake = Path.join(root, "fake")
    fakes = Path.join(root, "bin")
    work = Path.join(root, "work")
    # A port nobody uses: its log in /tmp is the test's own.
    port = 59_000 + rem(System.unique_integer([:positive]), 900)

    for dir <- [home, Path.join(fake, "state"), fakes, work, Path.join(home, ".local/bin")],
        do: File.mkdir_p!(dir)

    for {name, text} <- [
          launchctl: @launchctl,
          curl: @curl,
          date: @date,
          sleep: "#!/bin/sh\nexit 0\n",
          lsof: "#!/bin/sh\nexit 1\n"
        ] do
      path = Path.join(fakes, to_string(name))
      File.write!(path, String.replace(text, ~r/^  /m, ""))
      File.chmod!(path, 0o755)
    end

    for kind <- ["good", "bad"] do
      File.write!(Path.join(work, kind), build(kind))
      File.chmod!(Path.join(work, kind), 0o755)
    end

    # What runs now, kept as the build to go back to.
    bin = Path.join(home, ".local/bin/loopyard")
    File.cp!(Path.join(work, "good"), bin)
    File.chmod!(bin, 0o755)
    kept = Path.join(home, ".loopyard-releases")
    File.mkdir_p!(kept)
    File.cp!(Path.join(work, "good"), Path.join(kept, "20261201-000000-before"))
    File.write!(Path.join(kept, "current"), "20261201-000000-before\n")
    File.write!(Path.join(kept, "previous"), "")

    log = "/tmp/loopyard-#{port}.log"

    on_exit(fn ->
      File.rm_rf!(root)
      File.rm(log)
      File.rm(log <> ".1")
    end)

    {uid, 0} = System.cmd("/usr/bin/id", ["-u"])

    {:ok,
     root: root,
     home: home,
     fake: fake,
     fakes: fakes,
     work: work,
     port: port,
     bin: bin,
     log: log,
     job: "ai.loopyard.local-#{port}",
     domain: "gui/" <> String.trim(uid)}
  end

  defp live(ctx, args, script \\ @script) do
    env = [
      {"HOME", ctx.home},
      {"FAKE", ctx.fake},
      {"LOOPYARD_LIVE_PORT", to_string(ctx.port)},
      {"PATH", ctx.fakes <> ":/usr/bin:/bin:/usr/sbin:/sbin"}
    ]

    System.cmd("/bin/sh", [script | args], env: env, cd: ctx.work, stderr_to_stdout: true)
  end

  defp calls(ctx) do
    case File.read(Path.join(ctx.fake, "calls")) do
      {:ok, text} -> String.split(text, "\n", trim: true)
      _ -> []
    end
  end

  defp reset(ctx), do: File.rm(Path.join(ctx.fake, "calls"))
  defp state(ctx, name), do: File.exists?(Path.join([ctx.fake, "state", name]))
  defp touch(ctx, name), do: File.touch!(Path.join([ctx.fake, "state", name]))
  defp running(ctx), do: File.touch!(Path.join(ctx.fake, "running"))

  defp agent_file(ctx), do: Path.join(ctx.home, "Library/LaunchAgents/#{ctx.job}.plist")
  defp server_log(ctx), do: Path.join(ctx.home, ".loopyard2/server.log")

  # The agent as the server writes it (`Login.plist/6`), running `program`.
  defp write_agent(ctx, program \\ nil) do
    File.mkdir_p!(Path.dirname(agent_file(ctx)))
    File.mkdir_p!(Path.dirname(server_log(ctx)))

    File.write!(
      agent_file(ctx),
      Login.plist(
        program || ctx.bin,
        ["--port", to_string(ctx.port), "--lan", "--home", Path.join(ctx.home, ".loopyard2")],
        "/usr/bin:/bin",
        server_log(ctx),
        ctx.job
      )
    )
  end

  # The script as it was before it knew of the agent, for the calls it made.
  defp before(ctx) do
    path = Path.join(ctx.root, "live-before")
    {text, 0} = System.cmd("git", ["show", "e2fb877b:bin/live"], cd: Path.dirname(@script))
    File.write!(path, text)
    path
  end

  describe "without an agent: exactly what it did before" do
    test "started by hand: nohup, and the only launchd call is the one asking", ctx do
      running(ctx)
      {out, 0} = live(ctx, ["deploy", "good"])
      assert out =~ "Up. To go back: loopyard-live rollback"
      assert calls(ctx) == ["launchctl list #{ctx.job}"]
      now = calls(ctx)

      # The same calls as the script before this change, run the same way.
      reset(ctx)
      {_, 0} = live(ctx, ["deploy", "good"], before(ctx))
      assert calls(ctx) == now
    end

    test "kept by a submitted job: removed and submitted again, as before", ctx do
      touch(ctx, "submitted-#{ctx.job}")
      running(ctx)
      {out, 0} = live(ctx, ["deploy", "good"])
      assert out =~ "Up."

      assert calls(ctx) == [
               "launchctl list #{ctx.job}",
               "launchctl remove #{ctx.job}",
               "launchctl submit -l #{ctx.job} -o #{ctx.log} -e #{ctx.log} -- #{ctx.bin} --lan"
             ]

      now = calls(ctx)
      reset(ctx)
      {_, 0} = live(ctx, ["deploy", "good"], before(ctx))
      assert calls(ctx) == now
      assert state(ctx, "submitted-#{ctx.job}")
    end

    test "status says it does not come back after a restart", ctx do
      {out, 0} = live(ctx, ["status"])
      assert out =~ "Started by hand; it does not come back after this Mac restarts."
      assert out =~ "Log: #{ctx.log}"
    end
  end

  describe "with the agent" do
    test "written from the page while the submitted job runs: the deploy moves it to the agent",
         ctx do
      touch(ctx, "submitted-#{ctx.job}")
      running(ctx)
      write_agent(ctx)

      {out, 0} = live(ctx, ["deploy", "good"])
      assert out =~ "Up."

      assert calls(ctx) == [
               "launchctl print-disabled #{ctx.domain}",
               "launchctl print #{ctx.domain}/#{ctx.job}",
               "launchctl remove #{ctx.job}",
               "launchctl bootstrap #{ctx.domain} #{agent_file(ctx)}"
             ]

      # Exactly one keeper: the agent, and no submitted job.
      assert state(ctx, "loaded-#{ctx.job}")
      refute state(ctx, "submitted-#{ctx.job}")
      # Its log is the agent's, in the server's home.
      assert File.read!(server_log(ctx)) =~ "=== started"
    end

    test "loaded: deploy and rollback go through bootout and bootstrap, never submit", ctx do
      write_agent(ctx)
      touch(ctx, "loaded-#{ctx.job}")
      running(ctx)

      {_, 0} = live(ctx, ["deploy", "good"])

      assert calls(ctx) == [
               "launchctl print-disabled #{ctx.domain}",
               "launchctl print #{ctx.domain}/#{ctx.job}",
               "launchctl bootout #{ctx.domain}/#{ctx.job}",
               "launchctl bootstrap #{ctx.domain} #{agent_file(ctx)}"
             ]

      reset(ctx)
      {out, 0} = live(ctx, ["rollback"])
      assert out =~ "Up on 20261201-000000-before."

      assert calls(ctx) == [
               "launchctl print-disabled #{ctx.domain}",
               "launchctl print #{ctx.domain}/#{ctx.job}",
               "launchctl bootout #{ctx.domain}/#{ctx.job}",
               "launchctl bootstrap #{ctx.domain} #{agent_file(ctx)}"
             ]

      refute Enum.any?(calls(ctx), &(&1 =~ "submit"))
      assert state(ctx, "loaded-#{ctx.job}")
    end

    test "after a restart (the agent loaded at login, nothing submitted) status says so", ctx do
      write_agent(ctx)
      touch(ctx, "loaded-#{ctx.job}")
      running(ctx)
      {out, 0} = live(ctx, ["status"])
      assert out =~ ":#{ctx.port} answers."

      assert out =~
               "Kept by its login item, #{ctx.job}: it starts at login, and again if it ends."

      assert out =~ "Log: #{server_log(ctx)}"
      # Status only reads.
      assert Enum.all?(calls(ctx), &(&1 =~ ~r/^launchctl (print|print-disabled|list) /))
    end

    test "a build that does not come up: the one before is put back, through the agent", ctx do
      write_agent(ctx)
      touch(ctx, "loaded-#{ctx.job}")
      running(ctx)

      {out, 1} = live(ctx, ["deploy", "bad"])
      assert out =~ "It did not come up. Its log, #{server_log(ctx)}, ends:"
      assert out =~ "Back on 20261201-000000-before. The new build was not kept running."
      assert File.read!(ctx.bin) =~ "good"

      pair = [
        "launchctl bootout #{ctx.domain}/#{ctx.job}",
        "launchctl bootstrap #{ctx.domain} #{agent_file(ctx)}"
      ]

      assert Enum.filter(calls(ctx), &(&1 =~ ~r/bootout|bootstrap|remove|submit/)) == pair ++ pair
      assert state(ctx, "loaded-#{ctx.job}")
      assert File.read!(Path.join(ctx.home, ".loopyard-releases/current")) =~ "before"
    end

    test "turned off on the page: as without it, and status says so", ctx do
      write_agent(ctx)
      File.write!(Path.join(ctx.fake, "state/disabled"), ~s("#{ctx.job}" => disabled\n))
      touch(ctx, "submitted-#{ctx.job}")
      running(ctx)

      {_, 0} = live(ctx, ["deploy", "good"])

      assert calls(ctx) == [
               "launchctl print-disabled #{ctx.domain}",
               "launchctl list #{ctx.job}",
               "launchctl remove #{ctx.job}",
               "launchctl submit -l #{ctx.job} -o #{ctx.log} -e #{ctx.log} -- #{ctx.bin} --lan"
             ]

      {out, 0} = live(ctx, ["status"])
      assert out =~ "Its login item is turned off"
    end

    test "one that runs another program is not deployed through", ctx do
      write_agent(ctx, "/Users/ana/Downloads/loopyard-macos-arm64")
      touch(ctx, "loaded-#{ctx.job}")
      running(ctx)
      {out, 1} = live(ctx, ["deploy", "good"])
      assert out =~ "runs /Users/ana/Downloads/loopyard-macos-arm64, not #{ctx.bin}"
      refute Enum.any?(calls(ctx), &(&1 =~ ~r/bootout|bootstrap|remove|submit/))
    end

    test "launchd refusing the agent: started as a submitted job, never left with nothing", ctx do
      write_agent(ctx)
      File.touch!(Path.join(ctx.fake, "refuse-bootstrap"))
      running(ctx)
      {out, 0} = live(ctx, ["deploy", "good"])
      assert out =~ "launchd would not load"
      assert out =~ "Up."
      assert state(ctx, "submitted-#{ctx.job}")
      refute state(ctx, "loaded-#{ctx.job}")
    end
  end

  describe "a build the running server can be asked to take" do
    setup ctx do
      write_agent(ctx)
      touch(ctx, "loaded-#{ctx.job}")
      running(ctx)
      :ok
    end

    defp answer(ctx, name, text), do: File.write!(Path.join(ctx.fake, name), text)

    defp asked(ctx) do
      case File.read(Path.join(ctx.fake, "asked")) do
        {:ok, text} -> String.split(text, "\n", trim: true)
        _ -> []
      end
    end

    defp kept(ctx, name),
      do: String.trim(File.read!(Path.join([ctx.home, ".loopyard-releases", name])))

    defp moved(ctx), do: Enum.filter(calls(ctx), &(&1 =~ ~r/bootout|bootstrap|remove|submit/))

    test "taken: nothing is stopped or started, and rollback goes to the one before", ctx do
      answer(ctx, "take", "0")
      {out, 0} = live(ctx, ["deploy", "good"])
      assert out =~ "Up. To go back: loopyard-live rollback"
      assert asked(ctx) == ["take"]
      assert moved(ctx) == []
      assert kept(ctx, "previous") == "20261201-000000-before"
      refute kept(ctx, "current") == "20261201-000000-before"

      {out, 0} = live(ctx, ["rollback"])
      assert out =~ "Up on 20261201-000000-before."
      assert length(moved(ctx)) == 2
    end

    test "it needs a restart: today's restart", ctx do
      answer(ctx, "take", "10")
      {out, 0} = live(ctx, ["deploy", "good"])
      assert out =~ "Up."
      assert ["launchctl bootout" <> _, "launchctl bootstrap" <> _] = moved(ctx)
    end

    test "gone back from: the deploy fails, nothing is stopped, the build is not kept", ctx do
      answer(ctx, "take", "11")
      {out, 1} = live(ctx, ["deploy", "good"])
      assert out =~ "runs 20261201-000000-before, and nothing was cut."
      assert moved(ctx) == []
      assert kept(ctx, "current") == "20261201-000000-before"
      assert length(Path.wildcard(Path.join(ctx.home, ".loopyard-releases/2*"))) == 1
    end

    test "not well after it: the build before is started again", ctx do
      answer(ctx, "take", "12")
      {out, 1} = live(ctx, ["deploy", "good"])
      assert out =~ "Back on 20261201-000000-before."
      assert length(moved(ctx)) == 2
      assert kept(ctx, "current") == "20261201-000000-before"
    end

    test "a server that is not running is not asked", ctx do
      File.rm!(Path.join(ctx.fake, "running"))
      answer(ctx, "take", "0")
      {_, 0} = live(ctx, ["deploy", "good"])
      assert asked(ctx) == []
      assert length(moved(ctx)) == 2
    end

    test "a server slow to stop is waited for, before its home is touched", ctx do
      assert {_, 0} = live(ctx, ["deploy", "good"])
      # The server is a process that holds the port (says lsof) and ends a
      # second after it is asked: `sleep` is a real one for this test.
      File.write!(Path.join(ctx.fakes, "sleep"), "#!/bin/sh\nexec /bin/sleep 0.2\n")
      gone = Path.join(ctx.fake, "gone")

      port =
        Port.open({:spawn_executable, "/bin/sh"}, args: ["-c", "/bin/sleep 2; date > #{gone}"])

      {:os_pid, pid} = Port.info(port, :os_pid)

      File.write!(Path.join(ctx.fakes, "lsof"), """
      #!/bin/sh
      [ ! -e "$FAKE/running" ] || echo #{pid}
      """)

      # The first the home is asked about: which format the build reads.
      kept = Path.join(ctx.home, ".loopyard-releases")
      to = Path.join(kept, String.trim(File.read!(Path.join(kept, "previous"))))

      File.write!(to, """
      #!/bin/sh
      # good
      if [ -e "$FAKE/gone" ]; then echo after >"$FAKE/order"; else echo before >"$FAKE/order"; fi
      """)

      assert {_, 0} = live(ctx, ["rollback"])
      assert File.read!(Path.join(ctx.fake, "order")) == "after\n"
    end

    test "rollback undoes migrate steps for the build it goes to, when that says its format",
         ctx do
      {_, 0} = live(ctx, ["deploy", "good"])
      refute Enum.any?(asked(ctx), &(&1 =~ "undo"))
      answer(ctx, "format", "3\n")
      {_, 0} = live(ctx, ["rollback"])
      assert "undo 3" in asked(ctx)
    end
  end
end
