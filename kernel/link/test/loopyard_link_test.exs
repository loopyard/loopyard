defmodule LoopyardLinkTest do
  # Loopyard's choices for `Keel.Link`: what it reads of the runner's
  # command line and folder, and the ways it dials. The link itself is
  # tested in `keel/mothership/test`; this one against the server's real
  # listeners is `Loopyard.KernelLinkSecurityTest`.
  use LoopyardLink.Case, async: true

  @pin "sha256//" <> Base.encode64(:binary.copy(<<7>>, 32))

  test "it reads where the server is and its key from the runner's own command line", %{
    home: home
  } do
    args = [
      "--url",
      "https://studio.local:4040",
      "--key",
      @pin,
      "--link",
      "10.0.0.5:4042",
      "--relay",
      "abc.loopyard.link:443",
      "--path",
      "/tmp",
      "--home",
      home,
      "--name",
      "m"
    ]

    set = LoopyardLink.settings(args, home)
    assert set.home == home
    assert {:ok, set.pin} == Loopyard.Pin.parse(@pin)
    assert set.link == {"10.0.0.5", 4042}
    assert set.relay == {"abc.loopyard.link", 443}
    assert set.server == "studio.local"
    refute set.local
  end

  # The join script says `--name="$name" … --join="$code"` so a name or a
  # code that begins with a dash is a value, not a flag. The kernel reads
  # the same line before the runner does, and must take it the same way.
  test "the join line, with a name and a code that begin with a dash", %{home: home} do
    args = [
      "--url",
      "https://10.0.0.5:4040",
      "--key",
      @pin,
      "--link",
      "10.0.0.5:4042",
      "--name=-mini",
      "--path",
      "/tmp",
      "--join=-Ab_c9",
      "--home",
      home
    ]

    set = LoopyardLink.settings(args, home)
    assert set.link == {"10.0.0.5", 4042}
    assert set.home == home
    assert set.pin
    # Still asking: no key, so no way yet.
    assert LoopyardLink.ways(set, self()) == []
  end

  test "what the runner kept, when the line does not say it", %{home: home} do
    File.write!(Path.join(home, "server-key"), @pin <> "\n")
    File.write!(Path.join(home, "relay"), "abc.loopyard.link:443\n")
    set = LoopyardLink.settings(["--home", home, "--path", "/tmp"], home)
    assert set.pin
    assert set.relay == {"abc.loopyard.link", 443}
    assert set.link == nil
  end

  test "a kept file that is a link, or too large, is not read", %{home: home} do
    other = Path.join(home, "elsewhere")
    File.write!(other, @pin)
    File.ln_s!(other, Path.join(home, "server-key"))
    File.write!(Path.join(home, "relay"), String.duplicate("x", 10_000))
    set = LoopyardLink.settings(["--home", home], home)
    assert set.pin == nil
    assert set.relay == nil
  end

  test "the ways: the kernel link beside the machine link, then the relay by its ALPN name", %{
    home: home
  } do
    set =
      LoopyardLink.settings(
        [
          "--home",
          home,
          "--key",
          @pin,
          "--link",
          "10.0.0.5:4042",
          "--relay",
          "r.example:443"
        ],
        home
      )

    # The runner makes the machine's key; the kernel only reads it.
    LoopyardLink.MachineKey.ensure(home)

    [{"10.0.0.5:4042", direct, within_ms: 15_000}, {"the relay", relayed, fallback: true}] =
      LoopyardLink.ways(set, self())

    assert direct[:transport] == :tls and relayed[:transport] == :tls
    assert {direct[:host], direct[:port]} == {"10.0.0.5", 4043}
    assert {relayed[:host], relayed[:port]} == {"r.example", 443}
    assert relayed[:socket][:alpn_advertised_protocols] == ["loopyard.kernel"]
    refute Keyword.has_key?(direct[:socket], :alpn_advertised_protocols)
  end

  test "every address the runner kept of the server is a way, the one that last worked first", %{
    home: home
  } do
    args = ["--home", home, "--key", @pin, "--link", "10.0.0.5:4042", "--relay", "r.example:443"]
    set = LoopyardLink.settings(args, home)
    LoopyardLink.MachineKey.ensure(home)
    at = fn ways -> for {name, way, _} <- ways, do: {name, way[:host], way[:port]} end

    # As the runner writes them (`LoopyardRunner.LinkAt`): read before
    # each dial, so a server that moved is found without a restart.
    File.write!(
      Path.join(home, "links"),
      "studio.tail.ts.net:4042\n10.0.0.5:4042\n[fe80::1]:4042\n"
    )

    assert at.(LoopyardLink.ways(set, self())) == [
             {"studio.tail.ts.net:4042", "studio.tail.ts.net", 4043},
             {"10.0.0.5:4042", "10.0.0.5", 4043},
             {"[fe80::1]:4042", "fe80::1", 4043},
             {"the relay", "r.example", 443}
           ]

    # The command line's is still tried, after those; what cannot be read
    # is left out; a file that is a link is not read.
    File.write!(Path.join(home, "links"), "192.168.1.9:5000\nnot an address\n")

    assert at.(LoopyardLink.ways(set, self())) == [
             {"192.168.1.9:5000", "192.168.1.9", 5001},
             {"10.0.0.5:4042", "10.0.0.5", 4043},
             {"the relay", "r.example", 443}
           ]

    File.write!(
      Path.join(home, "links"),
      Enum.map_join(1..20, &"10.1.1.#{&1}:4042\n")
    )

    assert length(LoopyardLink.ways(set, self())) == 9
    File.rm!(Path.join(home, "links"))
    File.ln_s!("/etc/hosts", Path.join(home, "links"))

    assert at.(LoopyardLink.ways(set, self())) == [
             {"10.0.0.5:4042", "10.0.0.5", 4043},
             {"the relay", "r.example", 443}
           ]

    # With no command line address at all, the kept ones are the ways.
    File.rm!(Path.join(home, "links"))
    File.write!(Path.join(home, "links"), "192.168.1.9:5000\n")
    bare = LoopyardLink.settings(["--home", home, "--key", @pin], home)
    assert at.(LoopyardLink.ways(bare, self())) == [{"192.168.1.9:5000", "192.168.1.9", 5001}]
  end

  test "before it is a machine it dials nothing, and makes no key", %{home: home} do
    set = LoopyardLink.settings(["--home", home, "--key", @pin, "--link", "h:1"], home)

    # No key yet: none is made here (one turned away must leave none).
    assert LoopyardLink.ways(set, self()) == []
    refute File.exists?(Path.join(home, "machine.pem"))

    # Still asking to join: the server would turn the key away.
    LoopyardLink.MachineKey.ensure(home)
    File.write!(Path.join(home, "asking.json"), "{}")
    assert LoopyardLink.ways(set, self()) == []

    # Allowed: it dials.
    File.rm!(Path.join(home, "asking.json"))
    assert [{"h:1", _, _}] = LoopyardLink.ways(set, self())
  end

  # The join line's runner makes the key, then asks over https, and writes
  # `asking.json` only once the server answers: in between, a kernel that
  # dialled would be turned away (seen on the first packed join of the
  # kernel and streams together). With `--join` it waits until the runner
  # keeps the server's name, which it does once allowed.
  test "started to join, it dials only once the runner says it was allowed", %{home: home} do
    set =
      LoopyardLink.settings(
        ["--home", home, "--key", @pin, "--link", "h:1", "--join=-Ab_c9"],
        home
      )

    LoopyardLink.MachineKey.ensure(home)
    assert LoopyardLink.ways(set, self()) == []

    File.write!(Path.join(home, "server-name"), "Studio")
    assert [{"h:1", _, _}] = LoopyardLink.ways(set, self())
  end

  test "the runner the server starts on its own machine dials nothing; nor one with no key", %{
    home: home
  } do
    assert LoopyardLink.ways(
             LoopyardLink.settings(
               [
                 "--home",
                 home,
                 "--socket",
                 "/tmp/s",
                 "--key",
                 @pin,
                 "--link",
                 "h:1"
               ],
               home
             ),
             self()
           ) == []

    assert LoopyardLink.ways(
             LoopyardLink.settings(["--home", home, "--link", "h:1"], home),
             self()
           ) ==
             []
  end

  # Keel waits out a key the server does not know (`unknown_ms:`, five
  # minutes by default); the kernel gives it the runner's words for it.
  test "a key the server does not know is said in the runner's words, asked again every five minutes",
       %{home: home} do
    args = ["--home", home, "--url", "https://studio.local:4040", "--key", @pin, "--link", "h:1"]
    opts = LoopyardLink.options(args, home)
    refute Keyword.has_key?(opts, :unknown_ms)
    said = opts[:not_known].(5 * 60_000)

    assert said ==
             "The Loopyard at studio.local does not know this Mac's key, so it is not let in: " <>
               "it was removed there, or that Loopyard was set up again. Asking again every " <>
               "5 minutes. To join it again, run the command from its Add a machine page on this Mac."

    # Once joined, by the name the runner kept for the server.
    File.write!(Path.join(home, "server-name"), "Studio\n")
    assert LoopyardLink.options(args, home)[:not_known].(5 * 60_000) =~ ~r/^Studio does not know/
  end

  # As the runner gives each address its share (`LoopyardRunner.Link`):
  # the relay is dialed after 15 s with up to three, 40 s with eight.
  test "each address has its share of the time, never too little for a handshake" do
    assert LoopyardLink.within(1) == 15_000
    assert LoopyardLink.within(2) == 7_500
    assert LoopyardLink.within(3) == 5_000
    assert LoopyardLink.within(8) == 5_000
  end

  test "an address keeps its name when the order of the kept ones changes", %{home: home} do
    LoopyardLink.MachineKey.ensure(home)
    set = LoopyardLink.settings(["--home", home, "--key", @pin], home)
    names = fn -> for {name, _, _} <- LoopyardLink.ways(set, self()), do: name end
    File.write!(Path.join(home, "links"), "a:1\nb:2\n")
    assert names.() == ["a:1", "b:2"]
    File.write!(Path.join(home, "links"), "b:2\na:1\n")
    assert names.() == ["b:2", "a:1"]
  end

  test "entered, the link runs under this layer, and goes with it", %{home: home} do
    {:ok, _} = Application.ensure_all_started(:loopyard_link)
    start_supervised!({Keel.Stack, store: Path.join(home, "layers"), seed: []})
    assert :ok = LoopyardLink.enter(%{args: ["--home", home], home: home})
    assert %{up: false, way: nil} = Keel.Link.info()
    :ok = Application.stop(:loopyard_link)
    refute Process.whereis(Keel.Link)
    assert Keel.Link.standing() == nil
  end

  test "two making the machine's key at once hold the same one", %{home: home} do
    keys =
      1..6
      |> Enum.map(fn _ -> Task.async(fn -> LoopyardLink.MachineKey.ensure(home) end) end)
      |> Enum.map(&Task.await/1)

    assert keys |> Enum.uniq() |> length() == 1
    assert {:ok, hd(keys)} == LoopyardLink.MachineKey.read(home)
  end
end
