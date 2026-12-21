defmodule Loopyard.RunnerLinkShapesTest do
  # What the server takes from a runner over the socket: every message in
  # its shape (`Loopyard.Wire.Shapes`), nothing in another. Tether checks
  # only that a message is plain data; the handler's guards are the rest.
  # One runner link per VM, so not async.
  use ExUnit.Case, async: false

  import Loopyard.Case, only: [eventually: 2]

  alias Loopyard.{Machines, RunnerLink, Wire}
  alias Loopyard.Wire.Shapes

  @peer %{id: "local", hello: nil, assigns: %{machine: "local"}, version: 1, pid: self()}

  setup do
    start_supervised!(RunnerLink)
    on_exit(fn -> RunnerLink.forget_turned_away() end)
    machine = Machines.local()
    {:ok, machine: machine, token: File.read!(Machines.local_token_file())}
  end

  # Every call to `mfa` in this VM, to this test process, as `{:called, args}`.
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

  defp dial(ctx, hello) do
    {:ok, peer} =
      Tether.connect(
        transport: :local,
        path: RunnerLink.path(),
        secret: ctx.token,
        protocol: Shapes.protocol(),
        versions: Shapes.versions(),
        handler: LoopyardRunner.Link.Handler,
        hello: hello,
        max_frame_bytes: Shapes.max_frame_bytes()
      )

    Process.unlink(peer)
    on_exit(fn -> Process.exit(peer, :kill) end)
    peer
  end

  # Not understood: no clause of the handler matched.
  defp understood?(message) do
    RunnerLink.handle_cast(message, @peer)
    true
  rescue
    error in FunctionClauseError ->
      if error.module == RunnerLink and error.function == :handle_cast,
        do: false,
        else: reraise(error, __STACKTRACE__)
  end

  test "nothing past a field's bounds, of the wrong type, or another runner's shape is understood" do
    long = fn n -> :binary.copy("a", n) end

    for message <- [
          {:hello, long.(257), Wire.version(), [], %{}},
          {:hello, "m", "3", [], %{}},
          {:hello, "m", Wire.version(), List.duplicate({"p", 1, 1}, 10_001), %{}},
          {:hello, "m", Wire.version(), [], ["facts"]},
          {:started, long.(257), 1},
          {:started, "p", Bitwise.bsl(1, 63)},
          {:start_failed, "p", long.(65_537)},
          {:output, "p", 1, :binary.copy("a", 96_000_001)},
          {:output, "p", 1, "x", 0},
          {:taken, "p", -1},
          {:exited, "p", 1, 0, long.(65_537)},
          {:gone, 1},
          {:peeked, "p", "r", long.(1_048_577)},
          {:ports, List.duplicate({"p", 1, %{}}, 10_001)},
          {:port_opened, "p", 65_536, %{}},
          {:port_closed, "p", -1},
          {:propose, long.(257), "r", %{}},
          # The old tunnel's messages, gone for streams: none is taken now.
          {:tcp_data, 1, "bytes"},
          {:tcp_ack, 1},
          {:tcp_close, 1},
          {:start, "p", %{}},
          :hello
        ] do
      refute understood?(message), "understood #{inspect(message, limit: 5)}"
    end
  end

  test "a message in its shape is acted on; one in another is not", ctx do
    watch({RunnerLink, :deliver, 2})
    peer = dial(ctx, %{machine: ctx.machine.name})
    eventually(fn -> match?({:ok, %{status: :up}}, Tether.info(peer)) end, "the runner in")
    :ok = Tether.cast(peer, {:hello, ctx.machine.name, Wire.version(), [], %{}})
    eventually(fn -> Machines.attached?(ctx.machine.id) end, "the runner attached")

    # Not understood (a field more, a proc too long), or understood but not
    # UTF-8 where text is meant.
    :ok = Tether.cast(peer, {:gone, :binary.copy("p", 257)})
    :ok = Tether.cast(peer, {:output, "p", 1, "x", 0})
    :ok = Tether.cast(peer, {:start_failed, "p", <<0xC3>>})
    :ok = Tether.cast(peer, {:vitals, %{"load" => {1, 2}}})
    :ok = Tether.sync(peer)
    refute_receive {:called, [_, _]}, 300

    :ok = Tether.cast(peer, {:vitals, %{"load" => 1}})
    assert_receive {:called, ["local", {:vitals, %{"load" => 1}}]}, 2_000
  end

  test "a runner whose hello says more than its machine, run and rejoin is not let in", ctx do
    for hello <- [
          %{machine: ctx.machine.name, other: 1},
          %{machine: :binary.copy("m", 257)},
          %{machine: ctx.machine.name, run: :binary.copy("r", 65)},
          %{machine: ctx.machine.name, rejoin: "yes"}
        ] do
      peer = dial(ctx, hello)

      eventually(
        fn -> match?({:ok, %{dial_error: {:refused, _}}}, Tether.info(peer)) end,
        "#{inspect(hello, limit: 3)} refused"
      )

      assert {:ok, %{status: :down}} = Tether.info(peer)
      assert Tether.peers(RunnerLink.listener()) == []
      Process.exit(peer, :kill)
    end
  end
end
