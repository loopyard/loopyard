defmodule LoopyardRunner.StreamEndTest do
  # What a stream leaves behind when it ends badly. Tether stops a stream's
  # handler: at once when the connection goes, five seconds after a reset.
  # So nothing a handler owns may be needed after that. Over a real Tether
  # link, as the server opens them.
  use ExUnit.Case, async: false

  alias LoopyardRunner.{MachinePort, Pack}
  alias LoopyardRunner.Pack.Driver.Posix
  alias Tether.Stream

  defmodule Mothership do
    @behaviour Tether.Handler
    @impl true
    def handle_cast(_message, _peer), do: :ok
  end

  # As this system's own, but a file with "slow" for its first bytes takes
  # longer to write than a handler is given after a reset.
  defmodule SlowDriver do
    defdelegate available?, to: Posix

    def lstat(path) do
      if String.contains?(path, "long-to-list"), do: Process.sleep(10)
      Posix.lstat(path)
    end

    defdelegate read_link(path), to: Posix
    defdelegate set(path, mode, mtime), to: Posix
    defdelegate make_link(target, path), to: Posix

    def write(io, bytes) do
      if String.starts_with?(IO.iodata_to_binary(bytes), "slow") do
        send(:stream_end_test, :writing)
        Process.sleep(6_500)
      end

      Posix.write(io, bytes)
    end
  end

  defmodule Here do
    @behaviour LoopyardRunner.Systems
    @impl true
    def abilities, do: %{"screen" => {:port, 5900}, "pack" => {:pack, SlowDriver}}
    @impl true
    def platform, do: nil
    @impl true
    def needs, do: []
    @impl true
    def keeper, do: nil
  end

  @moduletag :tmp_dir
  @moduletag timeout: 60_000

  setup %{tmp_dir: tmp} do
    Process.register(self(), :stream_end_test)
    tmp = LoopyardRunner.Roots.real(tmp)
    was = for key <- [:state_dir, :roots], do: {key, Application.get_env(:loopyard_runner, key)}
    Application.put_env(:loopyard_runner, :system, Here)
    Application.put_env(:loopyard_runner, :state_dir, Path.join(tmp, "state"))
    Application.put_env(:loopyard_runner, :roots, [Path.join(tmp, "may")])
    File.mkdir_p!(Path.join(tmp, "may"))
    # A path short enough for a socket.
    sock = Path.join(System.tmp_dir!(), "lyse-#{System.unique_integer([:positive])}")
    File.mkdir_p!(sock)
    File.chmod!(sock, 0o700)

    on_exit(fn ->
      for {key, value} <- was do
        if value,
          do: Application.put_env(:loopyard_runner, key, value),
          else: Application.delete_env(:loopyard_runner, key)
      end

      Application.delete_env(:loopyard_runner, :system)
      Application.delete_env(:loopyard_runner, :machine_ports)
      File.rm_rf(sock)
    end)

    shapes = Loopyard.Wire.Shapes

    common = [
      transport: :local,
      path: Path.join(sock, "l.sock"),
      secret: :crypto.strong_rand_bytes(32),
      protocol: shapes.protocol(),
      versions: shapes.versions(),
      max_streams: shapes.max_streams()
    ]

    listener =
      start_supervised!(
        {Tether.Listener,
         common ++ [handler: Mothership, authenticate: fn _hello -> {:ok, "one"} end]},
        id: :listener
      )

    test = self()
    # What the runner says beside its streams comes here.
    link = spawn_link(fn -> relay(test) end)

    start_supervised!(
      %{
        id: :runner,
        start:
          {Tether, :connect,
           [common ++ [handler: LoopyardRunner.Link.Handler, assigns: %{link: link}]]}
      },
      []
    )

    peer = eventually(fn -> Tether.whereis(listener, "one") end)

    dst = Path.join(tmp, "may/new/there/dst")
    %{tmp: tmp, peer: peer, listener: listener, dst: dst}
  end

  defp relay(test) do
    receive do
      {:"$gen_cast", {:push, said}} -> send(test, said)
      _ -> :ok
    end

    relay(test)
  end

  defp eventually(fun, tries \\ 400) do
    cond do
      value = fun.() -> value
      tries == 0 -> flunk("never became true")
      true -> Process.sleep(25) && eventually(fun, tries - 1)
    end
  end

  # A pack of a folder with these files, whole.
  defp pack_of(ctx, files) do
    src = Path.join(ctx.tmp, "may/src-#{System.unique_integer([:positive])}")

    for {name, bytes} <- files do
      File.mkdir_p!(Path.dirname(Path.join(src, name)))
      File.write!(Path.join(src, name), bytes)
    end

    {:ok, sources} = Pack.sources(%{"kind" => "folder", "path" => src})
    {:ok, agent} = Agent.start_link(fn -> [] end)
    out = fn bytes -> Agent.update(agent, &[&1, bytes]) end
    # To a machine that has nothing of it.
    {:ok, _} = Pack.pack(Posix, sources, out, fn -> {:ok, ~s({"have":[],"parts":[]}\n)} end)
    IO.iodata_to_binary(Agent.get(agent, & &1))
  end

  defp unpack(ctx, id) do
    open =
      {:service, "pack", id,
       %{
         "do" => "unpack",
         "unit" => %{"kind" => "folder", "path" => ctx.dst},
         "move" => "m1",
         "part" => "m1-1"
       }}

    Stream.open(ctx.peer, open, 5_000)
  end

  defp under(ctx, what),
    do: Path.wildcard(Path.join(ctx.tmp, "may/**/.loopyard-#{what}-*"), match_dot: true)

  # The move is given up, and nothing of it is anywhere: not where it was written, not on its way out,
  # nor the folders made for it, nor anything still running.
  defp gone(ctx) do
    Pack.ask("discard", %{"move" => "m1"})

    eventually(fn ->
      Pack.under_way() == 0 and under(ctx, "arriving") == [] and under(ctx, "leaving") == [] and
        not File.exists?(Path.join(ctx.tmp, "may/new"))
    end)

    assert Pack.Away.left() == []
  end

  test "reset while it writes: the handler is stopped before the write is over, and still it says how it ended",
       ctx do
    pack = pack_of(ctx, %{"a" => "one", "b" => "slow" <> String.duplicate("x", 100), "c" => "z"})
    {:ok, stream} = unpack(ctx, "m1-1")
    :ok = Stream.send(stream, pack)
    assert_receive :writing, 5_000
    :ok = Stream.reset(stream, :stopped)

    # Its handler is gone after five seconds; the write goes on until 6.5.
    Process.sleep(5_600)
    assert Tether.streams(ctx.peer) == {:ok, []}
    assert Pack.under_way() == 1
    assert_receive {:packed, "m1-1", %{"verdict" => %{"ok" => false}}}, 5_000
    gone(ctx)
  end

  test "the same id again at once, each time the one before was reset: every one is taken, the last whole",
       ctx do
    files = for n <- 1..300, into: %{"slow" => "slowly"}, do: {"d#{rem(n, 20)}/f#{n}", "x#{n}"}
    pack = pack_of(ctx, files)

    for _ <- 1..5 do
      {:ok, stream} = unpack(ctx, "m1-1")
      :ok = Stream.send(stream, binary_part(pack, 0, div(byte_size(pack), 2)))
      eventually(fn -> under(ctx, "arriving") != [] end)
      :ok = Stream.reset(stream, :stopped)
    end

    {:ok, stream} = unpack(ctx, "m1-1")
    # The ones before were stopped, not waited for, and theirs is gone.
    :ok = Stream.send(stream, pack_of(ctx, Map.delete(files, "slow")))
    :ok = Stream.close(stream)
    verdict = verdict(stream, "")
    assert %{"ok" => true, "held" => true, "files" => 300} = verdict
    assert length(under(ctx, "arriving")) == 1

    unit = verdict |> Map.take(~w(files bytes sha)) |> Map.put("id", "m1-1")
    placed = Pack.ask("place", %{"move" => "m1", "units" => [unit]})
    assert %{"ok" => true, "parts" => 1} = placed
    assert length(File.ls!(ctx.dst)) == 20

    assert %{"ok" => true, "removed" => 1} = Pack.ask("discard", %{"move" => "m1"})
    gone(ctx)
  end

  test "asked for again after all of it was in place: it waits again, and only what differs is sent",
       ctx do
    files = %{"a" => "one", "d/b" => "two"}
    {:ok, stream} = unpack(ctx, "m1-1")
    :ok = Stream.send(stream, pack_of(ctx, files))
    :ok = Stream.close(stream)
    verdict = verdict(stream, "")
    unit = verdict |> Map.take(~w(files bytes sha)) |> Map.put("id", "m1-1")
    assert %{"ok" => true} = Pack.ask("place", %{"move" => "m1", "units" => [unit]})
    assert File.read!(Path.join(ctx.dst, "d/b")) == "two"

    # The mothership stopped before it had kept the answer, and begins again.
    {:ok, stream} = unpack(ctx, "m1-1")
    refute File.exists?(ctx.dst)
    :ok = Stream.send(stream, pack_of(ctx, files))
    assert had(stream, "") == [[0, 1]]
    :ok = Stream.reset(stream, :stopped)
    gone(ctx)
  end

  defp had(stream, text) do
    case Regex.run(~r/"have":(\[.*?\]),"parts"/, text) do
      [_, have] ->
        JSON.decode!(have)

      nil ->
        {:ok, more} = Stream.recv(stream, 5_000)
        had(stream, text <> more)
    end
  end

  defp ended(stream) do
    with {:ok, _} <- Stream.recv(stream, 5_000), do: ended(stream)
  end

  defp verdict(stream, had) do
    case Stream.recv(stream, 10_000) do
      {:ok, bytes} -> verdict(stream, had <> bytes)
      :eof -> had |> String.split("\n", trim: true) |> List.last() |> JSON.decode!()
    end
  end

  test "taken away while it is still being written: it stops, and none of it comes back", ctx do
    pack = pack_of(ctx, %{"b" => "slow" <> String.duplicate("x", 100), "c" => "z"})
    {:ok, stream} = unpack(ctx, "m1-1")
    :ok = Stream.send(stream, pack)
    :ok = Stream.close(stream)
    assert_receive :writing, 5_000
    assert %{"ok" => true} = Pack.ask("discard", %{"move" => "m1"})
    assert Pack.under_way() == 0
    gone(ctx)
    assert {:error, {:reset, _}} = ended(stream)
    assert Path.wildcard(Path.join(ctx.tmp, "state/moves/*.json")) == []
  end

  test "the connection goes for good while it writes: nothing is left", ctx do
    pack = pack_of(ctx, %{"b" => "slow" <> String.duplicate("x", 100), "c" => "z"})
    {:ok, stream} = unpack(ctx, "m1-1")
    :ok = Stream.send(stream, pack)
    assert_receive :writing, 5_000
    stop_supervised!(:runner)
    gone(ctx)
  end

  test "a folder is no longer read once nobody is there to send it to", ctx do
    src = Path.join(ctx.tmp, "may/long-to-list")
    File.mkdir_p!(src)
    for n <- 1..2_000, do: File.write!(Path.join(src, "f#{n}"), "x")
    open = %{"do" => "pack", "unit" => %{"kind" => "folder", "path" => src}, "part" => "m1-1"}
    {:ok, _stream} = Stream.open(ctx.peer, {:service, "pack", "m1-1", open}, 5_000)
    eventually(fn -> Pack.under_way() == 1 end)
    stop_supervised!(:runner)
    # All of it would take twenty seconds.
    eventually(fn -> Pack.under_way() == 0 end, 160)
    refute File.exists?(Path.join(ctx.tmp, "state/moves/sent/m1-1"))
  end

  test "what is there already is no longer looked at once nobody waits to hear of it", ctx do
    ctx = %{ctx | dst: Path.join(ctx.tmp, "may/long-to-list")}
    pack = pack_of(ctx, for(n <- 1..2_000, do: {"f#{n}", "x"}))
    {:ok, stream} = unpack(ctx, "m1-1")
    :ok = Stream.send(stream, pack)
    eventually(fn -> Pack.under_way() == 1 end)
    Stream.reset(stream, :stopped)
    # All of it would take twenty seconds.
    eventually(fn -> Pack.under_way() == 0 end, 160)
  end

  test "a folder that may not be written to is taken away too", ctx do
    path = Path.join(ctx.tmp, "may/kept")
    File.mkdir_p!(Path.join(path, "in/deep"))
    File.write!(Path.join(path, "in/deep/f"), "x")
    for dir <- ["in/deep", "in", ""], do: File.chmod!(Path.join(path, dir), 0o500)
    assert :ok = Pack.Away.take(path)
    refute File.exists?(path)
    assert :ok = Pack.Away.wait(5_000)
    assert under(ctx, "leaving") == []
  end

  test "a runner stopped while it was removing goes on as it starts, and removes nothing else",
       ctx do
    aside = Path.join(ctx.tmp, "may/.loopyard-leaving-abc")
    mine = Path.join(ctx.tmp, "may/mine")
    for dir <- [aside, mine], do: File.mkdir_p!(Path.join(dir, "in"))
    notes = Path.join(ctx.tmp, "state/moves/leaving")
    File.mkdir_p!(notes)
    File.write!(Path.join(notes, ".loopyard-leaving-abc"), aside)
    File.write!(Path.join(notes, ".loopyard-leaving-def"), mine)
    assert :ok = Pack.sweep(wait: 5_000)
    refute File.exists?(aside)
    assert File.dir?(Path.join(mine, "in"))
  end

  describe "a connection to this machine (`LoopyardRunner.Forward`)" do
    # A program here that takes a connection and reads nothing until told.
    defp reader do
      test = self()

      {:ok, listener} =
        :gen_tcp.listen(0, [
          :binary,
          ip: {127, 0, 0, 1},
          active: false,
          recbuf: 65_536,
          show_econnreset: true
        ])

      {:ok, port} = :inet.port(listener)

      pid =
        spawn_link(fn ->
          # The first only asks whether anything listens (`MachinePort.state/2`).
          {:ok, probe} = :gen_tcp.accept(listener)
          :gen_tcp.close(probe)
          {:ok, socket} = :gen_tcp.accept(listener)
          send(test, :connected)
          receive do: (:read -> :ok)
          send(test, {:read, read(socket, 0, 200)})
        end)

      Application.put_env(:loopyard_runner, :machine_ports, %{"screen" => port})
      MachinePort.forget("screen")
      "available" = MachinePort.state("screen", 5900)
      on_exit(fn -> MachinePort.forget("screen") end)
      pid
    end

    defp read(socket, n, pause) do
      Process.sleep(pause)

      case :gen_tcp.recv(socket, 0, 20_000) do
        {:ok, bytes} -> read(socket, n + byte_size(bytes), pause)
        {:error, why} -> {why, n}
      end
    end

    defp carried(ctx, bytes) do
      {:ok, stream} = Stream.open(ctx.peer, {:service, "screen", "s1", %{}}, 5_000)
      assert_receive :connected, 5_000
      :ok = Stream.send(stream, :binary.copy(<<7>>, bytes), 5_000)
      stream
    end

    test "cut short, a reader slower than a handler is given sees that it broke", ctx do
      reader = reader()
      stream = carried(ctx, 900_000)
      # The machine has taken it off the stream, and holds what is unread.
      Process.sleep(500)
      :ok = Stream.reset(stream, :stopped)
      Process.sleep(6_000)
      assert Tether.streams(ctx.peer) == {:ok, []}
      send(reader, :read)
      assert_receive {:read, {why, n}}, 30_000
      assert why == :econnreset
      assert n > 0
    end

    test "the link goes: the same", ctx do
      reader = reader()
      _stream = carried(ctx, 900_000)
      Process.sleep(500)
      stop_supervised!(:runner)
      Process.sleep(500)
      send(reader, :read)
      assert_receive {:read, {:econnreset, n}}, 30_000
      assert n > 0
    end

    test "all of it said, a slow reader gets all of it and a clean end", ctx do
      reader = reader()
      stream = carried(ctx, 900_000)
      :ok = Stream.close(stream)
      send(reader, :read)
      assert_receive {:read, {:closed, 900_000}}, 30_000
    end
  end
end
