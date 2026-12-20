defmodule Loopyard.CLITest do
  use ExUnit.Case, async: true

  alias Loopyard.CLI

  test "with no command at all, as under mix or the tests, it serves with its defaults" do
    assert CLI.parse(nil) == {:server, []}
  end

  test "the command alone is the server, and takes its flags at once" do
    assert CLI.parse([]) == {:server, []}
    assert {:server, opts} = CLI.parse(~w(--lan --port 8080))
    assert opts[:lan] and opts[:port] == 8080
    assert {:error, _} = CLI.parse(~w(--prot 8080))
  end

  test "asking for help explains itself" do
    assert CLI.parse(["help"]) == :help
    assert CLI.parse(["--help"]) == :help
    assert CLI.parse(["version"]) == :version
    assert CLI.usage() =~ "loopyard server start"
  end

  test "server start takes where to listen and where to keep things" do
    assert {:server, opts} =
             CLI.parse(~w(server start --port 8080 --bind 100.64.0.7 --home /tmp/yard))

    assert opts[:port] == 8080
    assert opts[:bind] == "100.64.0.7"
    assert {:server, lan} = CLI.parse(~w(server start --lan --port 8080))
    assert lan[:lan] and lan[:port] == 8080
    assert opts[:home] == "/tmp/yard"
    assert CLI.parse(~w(server start)) == {:server, []}
  end

  test "behind a proxy it is told the address people open it at" do
    assert {:server, opts} = CLI.parse(~w(server start --url https://yard.example.com/))
    assert opts[:url] == "https://yard.example.com/"
    assert CLI.origin("https://yard.example.com/") == {:ok, "https://yard.example.com"}
    assert CLI.origin("http://yard.example.com:8443/x") == {:ok, "http://yard.example.com:8443"}
    assert {:error, text} = CLI.parse(~w(server start --url yard.example.com))
    assert text =~ "--url"
  end

  test "a flag it does not know, a bad port or a bad address is said, not guessed at" do
    assert {:error, text} = CLI.parse(~w(server start --prot 8080))
    assert text =~ "--prot"
    assert {:error, text} = CLI.parse(~w(server start --port 0))
    assert text =~ "--port"
    assert {:error, text} = CLI.parse(~w(server start --bind my-mac.local))
    assert text =~ "IP address"
    assert {:error, text} = CLI.parse(~w(server start now))
    assert text =~ "now"
    assert {:error, text} = CLI.parse(~w(serve))
    assert text =~ "serve"
    assert {:error, _} = CLI.parse(~w(server))
  end

  test "server start and install take the folders agents may be started in, made real" do
    dir = Path.join(System.tmp_dir!(), "cli-path-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "a"))
    File.mkdir_p!(Path.join(dir, "b"))
    on_exit(fn -> File.rm_rf(dir) end)
    [a, b] = Enum.map(["a", "b"], &LoopyardRunner.Roots.real(Path.join(dir, &1)))

    assert {:server, opts} =
             CLI.parse(["server", "start", "--path", Path.join(dir, "a"), "--path", dir <> "/b/"])

    assert Keyword.get_values(opts, :path) == [a, b]
    assert CLI.runner_paths(opts) == [a, b]
    assert {:install, opts} = CLI.parse(["server", "install", "--path", Path.join(dir, "a")])
    assert Keyword.get_values(opts, :path) == [a]

    assert {:error, text} = CLI.parse(["server", "start", "--path", Path.join(dir, "c")])
    assert text =~ "no such folder"
  end

  test "with no --path the runner beside the server may start agents anywhere in the home folder" do
    assert CLI.runner_paths([]) == [LoopyardRunner.Roots.real(System.user_home())]
    assert CLI.usage() =~ "--path DIR"
    refute CLI.usage() =~ "\u2014"
  end

  test "there is no password to give; a sign-in link is asked for on the server's machine" do
    assert {:error, text} = CLI.parse(~w(server start --password hunter22))
    assert text =~ "--password"
    assert {:error, _} = CLI.parse(~w(server password))
    assert {:link, []} = CLI.parse(~w(server link))
    assert {:open, []} = CLI.parse(~w(open))
    assert {:open, [home: "/tmp/x"]} = CLI.parse(~w(open --home /tmp/x))
    assert {:link, [port: 4141]} = CLI.parse(~w(server link --port 4141))

    assert {:runner_install, ["--url", "https://a:1"]} =
             CLI.parse(~w(runner install --url https://a:1))

    assert :runner_uninstall = CLI.parse(~w(runner uninstall))
  end

  test "server install takes the flags of server start; uninstall says which server" do
    assert CLI.parse(~w(server install --port 4141)) == {:install, [port: 4141]}
    assert {:error, _} = CLI.parse(~w(server install --agents))
    assert CLI.parse(~w(server uninstall)) == {:uninstall, []}

    assert CLI.parse(~w(server uninstall --port 4050 --home /tmp/y)) ==
             {:uninstall, [port: 4050, home: "/tmp/y"]}

    assert {:error, _} = CLI.parse(~w(server uninstall --lan))
  end

  test "the launchd agent runs server start with its flags, kept alive, and escapes what it is given" do
    plist =
      LoopyardRunner.Login.plist(
        "/Users/a&b/bin/loopyard",
        ["--port", "4141"],
        "/usr/bin:/bin",
        "/tmp/l.log",
        "ai.loopyard.local-4141"
      )

    assert plist =~
             "<string>/Users/a&amp;b/bin/loopyard</string>\n    <string>server</string>\n    <string>start</string>\n    <string>--port</string>\n    <string>4141</string>"

    assert plist =~ "<key>KeepAlive</key>\n  <true/>"
    assert plist =~ "<key>RunAtLoad</key>\n  <true/>"
    assert plist =~ "<string>/usr/bin:/bin</string>"
    refute plist =~ "a&b"
  end

  test "server stop says which home, and whether the agents go too" do
    assert CLI.parse(~w(server stop)) == {:stop, []}

    assert CLI.parse(~w(server stop --agents --home /tmp/yard)) ==
             {:stop, [agents: true, home: "/tmp/yard"]}
  end

  test "runner start hands its flags to the runner" do
    assert CLI.parse(~w(runner start --url http://10.0.0.5:4040)) ==
             {:runner, ~w(--url http://10.0.0.5:4040)}
  end

  test "only an address other than this machine's own lets other machines in" do
    refute CLI.exposed?({127, 0, 0, 1})
    refute CLI.exposed?({0, 0, 0, 0, 0, 0, 0, 1})
    assert CLI.exposed?({0, 0, 0, 0})
    assert CLI.exposed?({100, 64, 0, 7})
  end

  test "it says where to open it" do
    assert CLI.addresses({127, 0, 0, 1}, 4040) == ["http://localhost:4040"]
    assert CLI.addresses({100, 64, 0, 7}, 8080) == ["https://100.64.0.7:8080"]
    assert ["http://localhost:4040" | _] = CLI.addresses({0, 0, 0, 0}, 4040)
  end

  test "started where it is already running, it says where it is and how to get in" do
    said = Loopyard.Application.already_running()
    assert said =~ "already running on this machine"
    assert said =~ ~r/Address   http:\/\/localhost:\d+/
    assert said =~ "Records   " <> Loopyard.home()
    assert said =~ ~r/ help\b/
    assert said =~ ~r/signed in.*\n.* open\b/

    assert Enum.all?(
             String.split(said, "\n"),
             &(String.length(&1) <= 75 or &1 =~ Loopyard.home())
           )

    assert said =~ "server stop"
  end
end
