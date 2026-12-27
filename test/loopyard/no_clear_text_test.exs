defmodule Loopyard.NoClearTextTest do
  # So clear text cannot creep back onto a network link: every place in the
  # code that listens or dials is named here with why it is safe, and a new
  # one fails this test until it is looked at and added. Where a listener's
  # safety is what it does, the test that proves it is named beside it.
  use ExUnit.Case, async: true

  @root Path.expand("../..", __DIR__)
  @sources [
    "lib",
    "runner/lib",
    "kernel/lib",
    "kernel/link/lib",
    "keel/lib",
    "keel/link/lib",
    "keel/mothership/lib",
    "packages/relay/lib"
  ]

  @listens ~r/Tether\.Listener\.start_link|Tether\.connect\(|:gen_tcp\.listen|:ssl\.listen|Bandit\.start_link|\{Bandit,|ThousandIsland\.start_link|transport: :\w+/

  # file => what in it listens or dials, and why nothing crosses a network
  # in the clear.
  @known %{
    # Tether: the socket file (`:local`, a Unix socket that never leaves
    # the machine) and the two machine links (`:tls`, TLS 1.3 only):
    # MachineLinkSecurityTest reads their bytes.
    "lib/loopyard/runner_link.ex" => 6,
    "runner/lib/loopyard_runner/link.ex" => 3,
    # The kernel link (`:tls`, TLS 1.3 only), its two listeners and the
    # kernel's one way of dialling: KernelLinkSecurityTest reads their bytes.
    # Keel dials and listens only as its host says (its docs' examples
    # say `:tls`); the host here is Loopyard, above.
    "lib/loopyard/kernel_link.ex" => 4,
    "kernel/link/lib/loopyard_link.ex" => 1,
    "keel/link/lib/keel/link.ex" => 1,
    "keel/mothership/lib/keel/mothership.ex" => 2,
    # Forwarded ports: on a network address the door speaks only TLS
    # (Loopyard.PortsTest, "from another address the door speaks TLS");
    # plain http only from this machine. The other listen is loopback.
    "lib/loopyard/ports.ex" => 2,
    "lib/loopyard/ports/door.ex" => 1,
    # Remote access: the relayed web listener (TLS, loopback) and the
    # certificate authority's proof (TLS).
    "lib/loopyard/remote.ex" => 2,
    # Loopback and Unix sockets only: holding a port, one runner per folder,
    # a process's own port registry.
    "lib/loopyard/port_lock.ex" => 3,
    "runner/lib/loopyard_runner/single.ex" => 1,
    "runner/lib/loopyard_runner/ports.ex" => 1,
    # Screen in Screen Sharing: one connection, on 127.0.0.1 only, for a
    # minute; its bytes go on over the machine link above
    # (ScreensForwardTest, "the listener is on loopback only").
    "runner/lib/loopyard_runner/screen_viewer.ex" => 1,
    # `loopyard shell`: a Unix socket in the server's home (0600), and only
    # this Mac's own user is answered (TerminalsTest, "this Mac's command
    # line"). The shell's bytes go on to the machine over the links above.
    "lib/loopyard/terminals/local.ex" => 1,
    # `loopyard server take`: the same kind of socket, held to the same user
    # (Loopyard.LocalPeer); it takes the name of a build on this disk.
    "lib/loopyard/deploy.ex" => 1,
    # Whether a port is free: opened and closed at once.
    "lib/loopyard/application.ex" => 1,
    # The plain-http guide: one page, no cookie (MachineLinkSecurityTest,
    # "the plain-http guide").
    "lib/loopyard_web/guide.ex" => 1
  }

  test "every listener and dialer is one whose safety is known" do
    found =
      for dir <- @sources,
          file <- Path.wildcard(Path.join([@root, dir, "**", "*.ex"])),
          count = file |> File.read!() |> then(&Regex.scan(@listens, &1)) |> length(),
          count > 0,
          into: %{},
          do: {Path.relative_to(file, @root), count}

    assert found == @known,
           "a listener or dialer changed: check it speaks TLS off this machine, then update @known"
  end

  test "the machine links are TLS, and only the socket file is not" do
    source = File.read!(Path.join(@root, "lib/loopyard/runner_link.ex"))
    assert length(Regex.scan(~r/transport: :tls/, source)) == 2
    assert length(Regex.scan(~r/transport: :local/, source)) == 1

    runner = File.read!(Path.join(@root, "runner/lib/loopyard_runner/link.ex"))
    assert length(Regex.scan(~r/transport: :tls/, runner)) == 1
    assert length(Regex.scan(~r/transport: :local/, runner)) == 1
    refute runner =~ "transport: :tcp"
    refute source =~ "transport: :tcp"
  end

  test "the kernel link is TLS, and nothing else" do
    server = File.read!(Path.join(@root, "lib/loopyard/kernel_link.ex"))
    kernel = File.read!(Path.join(@root, "kernel/link/lib/loopyard_link.ex"))
    assert length(Regex.scan(~r/transport: :\w+/, server)) == 2
    assert length(Regex.scan(~r/transport: :tls/, server)) == 2
    assert length(Regex.scan(~r/transport: :\w+/, kernel)) == 1
    assert length(Regex.scan(~r/transport: :tls/, kernel)) == 1
  end

  test "on a network address, plain http listens on loopback only" do
    for ip <- [{10, 0, 1, 77}, {0, 0, 0, 0}, {0, 0, 0, 0, 0, 0, 0, 0}] do
      listeners = Loopyard.Application.listeners(ip, 4040)
      assert listeners[:http][:ip] in [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}]
      assert listeners[:https][:ip] == ip
      assert listeners[:https][:certfile]
      # The web listener's TLS is TLS 1.3 alone, as the machine link's,
      # the kernel link's and a forwarded port's are (each refuses a 1.2
      # client in its own test).
      assert {:ok, tls} = Plug.SSL.configure(listeners[:https])
      assert tls[:versions] == [:"tlsv1.3"]
    end
  end
end
