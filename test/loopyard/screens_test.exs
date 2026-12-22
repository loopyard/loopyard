defmodule Loopyard.ScreensTest do
  # A machine's screen for an owner, end to end: the test machine's real
  # runner linked over TLS from inside this VM, carrying the stream to a
  # stand-in for Screen Sharing on this Mac's loopback
  # (`Loopyard.RfbStandIn`), and the server's gate (`Loopyard.Screens`).
  # Not async: one runner link per VM.
  use Loopyard.Case, async: false

  import ExUnit.CaptureLog

  alias Loopyard.{People, RecordingProxy, RfbStandIn, Screens, TestSession}

  setup do
    {port, pid} = RfbStandIn.start()
    Application.put_env(:loopyard_runner, :machine_ports, %{"screen" => port})
    LoopyardRunner.MachinePort.forget("screen")

    on_exit(fn ->
      Process.exit(pid, :kill)
      Application.delete_env(:loopyard_runner, :machine_ports)
      Application.delete_env(:loopyard_runner, :refused)
      LoopyardRunner.MachinePort.forget("screen")
    end)

    {:ok, stand_in: pid, stand_in_port: port}
  end

  defp owner_viewer do
    {person, device, _secret} = TestSession.device("Screen owner", "owner")
    {{:person, person.id, device.id}, person, device}
  end

  defp member_viewer do
    {person, device, _secret} = TestSession.device("Screen member", "member")
    {:person, person.id, device.id}
  end

  # What screen `id` passes on until there are `n` bytes (taken as passed).
  defp read(id, n, acc \\ "") do
    if byte_size(acc) >= n do
      acc
    else
      receive do
        {:screen, ^id, {:data, bytes}} ->
          Screens.taken(id, byte_size(bytes))
          read(id, n, acc <> bytes)

        {:screen, ^id, other} ->
          flunk("ended (#{inspect(other)}) after #{inspect(acc)}")
      after
        15_000 -> flunk("only #{byte_size(acc)} of #{n} bytes")
      end
    end
  end

  defp ended(id) do
    receive do
      {:screen, ^id, {:data, bytes}} ->
        Screens.taken(id, byte_size(bytes))
        ended(id)

      {:screen, ^id, {:ended, reason}} ->
        reason
    after
      15_000 -> flunk("screen #{id} never ended")
    end
  end

  defp flush_stand_in do
    receive do
      {:stand_in, _} -> flush_stand_in()
    after
      0 -> :ok
    end
  end

  test "an owner gets the machine's screen service, raw bytes both ways", ctx do
    {viewer, _, _} = owner_viewer()
    assert {:ok, id} = Screens.open(ctx.machine.id, viewer)
    assert read(id, 12) == RfbStandIn.banner()

    bytes = "RFB 003.008\n" <> :crypto.strong_rand_bytes(300_000) <> <<0, 255>>
    Screens.input(id, bytes)
    assert read(id, byte_size(bytes)) == bytes

    # Both ends of the stream (this VM holds the server and the machine)
    # are on the Wire, as the machine page's Wire reads them
    # (`Tether.streams/1`, through `WireMeter.streams/1`): a "screen"
    # service (the page says "Screen"), its bytes counted each way.
    screens = fn ->
      peer = Loopyard.RunnerLink.peer(Machines.runner(ctx.machine.id))
      client = :sys.get_state(LoopyardRunner.Link).peer

      for p <- [peer, client],
          %{kind: "service", about: ["screen" | _]} = s <-
            LoopyardRunner.WireMeter.streams(p) || [],
          do: {s.in, s.out}
    end

    eventually(fn ->
      match?([_, _], screens.()) and
        Enum.all?(screens.(), fn {i, o} -> i >= byte_size(bytes) and o >= byte_size(bytes) end)
    end)

    flush_stand_in()
    Screens.close(id)
    assert_receive {:stand_in, :closed}, 5_000
    eventually(fn -> Screens.count(ctx.machine.id) == 0 end)
    eventually(fn -> screens.() == [] end)
  end

  test "a member, an unknown machine, a signed-out device and the switch off are refused", ctx do
    assert {:error, :not_owner} = Screens.open(ctx.machine.id, member_viewer())

    {viewer, person, _} = owner_viewer()
    assert {:error, :unknown_machine} = Screens.open("nope", viewer)
    assert {:error, :signed_out} = Screens.open(ctx.machine.id, {:person, person.id, "gone"})

    :ok = Machines.set_screen(ctx.machine.id, false, person)
    on_exit(fn -> Machines.set_screen(ctx.machine.id, true, owner()) end)
    assert {:error, :off} = Screens.open(ctx.machine.id, viewer)
    assert Screens.count(ctx.machine.id) == 0

    # Only an owner turns it on again, and the terminal's switch is its own.
    assert Machines.get(ctx.machine.id).terminal == true
    {member, _, _} = TestSession.device("Screen member", "member")
    assert {:error, _} = Machines.set_screen(ctx.machine.id, true, member)
    :ok = Machines.set_screen(ctx.machine.id, true, person)
    assert {:ok, id} = Screens.open(ctx.machine.id, viewer)
    Screens.close(id)
  end

  test "turning the switch off ends an open screen at once", ctx do
    {viewer, person, _} = owner_viewer()
    {:ok, id} = Screens.open(ctx.machine.id, viewer)
    read(id, 12)
    flush_stand_in()

    :ok = Machines.set_screen(ctx.machine.id, false, person)
    on_exit(fn -> Machines.set_screen(ctx.machine.id, true, owner()) end)
    assert ended(id) == :off
    assert_receive {:stand_in, :closed}, 5_000
  end

  test "signing the device out ends it", ctx do
    {viewer, _person, device} = owner_viewer()
    {:ok, id} = Screens.open(ctx.machine.id, viewer)
    read(id, 12)
    People.remove_device(device.id)
    assert ended(id) == :signed_out
  end

  test "removing the machine ends its screens", ctx do
    {viewer, _, _} = owner_viewer()
    {:ok, id} = Screens.open(ctx.machine.id, viewer)
    read(id, 12)
    Machines.remove(ctx.machine.id)
    assert ended(id) in [:removed, :link, :offline]
  end

  test "the viewer going ends it at once: no grace", ctx do
    {viewer, _, _} = owner_viewer()
    test = self()

    holder =
      spawn(fn ->
        {:ok, id} = Screens.open(ctx.machine.id, viewer)
        send(test, {:id, id})
        Process.sleep(:infinity)
      end)

    assert_receive {:id, _id}, 20_000
    flush_stand_in()
    Process.exit(holder, :kill)
    assert_receive {:stand_in, :closed}, 5_000
    eventually(fn -> Screens.count(ctx.machine.id) == 0 end)
  end

  test "no more than four are open on a machine at once", ctx do
    {viewer, _, _} = owner_viewer()
    assert Screens.max_per_machine() == 4

    ids =
      for _ <- 1..4 do
        {:ok, id} = Screens.open(ctx.machine.id, viewer)
        id
      end

    assert {:error, :busy} = Screens.open(ctx.machine.id, viewer)
    Screens.close(hd(ids))
    eventually(fn -> Screens.count(ctx.machine.id) < 4 end, "a place free")
    assert {:ok, id} = Screens.open(ctx.machine.id, viewer)
    Enum.each([id | tl(ids)], &Screens.close/1)
  end

  test "each open and end is logged with who, where and how long, never a byte", ctx do
    {viewer, _, _} = owner_viewer()
    word = "pangolin-#{System.unique_integer([:positive])}"

    level = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: level) end)

    log =
      capture_log([level: :info], fn ->
        {:ok, id} = Screens.open(ctx.machine.id, viewer)
        Screens.input(id, word)
        read(id, 12 + byte_size(word))
        Screens.close(id)
        eventually(fn -> Screens.count(ctx.machine.id) == 0 end)
        assert {:error, :not_owner} = Screens.open(ctx.machine.id, member_viewer())
        Process.sleep(100)
      end)

    assert log =~
             ~r/screen \S+ opened on #{ctx.machine.name} \(#{ctx.machine.id}\) by Screen owner/

    assert log =~ ~r/screen \S+ on #{ctx.machine.name} .* ended after \d+s: closed/
    assert log =~ ~r/screen refused on #{ctx.machine.name} .* for Screen member .*: not_owner/
    refute log =~ word
    refute log =~ "RFB"
  end

  test "Screen Sharing off on the Mac is said, and turning it on works without a restart",
       ctx do
    {viewer, _, _} = owner_viewer()
    Process.exit(ctx.stand_in, :kill)
    Process.sleep(50)
    LoopyardRunner.MachinePort.forget("screen")

    assert {:error, :screen_off} = Screens.open(ctx.machine.id, viewer)
    eventually(fn -> Screens.service(ctx.machine.id) == "off" end, "the page told it is off")
    assert Screens.words(:screen_off, "Studio") =~ "System Settings, General, Sharing"

    # Turned on at that Mac: the next open finds it, and the page hears so.
    {:ok, listener} =
      :gen_tcp.listen(ctx.stand_in_port, [:binary, ip: {127, 0, 0, 1}, reuseaddr: true])

    spawn(fn ->
      {:ok, c} = :gen_tcp.accept(listener)
      :gen_tcp.send(c, RfbStandIn.banner())
      Process.sleep(5_000)
    end)

    assert {:ok, id} = Screens.open(ctx.machine.id, viewer)
    assert read(id, 12) == RfbStandIn.banner()
    eventually(fn -> Screens.service(ctx.machine.id) == "available" end)
    Screens.close(id)
    :gen_tcp.close(listener)
  end

  test "the machine's report of a change is heard without a new hello", ctx do
    eventually(fn -> is_map(Machines.facts(ctx.machine.id)["services"]) end)
    report = %{"services" => %{"shell" => "available", "screen" => "off"}}
    Machines.vitals(ctx.machine.id, report)
    eventually(fn -> Screens.service(ctx.machine.id) == "off" end)

    Machines.vitals(ctx.machine.id, %{"services" => %{"screen" => "available", "shell" => 1}})
    Process.sleep(100)
    assert Screens.service(ctx.machine.id) == "off"
  end

  test "a machine that says it has no screen, or was set up without one, is refused", ctx do
    {viewer, _, _} = owner_viewer()

    for {said, reason} <- [{"unsupported", :unsupported}, {"refused", :refused_here}] do
      Machines.learned(ctx.machine.id, &Map.put(&1, "services", %{"screen" => said}))
      eventually(fn -> Screens.service(ctx.machine.id) == said end)
      assert {:error, ^reason} = Screens.open(ctx.machine.id, viewer)
    end
  end

  test "a machine started with --no-screen refuses it itself, whatever the server says", ctx do
    {viewer, _, _} = owner_viewer()
    Machines.learned(ctx.machine.id, &Map.put(&1, "services", %{"screen" => "available"}))
    eventually(fn -> Screens.service(ctx.machine.id) == "available" end)
    flush_stand_in()
    Application.put_env(:loopyard_runner, :refused, ["screen"])
    assert {:error, :refused_here} = Screens.open(ctx.machine.id, viewer)
    refute_received {:stand_in, :connected}
  end

  test "the machine reports what it offers in its facts", ctx do
    eventually(fn -> is_map(Machines.facts(ctx.machine.id)["services"]) end)
    assert Machines.facts(ctx.machine.id)["services"]["screen"] in ["available", "off"]
  end

  test "nothing that passes crosses the machine link in the clear", ctx do
    word = "quokka-#{System.unique_integer([:positive])}"
    stop_supervised!(LoopyardRunner.Link)
    {machine, link} = joined("wire-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(machine.id) end)

    proxy =
      start_supervised!({RecordingProxy, {"127.0.0.1", Loopyard.RunnerLink.link_port()}},
        id: :proxy
      )

    opts = Keyword.put(link, :link, RecordingProxy.address(proxy))
    start_supervised!({LoopyardRunner.Link, opts}, id: :wired)
    eventually(fn -> Machines.attached?(machine.id) end, "the wired machine attaching")
    _ = ctx

    {viewer, _, _} = owner_viewer()
    {:ok, id} = Screens.open(machine.id, viewer)
    Screens.input(id, word)
    assert read(id, 12 + byte_size(word)) == RfbStandIn.banner() <> word
    Screens.close(id)
    eventually(fn -> Screens.count(machine.id) == 0 end)

    %{up: up, down: down} = RecordingProxy.bytes(proxy)
    assert byte_size(up) > 1_000 and byte_size(down) > 1_000

    for {way, bytes} <- [up: up, down: down] do
      refute String.contains?(bytes, word), "the word crossed #{way} in the clear"
      refute String.contains?(bytes, "RFB 003"), "the banner crossed #{way} in the clear"
    end
  end
end
