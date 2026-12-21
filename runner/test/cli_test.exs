defmodule LoopyardRunner.CLITest do
  use ExUnit.Case, async: true

  alias LoopyardRunner.CLI

  @path ["--path", System.tmp_dir!()]

  test "a runner is told where its server is and what to call the machine" do
    assert {:ok, opts} =
             CLI.parse(~w(--url https://10.0.0.5:4040 --name studio --home /tmp/r) ++ @path)

    assert opts[:url] == "https://10.0.0.5:4040"
    assert opts[:name] == "studio"
    assert opts[:home] == "/tmp/r"
  end

  test "a code or a name that begins with a dash is taken as given with =" do
    assert {:ok, opts} =
             CLI.parse(
               [
                 "--url",
                 "https://10.0.0.5:4040",
                 "--link",
                 "10.0.0.5:4042",
                 "--name=-mini",
                 "--join=-Ab_c9"
               ] ++ @path
             )

    assert opts[:join] == "-Ab_c9"
    assert opts[:name] == "-mini"
  end

  test "a machine asking to join says what it waits for, the end of its key, and what to do" do
    key = %{certificate: Tether.Authority.new("loopyard machine").certificate, key: nil}
    pin = LoopyardRunner.MachineKey.pin(key)
    said = CLI.asking_words("studio", "Mac mini", key)
    assert said =~ ~s(Asking to join studio as "Mac mini".)
    assert said =~ "Allow it on studio, on a device where you are signed in: it shows there now."
    # The ending is there for a second look; the command is the check.
    refute said =~ "only if"
    assert said =~ "This Mac's key ends  " <> Loopyard.Pin.tail(pin)
    assert said =~ "carries on by itself"
    assert String.ends_with?(pin, Loopyard.Pin.tail(pin) <> "=")

    assert CLI.allowed_words("Mac mini", "studio") =~
             "Allowed. Mac mini is now a machine of studio."

    assert CLI.allowed_words("Mac mini", "studio") =~
             "Next: press Start an agent on Mac mini, where you allowed it."

    assert CLI.refused_words("studio") =~ "Not allowed. Nothing was added to studio"
    assert CLI.expired_words("studio") =~ "open studio's Add a machine page for a new command"
  end

  test "a refusal past the flags is one line; wrong flags come with the usage" do
    args = ~w(--url https://10.0.0.5:4040 --key sha256//x) ++ @path
    assert {:error, _} = CLI.parse(args)
    assert CLI.failed(args, "bad key") =~ "Usage"

    args = ~w(--url https://10.0.0.5:4040 --link 10.0.0.5:4042) ++ @path
    assert {:ok, _} = CLI.parse(args)
    said = "What answered there did not prove it holds the server's key."
    assert CLI.failed(args, said) == said
  end

  test "without an address there is nothing to dial" do
    assert {:error, text} = CLI.parse(~w(--name studio))
    assert text =~ "--url"
    assert {:error, _} = CLI.parse(~w(--url studio.local:4040))
  end

  test "a server on another machine is reached over https; plain http only on loopback" do
    assert {:error, text} = CLI.parse(~w(--url http://10.0.0.5:4040) ++ @path)
    assert text =~ "https://10.0.0.5:4040"
    assert {:ok, _} = CLI.parse(~w(--url http://127.0.0.1:4040) ++ @path)
    assert {:ok, _} = CLI.parse(~w(--url http://localhost:4040) ++ @path)
  end

  test "the server's key is taken as the Machines page writes it" do
    pin = "sha256//" <> Base.encode64(:crypto.strong_rand_bytes(32))
    assert {:ok, opts} = CLI.parse(~w(--url https://10.0.0.5:4040 --key #{pin}) ++ @path)
    assert opts[:key] == pin
    assert {:error, text} = CLI.parse(~w(--url https://10.0.0.5:4040 --key abc) ++ @path)
    assert text =~ "sha256//"
  end

  test "the key is kept from the first start, and a different one is refused" do
    dir = Path.join(System.tmp_dir!(), "runner-key-#{System.unique_integer([:positive])}")
    was = Application.get_env(:loopyard_runner, :state_dir)
    Application.put_env(:loopyard_runner, :state_dir, dir)

    on_exit(fn ->
      if was,
        do: Application.put_env(:loopyard_runner, :state_dir, was),
        else: Application.delete_env(:loopyard_runner, :state_dir)

      File.rm_rf(dir)
    end)

    first = "sha256//" <> Base.encode64(:crypto.strong_rand_bytes(32))
    other = "sha256//" <> Base.encode64(:crypto.strong_rand_bytes(32))

    assert {:ok, nil} = CLI.pin(nil)
    assert {:ok, ^first} = CLI.pin(first)
    assert {:ok, ^first} = CLI.pin(nil)
    assert {:ok, ^first} = CLI.pin(first)
    assert {:error, text} = CLI.pin(other)
    assert text =~ "server-key"
  end

  test "the join token is never an argument" do
    assert {:error, text} = CLI.parse(~w(--url https://10.0.0.5:4040 --token abc))
    assert text =~ "--token"
  end

  test "a word that is not a flag is refused, not ignored" do
    assert {:error, text} = CLI.parse(~w(--url https://10.0.0.5:4040 studio))
    assert text =~ "studio"
  end

  test "without a --path it does not start, and says what to give" do
    assert {:error, text} = CLI.parse(~w(--url https://10.0.0.5:4040))
    assert text =~ "--path ~/Projects" and text =~ "--path / for the whole machine"
  end

  test "each --path is made real and must be a folder that exists" do
    dir = Path.join(System.tmp_dir!(), "runner-cli-path-#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "a"))
    File.mkdir_p!(Path.join(dir, "b"))
    on_exit(fn -> File.rm_rf(dir) end)
    url = ~w(--url https://10.0.0.5:4040)

    assert {:ok, opts} =
             CLI.parse(url ++ ["--path", Path.join(dir, "a"), "--path", Path.join(dir, "b/../b")])

    assert opts[:path] == Enum.map(["a", "b"], &LoopyardRunner.Roots.real(Path.join(dir, &1)))
    assert {:error, text} = CLI.parse(url ++ ["--path", Path.join(dir, "c")])
    assert text =~ "no such folder"
  end

  test "a token file that is missing or empty says so" do
    dir = Path.join(System.tmp_dir!(), "runner-cli-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    empty = Path.join(dir, "empty")
    File.write!(empty, "\n")

    url = ~w(--url http://127.0.0.1:1 --socket #{dir}/link.sock) ++ @path
    assert {:error, text} = CLI.start(url ++ ["--token-file", Path.join(dir, "nowhere")])
    assert text =~ "Cannot read"
    assert {:error, text} = CLI.start(url ++ ["--token-file", empty])
    assert text =~ "is empty"
  end

  test "the machine link is an address and a port, and a join code needs it" do
    url = ~w(--url https://10.0.0.5:4040) ++ @path
    assert {:ok, opts} = CLI.parse(url ++ ~w(--link 10.0.0.5:4042))
    assert opts[:link] == {"10.0.0.5", 4042}
    assert {:ok, opts} = CLI.parse(url ++ ~w(--link [fe80::1]:4042))
    assert opts[:link] == {"fe80::1", 4042}
    assert {:error, text} = CLI.parse(url ++ ~w(--link 10.0.0.5))
    assert text =~ "HOST:PORT"
    assert {:error, text} = CLI.parse(url ++ ~w(--link 10.0.0.5:99999))
    assert text =~ "HOST:PORT"
    assert {:error, text} = CLI.parse(url ++ ~w(--join abc))
    assert text =~ "--link or --relay"

    # Through the relay alone, as a machine away from the server's network.
    assert {:ok, opts} = CLI.parse(url ++ ~w(--relay studio.loopyard.link:443 --join abc))
    assert opts[:relay] == {"studio.loopyard.link", 443}
    assert {:error, text} = CLI.parse(url ++ ~w(--relay studio.loopyard.link))
    assert text =~ "--relay HOST:PORT"
  end

  test "the relay's address is kept, and the server's word keeps it current" do
    dir = Path.join(System.tmp_dir!(), "runner-relay-#{System.unique_integer([:positive])}")
    was = Application.get_env(:loopyard_runner, :state_dir)

    on_exit(fn ->
      if was,
        do: Application.put_env(:loopyard_runner, :state_dir, was),
        else: Application.delete_env(:loopyard_runner, :state_dir)

      File.rm_rf(dir)
    end)

    pin = "sha256//" <> Base.encode64(:crypto.strong_rand_bytes(32))
    args = ~w(--url https://10.0.0.5:4040 --home #{dir} --key #{pin}) ++ @path

    # Nothing to reach it by: said.
    assert {:error, text} = CLI.prepare(args)
    assert text =~ "--link"

    # Given once, kept: a later start needs no --relay (and has not joined).
    assert {:gone, text} = CLI.prepare(args ++ ~w(--relay studio.loopyard.link:443))
    assert text =~ "not a machine of any Loopyard"
    assert LoopyardRunner.RelayAt.kept() == {"studio.loopyard.link", 443}
    assert {:gone, _} = CLI.prepare(args)

    # A later --relay without a code does not override what the server said.
    LoopyardRunner.RelayAt.keep("elsewhere.loopyard.link:443")
    CLI.prepare(args ++ ~w(--relay studio.loopyard.link:443))
    assert LoopyardRunner.RelayAt.kept() == {"elsewhere.loopyard.link", 443}
  end

  test "on the machine link a runner is its key: none yet says to join, and none is asked for" do
    dir = Path.join(System.tmp_dir!(), "runner-link-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(dir) end)
    pin = "sha256//" <> Base.encode64(:crypto.strong_rand_bytes(32))

    args =
      ~w(--url https://10.0.0.5:4040 --link 10.0.0.5:4042 --home #{dir} --key #{pin}) ++ @path

    # Gone, not failed: one kept going at login takes itself off rather
    # than being started again and again.
    assert {:gone, text} = CLI.prepare(args)
    assert text =~ "This Mac is not a machine of any Loopyard"

    # Without the server's key there is nothing to hold the link to.
    no_key = Path.join(dir, "no-key")
    args = ~w(--url https://10.0.0.5:4040 --link 10.0.0.5:4042 --home #{no_key}) ++ @path
    assert {:error, text} = CLI.prepare(args)
    assert text =~ "--key"
  end

  test "removed, it forgets its key and its request, and says what is left to remove" do
    dir = Path.join(System.tmp_dir!(), "runner-removed-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(dir) end)
    Application.put_env(:loopyard_runner, :state_dir, dir)
    on_exit(fn -> Application.delete_env(:loopyard_runner, :state_dir) end)

    LoopyardRunner.MachineKey.ensure()
    LoopyardRunner.Join.keep_server("Studio")
    assert LoopyardRunner.Join.server() == "Studio"

    said = CLI.removed("Studio")
    assert said =~ "Studio removed this Mac. Nothing of Loopyard runs here now"
    refute LoopyardRunner.MachineKey.exists?()
    assert said =~ "To remove what was installed:"
    assert said =~ "rm -r"
    refute said =~ "uninstall"
  end

  test "Tether's line for a refused dial is kept out of the runner's log; its others stay" do
    refused = %{
      meta: %{mfa: {Tether.Peer, :effect, 2}},
      msg: {:string, "tether: loopyard.wire: could not connect: the server did not accept"}
    }

    assert CLI.dial_line(refused, nil) == :stop
    other = %{refused | msg: {:string, "tether: loopyard.wire: refused a cast: :bad"}}
    assert CLI.dial_line(other, nil) == :ignore
    ours = %{refused | meta: %{mfa: {LoopyardRunner.Link, :say, 2}}}
    assert CLI.dial_line(ours, nil) == :ignore
  end

  test "a machine's key is made once, kept owner-only, and read back the same" do
    dir = Path.join(System.tmp_dir!(), "runner-mkey-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(dir) end)
    Application.put_env(:loopyard_runner, :state_dir, dir)
    on_exit(fn -> Application.delete_env(:loopyard_runner, :state_dir) end)

    refute LoopyardRunner.MachineKey.exists?()
    key = LoopyardRunner.MachineKey.ensure()
    assert LoopyardRunner.MachineKey.exists?()
    assert File.stat!(LoopyardRunner.MachineKey.file()).mode |> Bitwise.band(0o077) == 0
    assert {:ok, ^key} = LoopyardRunner.MachineKey.read()
    assert LoopyardRunner.MachineKey.ensure() == key
    assert {:ok, _} = Loopyard.Pin.parse(LoopyardRunner.MachineKey.pin(key))
  end

  test "start at login keeps what this start was told, without the spent code" do
    {:ok, opts} =
      CLI.parse(
        ~w(--url https://s.local:4040 --key sha256//#{String.duplicate("A", 43)}= --link [fd00::1]:4042 --join abc --name Studio --path /tmp)
      )

    flags = CLI.install_flags(opts, opts[:key])
    refute "--join" in flags
    assert ["--url", "https://s.local:4040", "--name", "Studio", "--home", _home | rest] = flags
    assert ["--key", "sha256//" <> _, "--link", "[fd00::1]:4042", "--path", _tmp] = rest
  end
end
