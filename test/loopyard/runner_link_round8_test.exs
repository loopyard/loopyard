defmodule Loopyard.RunnerLinkRound8Test do
  # Round 8 of the adversarial review of the local runner link
  # (`Loopyard.RunnerLink`, `LoopyardRunner.Link`), against 9eb129c4: a
  # replaced runner comes back with `rejoin: true` only to an empty seat.
  # Each test is a way the link still fails, with real processes, tagged
  # :red while it fails. One runner link per VM, so not async.
  use ExUnit.Case, async: false

  import Loopyard.Case, only: [eventually: 2, eventually: 3, link_status: 1]

  alias Loopyard.{Machines, RunnerLink}
  alias Loopyard.Wire.Shapes

  setup do
    start_supervised!(RunnerLink)
    on_exit(fn -> RunnerLink.forget_turned_away() end)
    machine = Machines.local()
    # The local machine outlives every test: a runner turned away here would
    # leave it "Needs updating" on the Machines page of later tests.
    on_exit(fn ->
      :sys.replace_state(Machines, fn state ->
        :ets.delete(:loopyard_machines_live, {:turned_away, machine.id})
        state
      end)
    end)

    link = [
      url: "http://127.0.0.1:1",
      socket: RunnerLink.path(),
      token: File.read!(Machines.local_token_file()),
      machine: machine.name
    ]

    {:ok, machine: machine, link: link}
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

  defp drain(count \\ 0) do
    receive do
      {:called, _} -> drain(count + 1)
    after
      0 -> count
    end
  end

  defp seat(ctx), do: Hermetic.Listener.whereis(RunnerLink.listener(), ctx.machine.id)
  defp runner_peer, do: :sys.get_state(LoopyardRunner.Link).peer

  # The runner attaches, a second runner takes its seat, the second goes,
  # and the first comes back with `rejoin: true` (after its 10 s wait).
  defp replaced_and_rejoined!(ctx) do
    start_supervised!({LoopyardRunner.Link, ctx.link})
    eventually(fn -> Machines.attached?(ctx.machine.id) end, "the runner attached")
    first = runner_peer()

    start_supervised!(
      Supervisor.child_spec({LoopyardRunner.Link, [{:name, :second_runner} | ctx.link]},
        id: :second_runner
      )
    )

    eventually(fn -> link_status(first) == :replaced end, "the runner replaced")
    stop_supervised!(:second_runner)

    # The 10 s wait, then a fresh dial with rejoin: true into the empty seat.
    eventually(
      fn ->
        peer = runner_peer()
        peer != first and link_status(peer) == :up
      end,
      "the runner rejoined",
      800
    )

    eventually(fn -> Machines.attached?(ctx.machine.id) end, "the machine attached again")
  end

  # Scenario: `hello` is fixed for the life of a `Hermetic.connect`, so once
  # a replaced runner has rejoined, every later reconnect of that same
  # connection still says `rejoin: true`. Its link then drops from its own
  # side while the server's end of it has not gone yet: the server's peer
  # is stuck (not reading, so the runner's write times out -
  # `{:hermetic_send_failed, t, :timeout}` - or silent past `dead_after`).
  # Hermetic handles exactly this: a run redialing over its own stale
  # connection replaces it at once (`Hermetic.Listener.register/6`, "a run
  # replacing its own stale connection ... isn't retired: it is the one
  # here"). But `RunnerLink`'s `authenticate:` refuses a `rejoin: true`
  # hello while `whereis` holds any peer for the machine, including the
  # runner's own stale one, so the runner is refused (`:not_allowed`) on
  # every retry for as long as the stale peer lives. The stale peer's
  # bridge keeps `Machines.attached?` true, so `LocalRunner` never steps
  # in either. A runner that was never replaced gets straight back in in
  # the same situation (checked by hand: the same steps without the
  # replace/rejoin reattach within a second).
  # Impact: after one replacement, a later stuck server-side connection
  # locks the runner out until that connection dies by itself (up to
  # dead_after + heartbeat, about 60 s, or never if it stays stuck);
  # meanwhile the machine shows online and nothing sent reaches it.
  # Severity: LOW (needs a replacement first, then a stuck server peer).
  # Fix: refuse a rejoin only when the seat is held by another run: put a
  # per-run nonce in the hello (`run:`) and let a rejoin through when the
  # holder's hello (`Hermetic.info(holder).hello`) has the same run; or,
  # once the rejoin connection is up, replace it with a plain
  # `Hermetic.connect` (no `rejoin:`).
  @tag timeout: 60_000
  test "a rejoined runner gets back in over its own stale connection", ctx do
    replaced_and_rejoined!(ctx)

    client = runner_peer()
    stale = seat(ctx)
    assert {:ok, %{hello: %{rejoin: true}}} = Hermetic.info(stale)

    # The server's end is stuck; the runner's write to it times out.
    :sys.suspend(stale)
    on_exit(fn -> if Process.alive?(stale), do: :sys.resume(stale) end)
    send(client, {:hermetic_send_failed, :sys.get_state(client).transport, :timeout})
    eventually(fn -> link_status(client) == :down end, "the runner's link dropped")

    eventually(
      fn -> link_status(client) == :up end,
      "the runner back in while its own stale connection is still on the server",
      400
    )
  end

  # Scenario: a runner with this machine's token from another build of
  # Loopyard (started by hand with --socket, or a second install/checkout
  # pointed at this home), which `RunnerLink.arrived/2` takes as outdated:
  # `LocalRunner.outdated("local")` kills the runner in runner.pid - this
  # server's own, current runner, with every agent's process - not the one
  # that said hello. The outdated one is only closed (`GenServer.stop` on
  # the server's peer), which its Hermetic client takes as an ordinary
  # drop and redials (backoff up to 10 s); nothing refuses it at
  # `authenticate:`, so each redial replaces the current runner's seat
  # and kills the current runner again.
  # Impact: one stray runner from another build kills the local runner and
  # all its agents' processes about every 10 s, forever; the Machines page
  # says "Needs updating" about a machine whose own runner is current.
  # Severity: MEDIUM (needs a second runner holding the token, which round
  # 7 showed happens; the cost is every agent on the machine).
  # Fix: refuse a turned-away client at `authenticate:` so it cannot take
  # the seat again.
  #
  # Since Hermetic's revision 5 a build is told apart by what it says: the
  # Wire version in its `hello` (turned away here once, then refused at
  # `authenticate:`), or `Loopyard.Wire.Shapes.versions/0` (refused by
  # Hermetic before it is let in). Both are tried.
  @tag timeout: 90_000
  test "a stray runner from another build does not keep killing the current local runner", ctx do
    # Not started in tests, so loaded here for the trace to take.
    Code.ensure_loaded!(Loopyard.LocalRunner)
    watch({Loopyard.LocalRunner, :outdated, 1})

    for {versions, wire} <- [
          {Shapes.versions(), Loopyard.Wire.version() - 1},
          {[Enum.max(Shapes.versions()) + 1], Loopyard.Wire.version()}
        ] do
      RunnerLink.forget_turned_away()

      {:ok, stray} =
        Hermetic.connect(
          transport: :local,
          path: RunnerLink.path(),
          secret: ctx.link[:token],
          protocol: Shapes.protocol(),
          versions: versions,
          handler: LoopyardRunner.Link.Handler,
          hello: %{machine: ctx.machine.name},
          max_frame_bytes: Shapes.max_frame_bytes(),
          backoff_ms: {500, 10_000}
        )

      Process.unlink(stray)
      on_exit(fn -> Process.exit(stray, :kill) end)

      # It says hello each time it is up, as `LoopyardRunner.Link` does.
      ref = Hermetic.watch(stray)
      hello = fn -> Hermetic.cast(stray, {:hello, ctx.machine.name, wire, [], %{}}) end
      deadline = System.monotonic_time(:millisecond) + 25_000

      Stream.repeatedly(fn ->
        receive do
          {:hermetic, ^ref, :up} -> hello.()
        after
          200 -> :ok
        end
      end)
      |> Enum.find(fn _ -> System.monotonic_time(:millisecond) > deadline end)

      Process.exit(stray, :kill)
      kills = drain()

      assert kills <= 1,
             "LocalRunner.outdated (which kills the local runner) was called #{kills} times " <>
               "in 25 s by one stray runner (versions #{inspect(versions)}, wire #{wire})"
    end
  end
end
