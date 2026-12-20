defmodule Loopyard.ServerSelfAddTest do
  # The server adds itself to this Mac's login items from its own machine's
  # page, however it was started, and writes what `server install` would:
  # one description of a server (`Loopyard.CLI.login_spec/3`). launchd is
  # the stand-in (`LoopyardRunner.Login.Fake`); nothing here touches this Mac.
  use ExUnit.Case, async: false

  alias Loopyard.CLI
  alias LoopyardRunner.Login
  alias LoopyardRunner.Login.Fake

  @bin "/Users/ana/.local/bin/loopyard"

  setup do
    dir = Path.join(System.tmp_dir!(), "self-add-#{System.unique_integer([:positive])}")
    Fake.stop()

    {:ok, _} =
      Fake.start(
        dir: dir,
        env: %{
          "USER" => "ana",
          "PATH" =>
            "/Users/ana/.local/share/loopyard/2.0.0-abc/erts-17.0.3/bin:" <>
              "/Users/ana/.local/share/loopyard/2.0.0-abc/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        }
      )

    on_exit(fn ->
      Fake.stop()
      File.rm_rf!(dir)
    end)

    {:ok, dir: dir}
  end

  defp started(argv) do
    {:server, opts} = CLI.parse(argv)
    opts
  end

  defp plist(dir, port), do: File.read!(Path.join(dir, "ai.loopyard.local-#{port}.plist"))

  defp args(plist) do
    [_, array] = Regex.run(~r{<key>ProgramArguments</key>\s*<array>(.*?)</array>}s, plist)
    Regex.scan(~r{<string>(.*?)</string>}, array, capture: :all_but_first) |> List.flatten()
  end

  defp changes do
    for ["/bin/launchctl", verb | _] = call <- Fake.calls(),
        verb not in ["print", "print-disabled"],
        do: call
  end

  test "started by loopyard-live: its fixed program, --lan, port and home; written, not loaded",
       ctx do
    Fake.set(
      env: Map.put(Fake.get(:env), "XPC_SERVICE_NAME", "ai.loopyard.local-4040"),
      submitted: MapSet.new(["ai.loopyard.local-4040"])
    )

    spec = CLI.login_spec(@bin, started(["--lan"]), 4040)
    report = Login.set({:server, 4040}, true, spec)
    assert report["service"] == "waiting"
    refute report["error"]

    written = plist(ctx.dir, 4040)
    assert written =~ "<key>Label</key>\n  <string>ai.loopyard.local-4040</string>"

    assert args(written) ==
             [@bin, "server", "start", "--port", "4040", "--lan", "--home", Loopyard.home()]

    # The unpacked build's own folders are not kept: the next build replaces them.
    assert written =~ "<string>/usr/bin:/bin:/usr/sbin:/sbin</string>"
    refute written =~ "share/loopyard"
    assert written =~ "<string>#{Path.join(Loopyard.home(), "server.log")}</string>"
    # Nothing loaded: the submitted job keeps serving.
    assert changes() == [["/bin/launchctl", "enable", "gui/501/ai.loopyard.local-4040"]]
  end

  test "started by hand from a packed file: that file, every flag as given, read back the same",
       ctx do
    exe = "/Users/ana/Downloads/loopyard-macos-arm64"
    folder = System.tmp_dir!()

    argv =
      ~w(server start --port 4050 --bind 100.64.0.7 --path #{folder} --ports 4300-4310) ++
        ~w(--relay relay.example.com:4444 --relay-name studio --url https://studio.example.com)

    opts = started(argv)
    spec = CLI.login_spec(exe, opts, 4050)
    assert Login.set({:server, 4050}, true, spec)["service"] == "waiting"

    [^exe, "server", "start" | flags] = args(plist(ctx.dir, 4050))
    assert "--relay-name" in flags
    assert "--relay" in flags
    assert Enum.take(flags, 2) == ["--port", "4050"]
    assert Enum.take(flags, -2) == ["--home", Loopyard.home()]

    # What launchd will run parses to this very start (with port and home
    # written in): no second way of describing a server.
    again = started(["server", "start" | flags])
    assert CLI.login_spec(exe, again, 4050).flags == spec.flags
    assert changes() == [["/bin/launchctl", "enable", "gui/501/ai.loopyard.local-4050"]]
  end

  test "a development server (no packed program) refuses and writes nothing", ctx do
    report = Login.set({:server, 4040}, true, nil)

    assert report["error"] ==
             "This is a development server; start at login is for an installed Loopyard."

    assert changes() == []
    refute File.exists?(Path.join(ctx.dir, "ai.loopyard.local-4040.plist"))
  end

  test "server install and the page write the same agent, in either order", ctx do
    spec = CLI.login_spec(@bin, started(["--lan"]), 4040)

    Login.set({:server, 4040}, true, spec)
    from_page = plist(ctx.dir, 4040)
    :ok = Login.install({:server, 4040}, spec)
    assert plist(ctx.dir, 4040) == from_page
    assert Login.report({:server, 4040})["service"] == "on"

    # Installed first, then the page: on stays on, nothing loaded twice.
    Fake.set(calls: [])
    assert Login.set({:server, 4040}, true, spec)["service"] == "on"
    assert changes() == [["/bin/launchctl", "enable", "gui/501/ai.loopyard.local-4040"]]
  end

  test "two servers on one Mac, :4040 and :4050, have two agents", ctx do
    Login.set({:server, 4040}, true, CLI.login_spec(@bin, started(["--lan"]), 4040))

    Login.set(
      {:server, 4050},
      true,
      CLI.login_spec(@bin, started(~w(--port 4050 --home /tmp/other)), 4050)
    )

    assert args(plist(ctx.dir, 4040)) |> Enum.member?("4040")
    assert plist(ctx.dir, 4050) =~ "<string>ai.loopyard.local-4050</string>"
    assert Enum.take(args(plist(ctx.dir, 4050)), -2) == ["--home", Loopyard.home()]
  end
end
