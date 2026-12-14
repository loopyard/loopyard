defmodule Loopyard.RunnerLinkRound9Test do
  # Round 9 of the adversarial review of the local runner link
  # (`Loopyard.RunnerLink`, `LoopyardRunner.Link`, `Loopyard.LocalRunner`),
  # against bdf1bb76 ("Runner link round 8": runs told apart, a turned-away
  # run is not let in again, a rejoin gets back in over its own stale
  # connection). Each test is a way the link still fails, with real
  # processes, tagged :red while it fails. One runner link per VM, so not
  # async.
  use ExUnit.Case, async: false

  import Loopyard.Case, only: [eventually: 2]

  alias Loopyard.{Machines, RunnerLink}

  defmodule Router do
    use Hermetic.Router, contract: Loopyard.Wire.Contract, role: :client
    require Loopyard.Wire.Contract

    Loopyard.Wire.Contract.routes(:client, &Loopyard.RunnerLinkRound9Test.Router.arrived/2)

    def arrived(_term, _peer), do: :ok
  end

  setup do
    start_supervised!(RunnerLink)
    on_exit(fn -> RunnerLink.forget_turned_away() end)
    machine = Machines.local()

    on_exit(fn ->
      :sys.replace_state(Machines, fn state ->
        :ets.delete(:loopyard_machines_live, {:turned_away, machine.id})
        state
      end)
    end)

    {:ok, machine: machine, token: File.read!(Machines.local_token_file())}
  end

  # A Hermetic client as `LoopyardRunner.Link.dial/2` makes one: this
  # machine, a run, and `rejoin: true` after being replaced.
  defp client(ctx, hello, backoff \\ {500, 10_000}) do
    {:ok, peer} =
      Hermetic.connect(
        transport: :local,
        path: RunnerLink.path(),
        secret: ctx.token,
        contract: Loopyard.Wire.Contract,
        router: Router,
        hello: Map.put(hello, :machine, ctx.machine.name),
        max_frame: 100_663_296,
        backoff: backoff
      )

    Process.unlink(peer)
    on_exit(fn -> Process.exit(peer, :kill) end)
    peer
  end

  defp seat(ctx), do: Hermetic.Listener.whereis(RunnerLink.listener(), ctx.machine.id)

  # Scenario: `let_in/2` records the run as seated (`seat/2`) in
  # `authenticate:`, before Hermetic registers the peer, and the record is
  # kept even when registration then refuses it. Runner X (run "x") holds
  # the seat; its link drops from its own side while the server's end of
  # it is stuck (the round 8 stale-connection case). Before X's Hermetic
  # client redials, runner Y (run "y", a fresh start) comes in and takes
  # the seat: Hermetic retires X's connection (`instance`) and sends
  # :replaced to the stuck server peer, which X never hears. X's client
  # now redials with its old instance: `authenticate:` passes and records
  # "x" as seated, then `Hermetic.Listener` refuses the registration
  # (`{:error, :replaced}`, a retired instance). Y holds the seat, but the
  # record says X. X is told :replaced, waits 10 s and dials with
  # `rejoin: true`: the seat is taken, but `run == seated(id)`, so it is
  # let in and evicts Y, the newer runner. Y is then refused on every
  # rejoin (seated is "x"), until X goes.
  # Impact: the rule "a replaced runner comes back only to an empty seat"
  # is broken the other way round: the runner that was replaced takes the
  # seat back from its replacement, the one LocalRunner launched or the
  # person just started. The machine ends attached to the older runner
  # (possibly the one being retired) and the newer one sits locked out.
  # Severity: LOW (needs a stale server peer at the moment another runner
  # takes over; the same window round 8 fixed for the rejoin itself).
  # Fix: record the seat only once Hermetic has registered the peer
  # (e.g. on `:up` in the router, or compare against the holder's own
  # hello: `Hermetic.info(whereis(id)).hello[:run]` instead of a separate
  # record), so the record cannot disagree with who is in the seat.
  @tag :red
  @tag timeout: 60_000
  test "a run refused at registration is not then recorded as holding the seat", ctx do
    x = client(ctx, %{run: "x"}, {3_000, 3_000})
    eventually(fn -> Hermetic.info(x).status == :up end, "x in")
    stale = seat(ctx)

    # The server's end of X is stuck; X's write to it times out.
    :sys.suspend(stale)
    on_exit(fn -> if Process.alive?(stale), do: :sys.resume(stale) end)
    send(x, {:hermetic_send_failed, :sys.get_state(x).transport, :timeout})
    eventually(fn -> Hermetic.info(x).status == :down end, "x's link dropped")

    # Y takes the seat before X redials (X waits 1.5 to 3 s).
    y = client(ctx, %{run: "y"})
    eventually(fn -> Hermetic.info(y).status == :up end, "y in")
    holder = seat(ctx)
    assert holder != stale

    # X redials with its retired instance and is refused as replaced.
    eventually(fn -> Hermetic.info(x).status == :replaced end, "x told it was replaced")
    assert seat(ctx) == holder

    # X comes back as LoopyardRunner.Link does after being replaced.
    x_again = client(ctx, %{run: "x", rejoin: true})
    Process.sleep(2_000)

    assert Hermetic.info(y).status == :up and seat(ctx) == holder,
           "the replaced run x was let back in over y, which holds the seat " <>
             "(x status: #{inspect(Hermetic.info(x_again).status)}, " <>
             "y status: #{inspect(Hermetic.info(y).status)})"
  end
end
