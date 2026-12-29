defmodule Loopyard.LocalRunnerStreamsTest do
  # The server's own runner at a deploy that brings streams: the one left
  # over from a build whose Tether speaks only revision 5 cannot carry its
  # agents' ports, so it is replaced as it attaches (`RunnerLink`,
  # `LocalRunner.outdated/1`); the one that replaces it boots the kernel,
  # whose Tether speaks revision 6, and is kept. Once, not again. One
  # runner link per VM, so not async.
  use ExUnit.Case, async: false

  import Loopyard.Case, only: [eventually: 2]

  alias Loopyard.{Machines, RunnerLink}
  alias Loopyard.Wire.Shapes

  setup do
    start_supervised!(RunnerLink)
    on_exit(fn -> RunnerLink.forget_turned_away() end)
    {:ok, machine: Machines.local()}
  end

  defp watch(mfa) do
    me = self()

    tracer =
      spawn_link(fn ->
        loop = fn loop ->
          receive do
            {:trace, _pid, :call, {_m, _f, args}} -> send(me, {:called, args})
            _ -> :ok
          end

          loop.(loop)
        end

        loop.(loop)
      end)

    :erlang.trace_pattern(mfa, true, [:local])
    :erlang.trace(:all, true, [:call, {:tracer, tracer}])

    on_exit(fn ->
      :erlang.trace(:all, false, [:call])
      :erlang.trace_pattern(mfa, false, [:local])
    end)
  end

  defp drain(count \\ 0) do
    receive do
      {:called, _} -> drain(count + 1)
    after
      0 -> count
    end
  end

  # The socket file's listener speaking only the handshake revisions
  # given, as a Tether build before streams does (nil: this build's).
  defp speak(revisions) do
    registrar = Tether.Listener.name(RunnerLink.listener(), :registrar)
    :sys.replace_state(registrar, &put_in(&1.peer.revisions, revisions))
  end

  # A runner on the socket file, as `loopyard runner start --socket` is.
  defp local_runner(ctx) do
    {:ok, client} =
      Tether.connect(
        transport: :local,
        path: RunnerLink.path(),
        secret: File.read!(Machines.local_token_file()),
        protocol: Shapes.protocol(),
        versions: Shapes.versions(),
        handler: LoopyardRunner.Link.Handler,
        hello: %{machine: ctx.machine.name, run: "run-#{System.unique_integer([:positive])}"},
        max_frame_bytes: Shapes.max_frame_bytes(),
        max_streams: Shapes.max_streams()
      )

    Process.unlink(client)
    on_exit(fn -> Process.exit(client, :kill) end)
    eventually(fn -> match?({:ok, %{status: :up}}, Tether.info(client)) end, "the link up")
    :ok = Tether.cast(client, {:hello, ctx.machine.name, Loopyard.Wire.version(), [], %{}})
    eventually(fn -> Machines.attached?(ctx.machine.id) end, "the local runner attached")
    client
  end

  test "a local runner without streams is replaced once; the one with them is kept", ctx do
    Code.ensure_loaded!(Loopyard.LocalRunner)
    watch({Loopyard.LocalRunner, :outdated, 1})

    speak([5])
    old = local_runner(ctx)
    assert {:ok, %{revision: 5}} = Tether.info(old)
    Process.sleep(300)
    assert drain() == 1
    Process.exit(old, :kill)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the old runner gone")

    speak(nil)
    new = local_runner(ctx)
    assert {:ok, %{revision: revision}} = Tether.info(new)
    assert revision >= 6
    assert RunnerLink.streams?(RunnerLink.peer(Machines.runner(ctx.machine.id)))
    Process.sleep(500)
    assert drain() == 0
  end

  # The runner's link, whichever way it comes (the socket file, the
  # machine link, the relay), carries a forwarded port's streams: the
  # server's three listeners hold 128 streams of 4 MB each, and a stream
  # the server opens on the socket file reaches the runner's
  # `handle_stream/2` (refused there only because no such port is open).
  # The machine link and the relay carry a port's bytes end to end in
  # `Loopyard.PortStreamsTest` and `Loopyard.MachineLinkSecurityTest`.
  test "every way a runner links carries port streams", ctx do
    start_supervised!(%{
      id: :relayed,
      start: {RunnerLink, :start_relayed, [Loopyard.ServerKey.certfile()]},
      type: :supervisor
    })

    for listener <- [RunnerLink.listener(), RunnerLink.network(), RunnerLink.relayed()] do
      assert is_pid(listener)
      peer = :sys.get_state(Tether.Listener.name(listener, :registrar)).peer
      assert peer.max_streams == 64
      assert peer.stream_window_bytes == 1_048_576
      assert peer.max_streams_bytes == 134_217_728
    end

    local_runner(ctx)
    peer = RunnerLink.peer(Machines.runner(ctx.machine.id))

    assert {:error, {:refused, :not_open}} =
             Tether.Stream.open(peer, {:port, "no-such-process", 3000}, 5_000)

    assert {:error, {:refused, :not_understood}} = Tether.Stream.open(peer, {:tcp, 22}, 5_000)
  end
end
