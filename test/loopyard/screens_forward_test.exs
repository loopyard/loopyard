defmodule Loopyard.ScreensForwardTest do
  # A machine's screen in the system's own viewer on the machine the
  # person is at (`Loopyard.Screens.Forward`), end to end: the test
  # machine's real runner over TLS carries the screen from a stand-in for
  # Screen Sharing (`Loopyard.RfbStandIn`); the viewer's machine is this
  # server's own (a runner on the socket file, `:local`) or another
  # joined machine (a second runner over TLS), whose stand-in opener
  # (`FakeOpener`) only says the address, so no viewer ever starts here.
  # A plain TCP client plays Screen Sharing. Not async: one runner link
  # per VM, and the runner's system profile is the VM's.
  use Loopyard.Case, async: false

  import ExUnit.CaptureLog

  alias Loopyard.{RfbStandIn, RunnerLink, Screens, TestSession}
  alias Loopyard.Screens.Forward
  alias Loopyard.Wire.Shapes
  alias LoopyardRunner.{ScreenViewer, WireMeter}

  defmodule FakeOpener do
    @behaviour LoopyardRunner.Opener
    @impl true
    def available?, do: true

    @impl true
    def open(url) do
      case Application.get_env(:loopyard_runner, :fake_opener) do
        {pid, :fails} ->
          send(pid, {:viewer_opened, url})
          {:error, :no_app}

        pid when is_pid(pid) ->
          send(pid, {:viewer_opened, url})
          :ok
      end
    end
  end

  # A Mac whose viewer is the stand-in, and whose screen the test moves.
  defmodule Profile do
    @behaviour LoopyardRunner.Systems
    @impl true
    def abilities,
      do: %{
        "shell" => LoopyardRunner.Shell.Pty,
        "screen" => {:port, 5900},
        "screen-viewer" => {:viewer, Loopyard.ScreensForwardTest.FakeOpener}
      }

    @impl true
    def platform, do: LoopyardRunner.Systems.MacOS.platform()
    @impl true
    def needs, do: []
  end

  setup ctx do
    Application.put_env(:loopyard_runner, :system, Profile)
    Application.put_env(:loopyard_runner, :fake_opener, self())
    {port, pid} = RfbStandIn.start()
    Application.put_env(:loopyard_runner, :machine_ports, %{"screen" => port})
    LoopyardRunner.MachinePort.forget("screen")

    on_exit(fn ->
      Process.exit(pid, :kill)

      for key <- [:system, :fake_opener, :machine_ports, :screen_viewer_wait_ms],
          do: Application.delete_env(:loopyard_runner, key)

      LoopyardRunner.MachinePort.forget("screen")
    end)

    offers(ctx.machine.id, %{"screen" => "available", "screen-viewer" => "available"})
    {:ok, stand_in: pid}
  end

  defp offers(id, services) do
    Machines.learned(id, &Map.put(&1, "services", services))
    eventually(fn -> Machines.facts(id)["services"] == services end, "the services said")
  end

  defp owner_viewer do
    {person, device, _secret} = TestSession.device("Forward owner", "owner")
    {:person, person.id, device.id}
  end

  # The server's own machine, linked by a runner on the socket file, as
  # `loopyard runner start --socket` is: the viewer is this computer.
  defp here do
    start_supervised!(RunnerLink)
    on_exit(fn -> RunnerLink.forget_turned_away() end)
    machine = Machines.local()

    {:ok, client} =
      Tether.connect(
        transport: :local,
        path: RunnerLink.path(),
        secret: File.read!(Machines.local_token_file()),
        protocol: Shapes.protocol(),
        versions: Shapes.versions(),
        handler: LoopyardRunner.Link.Handler,
        hello: %{machine: machine.name, run: "run-#{System.unique_integer([:positive])}"},
        max_frame_bytes: Shapes.max_frame_bytes(),
        max_streams: Shapes.max_streams()
      )

    Process.unlink(client)
    on_exit(fn -> Process.exit(client, :kill) end)
    eventually(fn -> match?({:ok, %{status: :up}}, Tether.info(client)) end, "the link up")

    facts = %{"services" => LoopyardRunner.Abilities.offered(), "os" => "unix/darwin"}
    :ok = Tether.cast(client, {:hello, machine.name, Loopyard.Wire.version(), [], facts})
    eventually(fn -> Machines.attached?(machine.id) end, "the local runner attached")
    machine
  end

  # Another joined machine, over TLS, the person is at.
  defp other_machine do
    {machine, link} = joined("desk-#{System.unique_integer([:positive])}")
    start_supervised!({LoopyardRunner.Link, Keyword.put(link, :name, :desk_link)}, id: :desk)
    eventually(fn -> Machines.attached?(machine.id) end, "the desk attaching")
    on_exit(fn -> Machines.remove(machine.id) end)
    offers(machine.id, %{"screen" => "available", "screen-viewer" => "available"})
    machine
  end

  # The viewer was opened at `vnc://127.0.0.1:PORT`: the port.
  defp opened do
    assert_receive {:viewer_opened, "vnc://127.0.0.1:" <> port}, 15_000
    flush_stand_in()
    String.to_integer(port)
  end

  # What the runner's own look at the screen's port said (`Abilities`).
  defp flush_stand_in do
    receive do
      {:stand_in, _} -> flush_stand_in()
    after
      0 -> :ok
    end
  end

  defp connect(port),
    do: :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false], 5_000)

  defp recv(socket, n, acc \\ "") do
    if byte_size(acc) >= n do
      acc
    else
      case :gen_tcp.recv(socket, 0, 15_000) do
        {:ok, bytes} -> recv(socket, n, acc <> bytes)
        other -> flunk("ended #{inspect(other)} after #{byte_size(acc)} of #{n}")
      end
    end
  end

  defp told(id) do
    assert_receive {:screen_forward, ^id, said}, 20_000
    said
  end

  test "Screen Sharing on this computer reaches the machine's screen, bytes intact", ctx do
    at = here()
    assert {:ok, id} = Forward.start(ctx.machine.id, owner_viewer(), at.id)
    assert told(id) == :waiting
    port = opened()

    # Nothing is opened on the machine until the viewer connects.
    refute_received {:stand_in, :connected}
    {:ok, viewer} = connect(port)
    assert told(id) == :open
    assert_receive {:stand_in, :connected}, 5_000
    assert recv(viewer, 12) == RfbStandIn.banner()

    bytes = "RFB 003.889\n" <> :crypto.strong_rand_bytes(400_000) <> <<0, 255, 0>>
    :ok = :gen_tcp.send(viewer, bytes)
    assert recv(viewer, byte_size(bytes)) == bytes

    # One connection only: the listener closed when the first came.
    assert {:error, :econnrefused} = connect(port)
    assert Screens.count(ctx.machine.id) == 1
    assert ScreenViewer.open() == 1

    # Both streams are on the Wire with their bytes: the machine's Screen
    # and the viewer's Screen Sharing.
    for {machine, name} <- [{ctx.machine.id, "screen"}, {at.id, "screen-viewer"}] do
      eventually(fn ->
        peer = RunnerLink.peer(Machines.runner(machine))

        Enum.any?(WireMeter.streams(peer) || [], fn s ->
          s.kind == "service" and match?([^name | _], s.about) and s.in >= byte_size(bytes) and
            s.out >= byte_size(bytes)
        end)
      end)
    end

    # The person closes Screen Sharing: the screen ends, and with it the
    # machine's connection.
    :gen_tcp.close(viewer)
    assert told(id) == {:ended, :closed_there}
    assert_receive {:stand_in, :closed}, 5_000
    eventually(fn -> Screens.count(ctx.machine.id) == 0 end, "the screen closed")
    eventually(fn -> ScreenViewer.open() == 0 end, "the viewer's side closed")
  end

  test "another machine the person is at, over its own TLS link", ctx do
    desk = other_machine()
    assert {:ok, id} = Forward.start(ctx.machine.id, owner_viewer(), desk.id)
    assert told(id) == :waiting
    {:ok, viewer} = connect(opened())
    assert told(id) == :open
    assert recv(viewer, 12) == RfbStandIn.banner()
    word = "wombat-#{System.unique_integer([:positive])}"
    :ok = :gen_tcp.send(viewer, word)
    assert recv(viewer, byte_size(word)) == word

    # The gate closing (the switch turned off) ends it at once, and with
    # it Screen Sharing's connection there.
    :ok = Machines.set_screen(ctx.machine.id, false, owner())
    on_exit(fn -> Machines.set_screen(ctx.machine.id, true, owner()) end)
    assert told(id) == {:ended, :off}
    assert {:error, _} = :gen_tcp.recv(viewer, 0, 5_000)
    eventually(fn -> ScreenViewer.open() == 0 end, "the desk's side closed")
  end

  test "the listener is on loopback only", ctx do
    at = here()
    {:ok, id} = Forward.start(ctx.machine.id, owner_viewer(), at.id)
    port = opened()

    others =
      case :inet.getifaddrs() do
        {:ok, ifs} ->
          for {_, opts} <- ifs, {:addr, {a, _, _, _} = ip} <- opts, a != 127, do: ip

        _ ->
          []
      end

    for ip <- others do
      assert {:error, :econnrefused} =
               :gen_tcp.connect(ip, port, [:binary, active: false], 2_000)
    end

    {:ok, viewer} = connect(port)
    assert told(id) == :waiting
    assert told(id) == :open
    :gen_tcp.close(viewer)
  end

  test "nobody connecting within the wait ends it, and the machine is never asked", ctx do
    Application.put_env(:loopyard_runner, :screen_viewer_wait_ms, 300)
    at = here()
    {:ok, id} = Forward.start(ctx.machine.id, owner_viewer(), at.id)
    assert told(id) == :waiting
    port = opened()
    assert told(id) == {:refused, :viewer_expired}
    assert {:error, :econnrefused} = connect(port)
    refute_received {:stand_in, :connected}
    assert ScreenViewer.open() == 0
    assert Screens.words(:viewer_expired, "this Mac") =~ "within a minute"
  end

  test "the viewer not opening is said, and nothing waits", ctx do
    at = here()
    Application.put_env(:loopyard_runner, :fake_opener, {self(), :fails})
    {:ok, id} = Forward.start(ctx.machine.id, owner_viewer(), at.id)
    assert told(id) == :waiting
    port = opened()
    assert told(id) == {:refused, :viewer_not_opened}
    assert {:error, :econnrefused} = connect(port)
  end

  test "the gate: a member, the switch off, a machine that cannot show it, the count", ctx do
    at = here()
    {member, member_device, _} = TestSession.device("Forward member", "member")

    assert {:error, :not_owner} =
             Forward.start(ctx.machine.id, {:person, member.id, member_device.id}, at.id)

    assert {:error, :viewer_unknown} = Forward.start(ctx.machine.id, owner_viewer(), "nowhere")

    :ok = Machines.set_screen(ctx.machine.id, false, owner())
    assert {:error, :off} = Forward.start(ctx.machine.id, owner_viewer(), at.id)
    :ok = Machines.set_screen(ctx.machine.id, true, owner())

    offers(at.id, %{"screen-viewer" => "unsupported"})
    assert {:error, :viewer_unsupported} = Forward.start(ctx.machine.id, owner_viewer(), at.id)
    # A runner from before it says nothing of it: no.
    offers(at.id, %{"shell" => "available"})
    assert {:error, :viewer_unsupported} = Forward.start(ctx.machine.id, owner_viewer(), at.id)
    offers(at.id, %{"screen-viewer" => "available"})

    # Four open already (in pages): the fifth is refused before anything opens.
    viewer = owner_viewer()

    ids =
      for _ <- 1..Screens.max_per_machine() do
        {:ok, sid} = Screens.open(ctx.machine.id, viewer)
        sid
      end

    assert {:error, :busy} = Forward.start(ctx.machine.id, viewer, at.id)
    refute_received {:viewer_opened, _}
    Enum.each(ids, &Screens.close/1)
    eventually(fn -> Screens.count(ctx.machine.id) == 0 end)

    # Taken while the viewer waited: refused when it connects, and the
    # viewer's connection is cut.
    {:ok, id} = Forward.start(ctx.machine.id, viewer, at.id)
    port = opened()

    ids =
      for _ <- 1..Screens.max_per_machine() do
        {:ok, sid} = Screens.open(ctx.machine.id, viewer)
        sid
      end

    {:ok, socket} = connect(port)
    assert told(id) == :waiting
    assert told(id) == {:refused, :busy}
    assert {:error, _} = :gen_tcp.recv(socket, 0, 5_000)
    assert Screens.count(ctx.machine.id) == Screens.max_per_machine()
    Enum.each(ids, &Screens.close/1)
  end

  test "each one is logged with who and where, never a byte", ctx do
    at = here()
    word = "pangolin-#{System.unique_integer([:positive])}"
    level = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: level) end)

    log =
      capture_log([level: :info], fn ->
        {:ok, id} = Forward.start(ctx.machine.id, owner_viewer(), at.id)
        {:ok, viewer} = connect(opened())
        assert told(id) == :waiting
        assert told(id) == :open
        :ok = :gen_tcp.send(viewer, word)
        recv(viewer, 12 + byte_size(word))
        :gen_tcp.close(viewer)
        assert told(id) == {:ended, :closed_there}
        Process.sleep(200)
      end)

    assert log =~ ~r/screen sharing \S+ \(screen \S+\) for Forward owner .* at #{at.name}/
    assert log =~ ~r/screen sharing \S+ at #{at.name} \(#{at.id}\) ended after \d+s: closed_there/
    assert log =~ ~r/screen \S+ opened on #{ctx.machine.name}/
    refute log =~ word
    refute log =~ "RFB"
  end

  describe "which machine the person is at" do
    defp m(id, opts) do
      %{
        attached: Keyword.get(opts, :attached, true),
        machine: %{id: id, name: Keyword.get(opts, :name, id), local: id == "local"},
        facts: %{
          "services" => %{"screen-viewer" => Keyword.get(opts, :viewer, "available")},
          "seen_at" => opts[:seen_at]
        }
      }
    end

    @machines [
      %{
        attached: true,
        machine: %{id: "local", name: "Studio", local: true},
        facts: %{"services" => %{"screen-viewer" => "available"}}
      }
    ]

    test "this computer is the server's own" do
      seen = %{here: true, relayed: false, peer: {127, 0, 0, 1}, kind: "computer"}
      assert Screens.at(seen, @machines) == {:at, "local"}
      # An IPv4 loopback seen through IPv6 is the same.
      seen = %{seen | here: false, peer: {0, 0, 0, 0, 0, 0xFFFF, 0x7F00, 1}}
      assert Screens.at(seen, @machines) == {:at, "local"}
    end

    test "a machine is matched by the address its link comes from" do
      ms = @machines ++ [m("desk", seen_at: "192.168.1.20"), m("lab", seen_at: "192.168.1.30")]
      seen = %{here: false, relayed: false, peer: {192, 168, 1, 20}, kind: "computer"}
      assert Screens.at(seen, ms) == {:at, "desk"}

      # Two behind one address: the person picks.
      ms = ms ++ [m("attic", seen_at: "192.168.1.20")]
      assert Screens.at(seen, ms) == {:choose, ["attic", "desk"]}

      # An address no machine links from: none of them.
      assert Screens.at(%{seen | peer: {192, 168, 1, 99}}, ms) == :none
    end

    test "through the relay it cannot be told: every machine that can, the server's first" do
      ms = [m("desk", name: "Desk", seen_at: "10.0.0.2")] ++ @machines
      seen = %{here: false, relayed: true, peer: {127, 0, 0, 1}, kind: "computer"}
      assert Screens.at(seen, ms) == {:choose, ["local", "desk"]}
    end

    test "a phone, a tablet, or no machine that can show it: the page's own viewer" do
      seen = %{here: true, relayed: false, peer: {127, 0, 0, 1}, kind: "phone"}
      assert Screens.at(seen, @machines) == :none
      assert Screens.at(%{seen | kind: "tablet"}, @machines) == :none
      seen = %{seen | kind: "computer"}
      assert Screens.at(seen, [m("local", viewer: "unsupported")]) == :none
      assert Screens.at(seen, [m("local", attached: false)]) == :none
      assert Screens.at(seen, [m("desk", seen_at: "127.0.0.1")]) == :none
    end
  end
end
