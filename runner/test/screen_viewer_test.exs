defmodule LoopyardRunner.ScreenViewerTest do
  # Another machine's screen shown here (`LoopyardRunner.ScreenViewer`),
  # over a real Tether link the way the server opens one: the runner
  # listens on its loopback, opens the system's viewer (here a stand-in
  # opener that only says the address), and accepts once that one
  # connection came. A plain TCP client plays Screen Sharing.
  use ExUnit.Case, async: false

  alias LoopyardRunner.{Abilities, ScreenViewer, Systems}
  alias Tether.Stream

  defmodule Mothership do
    @behaviour Tether.Handler
    @impl true
    def handle_cast(_message, _peer), do: :ok
  end

  defmodule Opener do
    @behaviour LoopyardRunner.Opener
    @impl true
    def available?, do: Application.get_env(:loopyard_runner, :test_opener_there, true)

    @impl true
    def open(url) do
      send(Application.fetch_env!(:loopyard_runner, :test_opener), {:opened, url})
      :ok
    end
  end

  defmodule Profile do
    @behaviour LoopyardRunner.Systems
    @impl true
    def abilities, do: %{"screen-viewer" => {:viewer, LoopyardRunner.ScreenViewerTest.Opener}}
    @impl true
    def platform, do: nil
    @impl true
    def needs, do: []
  end

  setup do
    dir = Path.join(System.tmp_dir!(), "lyview-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    Application.put_env(:loopyard_runner, :system, Profile)
    Application.put_env(:loopyard_runner, :test_opener, self())

    on_exit(fn ->
      for key <- [:system, :test_opener, :test_opener_there, :screen_viewer_wait_ms],
          do: Application.delete_env(:loopyard_runner, key)

      File.rm_rf(dir)
    end)

    {:ok, dir: dir}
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

  # Opened as the server does, in a task: the answer comes once the
  # viewer connected (or could not).
  defp ask(server, id, params \\ %{}) do
    Task.async(fn ->
      Stream.open(server, {:service, "screen-viewer", id, params}, 10_000)
      |> tap(fn
        {:ok, stream} ->
          :ok = Stream.controlling_process(stream, Process.get(:"$callers") |> hd())

        _ ->
          :ok
      end)
    end)
  end

  defp port do
    assert_receive {:opened, "vnc://127.0.0.1:" <> port}, 5_000
    String.to_integer(port)
  end

  defp connect(port), do: :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false], 2_000)

  defp wait_for(fun, tries \\ 100) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(50) && wait_for(fun, tries - 1)
    end
  end

  test "each system's profile names its viewer: a Mac's Screen Sharing, a desktop's handler" do
    Application.delete_env(:loopyard_runner, :system)

    assert Systems.for_os({:unix, :darwin}).abilities()["screen-viewer"] ==
             {:viewer, LoopyardRunner.Opener.MacOS}

    assert Systems.for_os({:unix, :linux}).abilities()["screen-viewer"] ==
             {:viewer, LoopyardRunner.Opener.Linux}

    assert Systems.for_os({:win32, :nt}).abilities()["screen-viewer"] == nil
  end

  test "it is offered where the viewer is, and every machine says it" do
    assert Abilities.offered()["screen-viewer"] == "available"
    Application.put_env(:loopyard_runner, :test_opener_there, false)
    assert Abilities.offered()["screen-viewer"] == "unsupported"
    Application.put_env(:loopyard_runner, :system, LoopyardRunner.Systems.None)
    assert Abilities.offered()["screen-viewer"] == "unsupported"
  end

  test "one connection from loopback, carried both ways; the listener gone after it", ctx do
    server = link(ctx)
    asked = ask(server, "v1")
    port = port()
    {:ok, viewer} = connect(port)
    assert {:ok, stream} = Task.await(asked, 10_000)

    # Only one: the listener closed as the first came.
    assert {:error, :econnrefused} = connect(port)
    assert ScreenViewer.open() == 1

    bytes = :crypto.strong_rand_bytes(150_000) <> <<0, 255>>
    :ok = :gen_tcp.send(viewer, bytes)
    assert recv_stream(stream, byte_size(bytes)) == bytes
    :ok = Stream.send(stream, "RFB 003.889\n")
    assert {:ok, "RFB 003.889\n"} = :gen_tcp.recv(viewer, 12, 5_000)

    :gen_tcp.close(viewer)
    assert :eof = Stream.recv(stream, 5_000)
    :ok = Stream.close(stream)
    assert wait_for(fn -> ScreenViewer.open() == 0 end)
  end

  test "nobody connecting in time refuses it, and the listener is gone", ctx do
    Application.put_env(:loopyard_runner, :screen_viewer_wait_ms, 200)
    server = link(ctx)
    asked = ask(server, "v2")
    port = port()
    assert {:error, {:refused, :expired}} = Task.await(asked, 10_000)
    assert {:error, :econnrefused} = connect(port)
    assert ScreenViewer.open() == 0
  end

  test "the server names nothing: a port, a host, anything in params is refused", ctx do
    server = link(ctx)

    for params <- [%{port: 22}, %{"host" => "10.0.0.1"}, %{url: "vnc://elsewhere"}] do
      assert {:error, {:refused, :not_understood}} =
               Task.await(ask(server, "bad", params), 10_000)
    end

    refute_received {:opened, _}
  end

  defp recv_stream(stream, n, acc \\ "") do
    if byte_size(acc) >= n do
      acc
    else
      {:ok, bytes} = Stream.recv(stream, 5_000)
      recv_stream(stream, n, acc <> bytes)
    end
  end
end
