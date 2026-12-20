defmodule LoopyardRunner.LoginTest do
  # Start at login, against a stand-in for launchd (`LoopyardRunner.Login.Fake`):
  # the exact commands it would run and the files it would write, in a
  # folder of the test's own. Nothing here touches this Mac's login items.
  use ExUnit.Case, async: false

  alias LoopyardRunner.Login
  alias LoopyardRunner.Login.Fake

  @fixtures Path.expand("fixtures/login", __DIR__)
  @runner "gui/501/ai.loopyard2.runner"
  @server "gui/501/ai.loopyard2.server"

  setup do
    dir = Path.join(System.tmp_dir!(), "login-test-#{System.unique_integer([:positive])}")
    Fake.stop()
    {:ok, _} = Fake.start(dir: dir)

    on_exit(fn ->
      Fake.stop()
      File.rm_rf!(dir)
    end)

    {:ok,
     dir: dir,
     spec:
       Login.spec(
         "/Users/ana/.local/bin/loopyard",
         ["--url", "https://s:4040", "--path", "/Users/ana"],
         "/Users/ana/.loopyard-runner/runner.log"
       )}
  end

  # What it changed: every launchctl command but the ones that only read.
  defp changes do
    for ["/bin/launchctl", verb | _] = call <- Fake.calls(),
        verb not in ["print", "print-disabled"],
        do: call
  end

  defp fixture(name), do: File.read!(Path.join(@fixtures, name))

  test "installing writes the agent, turns it on and loads it", ctx do
    assert :ok = Login.install(:runner, ctx.spec)

    assert changes() == [
             ["/bin/launchctl", "bootout", @runner],
             ["/bin/launchctl", "enable", @runner],
             [
               "/bin/launchctl",
               "bootstrap",
               "gui/501",
               Path.join(ctx.dir, "ai.loopyard2.runner.plist")
             ]
           ]

    plist = File.read!(Path.join(ctx.dir, "ai.loopyard2.runner.plist"))
    assert plist =~ "<string>ai.loopyard2.runner</string>"

    assert plist =~
             "<string>runner</string>\n    <string>start</string>\n    <string>--url</string>"

    assert plist =~ "<key>RunAtLoad</key>\n  <true/>"
    assert Login.report(:runner)["service"] == "on"
  end

  test "installing one that was turned off turns it on, or launchd would refuse it", ctx do
    Fake.set(disabled: MapSet.new(["ai.loopyard2.runner"]))
    assert :ok = Login.install(:runner, ctx.spec)
    assert Login.report(:runner)["service"] == "on"
  end

  test "off disables it and leaves the running one alone; on enables it again", ctx do
    :ok = Login.install(:runner, ctx.spec)
    Fake.set(env: %{"USER" => "ana", "XPC_SERVICE_NAME" => "ai.loopyard2.runner"}, calls: [])

    off = Login.set(:runner, false, ctx.spec)
    assert off["service"] == "off"
    assert off["self"] == "service"
    # Nothing booted out (that would end the process carrying the request),
    # and the file and its flags stay.
    assert changes() == [["/bin/launchctl", "disable", @runner]]
    assert File.exists?(Path.join(ctx.dir, "ai.loopyard2.runner.plist"))

    Fake.set(calls: [])
    on = Login.set(:runner, true, ctx.spec)
    assert on["service"] == "on"
    assert changes() == [["/bin/launchctl", "enable", @runner]]
  end

  test "already on, on again changes nothing that matters", ctx do
    :ok = Login.install(:runner, ctx.spec)
    Fake.set(calls: [])
    assert Login.set(:runner, true, ctx.spec)["service"] == "on"
    assert changes() == [["/bin/launchctl", "enable", @runner]]
  end

  test "a runner started by hand says so, and on writes the agent for the next login", ctx do
    report = Login.report(:runner, ctx.spec)
    assert report["service"] == "none"
    assert report["self"] == "hand"
    assert report["installable"] == true

    on = Login.set(:runner, true, ctx.spec)
    # Written and turned on, not loaded: one launchd started now would find
    # this one holding its folder and stop, again and again.
    assert on["service"] == "waiting"
    assert changes() == [["/bin/launchctl", "enable", @runner]]

    plist = File.read!(Path.join(ctx.dir, "ai.loopyard2.runner.plist"))
    assert plist =~ "<string>/Users/ana/.local/bin/loopyard</string>"
    assert plist =~ "<string>/Users/ana/.loopyard-runner/runner.log</string>"
    refute plist =~ "--join"

    assert Login.set(:runner, false, ctx.spec)["service"] == "off"
  end

  test "without a program to write in (a checkout), on writes nothing and says why", ctx do
    assert Login.report(:runner, nil)["installable"] == false
    report = Login.set(:runner, true, nil)
    assert report["error"] =~ "packed loopyard program"
    assert changes() == []
    refute File.exists?(Path.join(ctx.dir, "ai.loopyard2.runner.plist"))
  end

  test "off with nothing installed changes nothing" do
    assert Login.set(:runner, false)["service"] == "none"
    assert changes() == []
  end

  test "a server kept by loopyard-live is that tool's: read, never changed", ctx do
    Fake.set(
      env: %{"USER" => "ana", "XPC_SERVICE_NAME" => "ai.loopyard.local-4040"},
      submitted: MapSet.new(["ai.loopyard.local-4040"])
    )

    report = Login.report(:server)
    assert report["self"] == "submitted"
    assert report["manager"] == "ai.loopyard.local-4040"
    assert report["service"] == "none"

    refused = Login.set(:server, true, ctx.spec)
    assert refused["error"] =~ "ai.loopyard.local-4040"
    assert changes() == []
    refute File.exists?(Path.join(ctx.dir, "ai.loopyard2.server.plist"))
  end

  test "the server's own agent turns off and on the same way", ctx do
    :ok = Login.install(:server, ctx.spec)
    Fake.set(env: %{"USER" => "ana", "XPC_SERVICE_NAME" => "ai.loopyard2.server"}, calls: [])
    assert Login.set(:server, false, ctx.spec)["service"] == "off"
    assert changes() == [["/bin/launchctl", "disable", @server]]

    assert File.read!(Path.join(ctx.dir, "ai.loopyard2.server.plist")) =~
             "<string>server</string>"
  end

  test "uninstalling removes the file before the bootout that ends it", ctx do
    :ok = Login.install(:runner, ctx.spec)
    Fake.set(calls: [])
    assert :ok = Login.uninstall(:runner)
    assert changes() == [["/bin/launchctl", "bootout", @runner]]
    refute File.exists?(Path.join(ctx.dir, "ai.loopyard2.runner.plist"))
    assert Login.uninstall(:runner) == :not_installed
  end

  test "on another system it says so and changes nothing" do
    Fake.set(mac: false)
    assert Login.report(:runner) == %{"service" => "unsupported"}
    assert {:error, _} = Login.install(:runner, Login.spec("x", [], "y"))
    assert Login.set(:runner, true)["service"] == "unsupported"
    assert Fake.calls() == []
  end

  test "automatic login and FileVault come into the report" do
    assert %{"auto_login" => false, "filevault" => false} = Login.report(:runner)
    Fake.set(auto_login: "ana", filevault: true)
    assert %{"auto_login" => true, "filevault" => true} = Login.report(:runner)
    # Another user logged in automatically is not this one.
    Fake.set(auto_login: "ben")
    assert %{"auto_login" => false} = Login.report(:runner)
  end

  describe "reading what the system printed" do
    test "launchctl print-disabled, this macOS and older ones" do
      now = {fixture("print-disabled-macos27.txt"), 0}
      assert Login.disabled?(now, "ai.loopyard2.runner")
      refute Login.disabled?(now, "ai.loopyard2.server")
      refute Login.disabled?(now, "ai.loopyard2")

      older = {fixture("print-disabled-older.txt"), 0}
      assert Login.disabled?(older, "ai.loopyard2.runner")
      refute Login.disabled?(older, "ai.loopyard2.server")

      refute Login.disabled?({"", 5}, "ai.loopyard2.runner")
    end

    test "automatic login: the user it names, or nobody" do
      assert Login.auto_login?({fixture("auto-login-ana.txt"), 0}, "ana")
      refute Login.auto_login?({fixture("auto-login-ana.txt"), 0}, "ben")
      refute Login.auto_login?({fixture("auto-login-none.txt"), 1}, "ana")
      refute Login.auto_login?({"\n", 0}, "")
    end

    test "FileVault from fdesetup isactive's exit" do
      assert Login.filevault({"true\n", 0}) == true
      assert Login.filevault({"false\n", 1}) == false
      assert Login.filevault({"fdesetup: not found", 127}) == nil
    end
  end
end
