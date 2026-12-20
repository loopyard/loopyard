defmodule LoopyardKernelTest do
  # Loopyard's choices for Keel: where the kernel's files are, what it reads
  # of the runner's command line, and the ways it dials. Keel itself is
  # tested standing alone (`keel/test`); the kernel against the server's
  # real listeners is `Loopyard.KernelLinkSecurityTest`.
  use LoopyardKernel.Case, async: true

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

    set = LoopyardKernel.settings(args)
    assert set.home == home
    assert {:ok, set.pin} == Loopyard.Pin.parse(@pin)
    assert set.link == {"10.0.0.5", 4042}
    assert set.relay == {"abc.loopyard.link", 443}
    assert set.server == "studio.local"
    refute set.local
  end

  test "what the runner kept, when the line does not say it", %{home: home} do
    File.write!(Path.join(home, "server-key"), @pin <> "\n")
    File.write!(Path.join(home, "relay"), "abc.loopyard.link:443\n")
    set = LoopyardKernel.settings(["--home", home, "--path", "/tmp"])
    assert set.pin
    assert set.relay == {"abc.loopyard.link", 443}
    assert set.link == nil
  end

  test "a kept file that is a link, or too large, is not read", %{home: home} do
    other = Path.join(home, "elsewhere")
    File.write!(other, @pin)
    File.ln_s!(other, Path.join(home, "server-key"))
    File.write!(Path.join(home, "relay"), String.duplicate("x", 10_000))
    set = LoopyardKernel.settings(["--home", home])
    assert set.pin == nil
    assert set.relay == nil
  end

  test "the ways: the kernel link beside the machine link, then the relay by its ALPN name", %{
    home: home
  } do
    set =
      LoopyardKernel.settings([
        "--home",
        home,
        "--key",
        @pin,
        "--link",
        "10.0.0.5:4042",
        "--relay",
        "r.example:443"
      ])

    [direct: direct, relayed: relayed] = LoopyardKernel.ways(set, self())
    assert direct[:transport] == :tls and relayed[:transport] == :tls
    assert {direct[:host], direct[:port]} == {"10.0.0.5", 4043}
    assert {relayed[:host], relayed[:port]} == {"r.example", 443}
    assert relayed[:socket][:alpn_advertised_protocols] == ["loopyard.kernel"]
    refute Keyword.has_key?(direct[:socket], :alpn_advertised_protocols)
    # The key it shows was made in its folder, owner-only.
    assert File.stat!(Path.join(home, "machine.pem")).mode |> Bitwise.band(0o777) == 0o600
  end

  test "the runner the server starts on its own machine dials nothing; nor one with no key", %{
    home: home
  } do
    assert LoopyardKernel.ways(
             LoopyardKernel.settings([
               "--home",
               home,
               "--socket",
               "/tmp/s",
               "--key",
               @pin,
               "--link",
               "h:1"
             ]),
             self()
           ) == []

    assert LoopyardKernel.ways(LoopyardKernel.settings(["--home", home, "--link", "h:1"]), self()) ==
             []
  end

  test "the bundle is given the command line and nothing it must keep", %{home: home} do
    args = ["--home", home, "--key", @pin, "--link", "h:4042", "--path", "/tmp"]
    opts = LoopyardKernel.node_options(args)
    assert opts[:store] == Path.join(home, "kernel")
    assert opts[:protocol] == "loopyard.kernel"
    context = opts[:context].("hash")
    assert context == %{args: args, home: home}
    refute inspect(opts[:context].("h")) =~ "PRIVATE"
  end

  test "its build is the build a bundle cut from this checkout is for" do
    lib = fn app -> List.to_string(:code.lib_dir(app)) end

    needs = fn app ->
      case :file.consult(~c"#{:code.lib_dir(app)}/ebin/#{app}.app") do
        {:ok, [{:application, ^app, spec}]} -> Keyword.get(spec, :applications, [])
        _ -> :missing
      end
    end

    kernel = Keel.closure([:loopyard_kernel], needs)

    assert Keel.Bundle.build(lib, kernel, LoopyardKernel.exact()) ==
             LoopyardKernel.about()["build"]
  end
end
