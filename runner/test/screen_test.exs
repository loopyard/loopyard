defmodule LoopyardRunner.ScreenTest do
  # The machine's screen over a real Tether link the way the server opens
  # one, carried to a stand-in for Screen Sharing on this machine's
  # loopback: a listener that says the RFB banner Apple's says and echoes
  # what it is sent. `:machine_ports` points the name at it, as only tests
  # do. The screen is a named machine port (`LoopyardRunner.MachinePort`).
  use ExUnit.Case, async: false

  alias LoopyardRunner.{Abilities, CLI, MachinePort, WireMeter}
  alias Tether.Stream

  defmodule Mothership do
    @behaviour Tether.Handler
    @impl true
    def handle_cast(_message, _peer), do: :ok
  end

  defmodule NoSystem do
    @behaviour LoopyardRunner.Systems
    @impl true
    def abilities, do: %{}
    @impl true
    def platform, do: nil
    @impl true
    def needs, do: []
    @impl true
    def keeper, do: nil
  end

  defmodule MacLike do
    @behaviour LoopyardRunner.Systems
    @impl true
    def abilities, do: %{"screen" => {:port, 5900}}
    @impl true
    def platform, do: nil
    @impl true
    def needs, do: []
    @impl true
    def keeper, do: nil
  end

  setup do
    dir = Path.join(System.tmp_dir!(), "lyscr-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    Application.put_env(:loopyard_runner, :system, MacLike)
    # What another test's look at this Mac's own 5900 found is not this one's.
    MachinePort.forget("screen")

    on_exit(fn ->
      MachinePort.forget("screen")
      Application.delete_env(:loopyard_runner, :refused)
      Application.delete_env(:loopyard_runner, :system)
      Application.delete_env(:loopyard_runner, :machine_ports)
      File.rm_rf(dir)
    end)

    {:ok, dir: dir}
  end

  # A stand-in for Screen Sharing: the RFB banner, then an echo. Says
  # each connection it takes to the test.
  defp stand_in do
    test = self()
    {:ok, listener} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, port} = :inet.port(listener)

    pid =
      spawn(fn ->
        accept = fn accept ->
          case :gen_tcp.accept(listener) do
            {:ok, c} ->
              send(test, {:stand_in, :connected})
              :gen_tcp.send(c, "RFB 003.889\n")

              spawn(fn ->
                echo = fn echo ->
                  case :gen_tcp.recv(c, 0) do
                    {:ok, bytes} -> :gen_tcp.send(c, bytes) && echo.(echo)
                    _ -> send(test, {:stand_in, :closed})
                  end
                end

                echo.(echo)
              end)
              |> then(&:gen_tcp.controlling_process(c, &1))

              accept.(accept)

            _ ->
              :ok
          end
        end

        accept.(accept)
      end)

    :gen_tcp.controlling_process(listener, pid)
    on_exit(fn -> Process.exit(pid, :kill) end)
    {port, listener, pid}
  end

  defp link(ctx) do
    path = Path.join(ctx.dir, "l.sock")
    shapes = Loopyard.Wire.Shapes

    common = [
      transport: :local,
      path: path,
      secret: :crypto.strong_rand_bytes(32),
      protocol: shapes.protocol(),
      versions: shapes.versions(),
      max_streams: shapes.max_streams()
    ]

    {:ok, listener} =
      Tether.listen(
        common ++ [handler: Mothership, authenticate: fn hello -> {:ok, hello.machine, %{}} end]
      )

    on_exit(fn -> Tether.stop(listener) end)

    {:ok, client} =
      Tether.connect(
        common ++ [handler: LoopyardRunner.Link.Handler, hello: %{machine: "m"}, assigns: %{}]
      )

    on_exit(fn -> Tether.stop(client) end)
    assert wait_for(fn -> Tether.whereis(listener, "m") != nil end)
    Tether.whereis(listener, "m")
  end

  defp screen(server, id, params \\ %{}),
    do: Stream.open(server, {:service, "screen", id, params}, 10_000)

  defp read(stream, n, acc \\ "") do
    if byte_size(acc) >= n do
      acc
    else
      case Stream.recv(stream, 10_000) do
        {:ok, bytes} -> read(stream, n, acc <> bytes)
        other -> flunk("ended #{inspect(other)} after #{inspect(acc)}")
      end
    end
  end

  defp wait_for(fun, tries \\ 100) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(50) && wait_for(fun, tries - 1)
    end
  end

  test "macOS's screen is its port 5900, named in its profile; a test alone moves it" do
    Application.delete_env(:loopyard_runner, :machine_ports)
    darwin = LoopyardRunner.Systems.for_os({:unix, :darwin}).abilities()
    assert darwin["screen"] == {:port, 5900}
    assert MachinePort.port("screen", 5900) == 5900
  end

  test "a screen stream carries the service's bytes both ways, raw", ctx do
    {port, _, _} = stand_in()
    Application.put_env(:loopyard_runner, :machine_ports, %{"screen" => port})
    server = link(ctx)

    assert {:ok, stream} = screen(server, "s1")
    assert_receive {:stand_in, :connected}, 5_000
    assert read(stream, 12) == "RFB 003.889\n"

    # Every byte value goes through untouched.
    bytes = "RFB 003.008\n" <> :crypto.strong_rand_bytes(200_000) <> <<0, 255, 0>>
    :ok = Stream.send(stream, bytes)
    assert read(stream, byte_size(bytes)) == bytes

    assert wait_for(fn -> MachinePort.open("screen") == 1 end)

    Stream.reset(stream, :closed)
    assert_receive {:stand_in, :closed}, 5_000
    assert wait_for(fn -> MachinePort.open("screen") == 0 end)
  end

  test "the stream is on the Wire as Screen, its bytes counted", ctx do
    {port, _, _} = stand_in()
    Application.put_env(:loopyard_runner, :machine_ports, %{"screen" => port})
    server = link(ctx)
    {:ok, stream} = screen(server, "s-wire")
    _ = read(stream, 12)

    # What the Wire reads (`Tether.streams/1`, through the meter): its
    # kind is a service, named "screen" (the Wire says "Screen"), and the
    # id; the bytes each way are Tether's own count.
    tracked = fn ->
      for %{kind: "service", about: ["screen", "s-wire"]} = s <- WireMeter.streams(server) || [],
          do: s
    end

    assert wait_for(fn -> match?([%{in: got}] when got >= 12, tracked.()) end)
    Stream.reset(stream, :closed)
    assert wait_for(fn -> tracked.() == [] end)
  end

  test "the server cannot name a port, a host or anything else", ctx do
    {port, _, _} = stand_in()
    Application.put_env(:loopyard_runner, :machine_ports, %{"screen" => port})
    server = link(ctx)
    # What it knows of the service is fresh, so its calm check does not dial.
    assert Abilities.offered()["screen"] == "available"
    assert_receive {:stand_in, :connected}, 5_000

    for params <- [%{port: 22}, %{"port" => port}, %{host: "10.0.0.1"}, %{rows: 1, cols: 1}] do
      assert {:error, {:refused, :not_understood}} = screen(server, "bad", params)
    end

    refute_received {:stand_in, :connected}
    assert MachinePort.open("screen") == 0
  end

  test "off when nothing listens and available when something does, without a restart", ctx do
    {:ok, probe} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}])
    {:ok, free} = :inet.port(probe)
    :gen_tcp.close(probe)
    Application.put_env(:loopyard_runner, :machine_ports, %{"screen" => free})
    MachinePort.forget("screen")
    server = link(ctx)

    assert Abilities.offered()["screen"] == "off"
    assert {:error, {:refused, :off}} = screen(server, "o1")

    # Turned on at the Mac: the next open finds it, and says so after.
    {:ok, listener} =
      :gen_tcp.listen(free, [:binary, ip: {127, 0, 0, 1}, active: false, reuseaddr: true])

    spawn(fn ->
      {:ok, c} = :gen_tcp.accept(listener)
      :gen_tcp.send(c, "RFB 003.889\n")
      Process.sleep(2_000)
    end)

    assert {:ok, stream} = screen(server, "o2")
    assert read(stream, 12) == "RFB 003.889\n"
    assert Abilities.offered()["screen"] == "available"
    Stream.reset(stream, :closed)

    # Turned off again: the calm check finds it once what it knew is stale.
    :gen_tcp.close(listener)
    MachinePort.forget("screen")
    assert Abilities.offered()["screen"] == "off"
  end

  test "the machine's vitals say what it offers, so the server hears a change" do
    Application.put_env(:loopyard_runner, :machine_ports, %{"screen" => 1})
    MachinePort.forget("screen")
    {report, _} = LoopyardRunner.Vitals.report()
    assert report["services"]["screen"] == "off"
  end

  test "--no-screen refuses a screen whatever the server asks", ctx do
    {port, _, _} = stand_in()
    Application.put_env(:loopyard_runner, :machine_ports, %{"screen" => port})
    server = link(ctx)
    {:ok, opts} = CLI.parse(~w(--url https://s:4040 --path / --no-screen))
    assert CLI.refused(opts) == ["screen"]
    Application.put_env(:loopyard_runner, :refused, CLI.refused(opts))

    assert Abilities.offered()["screen"] == "refused"
    assert {:error, {:refused, :refused}} = screen(server, "r1")
    refute_received {:stand_in, :connected}
  end

  test "a system with no way of sharing its screen says so and refuses one", ctx do
    {port, _, _} = stand_in()
    Application.put_env(:loopyard_runner, :machine_ports, %{"screen" => port})
    Application.put_env(:loopyard_runner, :system, NoSystem)
    server = link(ctx)

    assert Abilities.offered()["screen"] == "unsupported"
    assert {:error, {:refused, :unsupported}} = screen(server, "u1")
    refute_received {:stand_in, :connected}

    assert LoopyardRunner.Systems.for_os({:unix, :linux}).abilities()["screen"] == nil
    assert LoopyardRunner.Systems.for_os({:win32, :nt}).abilities()["screen"] == nil
  end
end
