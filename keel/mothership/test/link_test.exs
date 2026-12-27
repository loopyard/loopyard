defmodule Keel.LinkTest do
  # The link and the boot layer against an example mothership (`Keel.TestMothership`,
  # built from `Keel.Mothership`), over TLS 1.3 as for real.
  use Keel.Case, async: false

  alias Keel.Mothership.Book

  setup ctx do
    m = TestMothership.start(self())
    on_exit(fn -> TestMothership.stop(m) end)
    :persistent_term.put(:demo_app_waits, nil)
    {:ok, m: m, store: ctx.store}
  end

  @stack [:seed, :seed_first, :gate_ms, :stopped, :state_dir]

  defp start(ctx, opts \\ []) do
    way = TestMothership.way(ctx.m)
    {stack, link} = Keyword.split(opts, @stack)

    start_supervised!(
      {Stack,
       [
         store: ctx.store,
         carried: carried(),
         context: fn _ -> %{from: :test} end,
         gate_ms: 20_000,
         idle_ms: 200,
         running_env: "KEEL_TEST_RUNS"
       ]
       |> Keyword.merge(stack)}
    )

    start_supervised!(
      {Keel.Link,
       Keyword.merge(
         [protocol: "keel.test", ways: fn _ -> [main: way] end, switch_ms: 60_000],
         link
       )}
    )
  end

  # Every step the book heard, until `until`.
  defp heard_until(until, timeout \\ 20_000) do
    receive do
      {:kernel, _id, %{step: ^until} = kernel} ->
        {kernel, [until]}

      {:kernel, _id, %{step: other}} ->
        with {k, rest} <- heard_until(until, timeout), do: {k, [other | rest]}
    after
      timeout -> flunk("never heard #{inspect(until)}")
    end
  end

  defp good!(ctx, bundle) do
    TestMothership.offer(bundle)
    TestMothership.healthy(true)
    {_k, events} = heard_until({:good, bundle.hash})
    assert {:verifying, bundle.hash} in events
    assert {:trial, bundle.hash} in events
    assert started?()
    ctx
  end

  test "first start: fetched, checked, started on trial, good when the health rule says", ctx do
    bundle = TestBundles.demo("good", ctx.out)
    start(ctx)
    good!(ctx, bundle)
    assert Store.state(ctx.store)["good"] == bundle.hash
    assert Keel.running() == bundle.hash
    assert System.get_env("KEEL_TEST_RUNS") == bundle.hash
    assert %{from: :test, stack: _} = :persistent_term.get(:demo_app_entered)
    refute File.exists?(Store.download(ctx.store, bundle.layer))
    [kernel] = Map.values(Book.all(ctx.m.book))
    assert kernel.connected and kernel.state == :good
  end

  test "a bundle that does not start goes back, and is not fetched again until retried", ctx do
    bundle = TestBundles.demo("crash", ctx.out)
    TestMothership.offer(bundle)
    start(ctx)
    hash0 = bundle.hash
    assert_receive {:kernel, _, %{step: {:rolled_back, ^hash0, nil, _}} = kernel}, 20_000
    refute started?()
    assert Store.state(ctx.store)["refused"][bundle.hash] =~ "demo_app did not start"

    Keel.Mothership.ask_again(ctx.m.book, kernel.id)
    hash = bundle.hash
    assert_receive {:kernel, _, %{step: {:refused, ^hash, :already_failed, _}}}, 20_000

    Keel.Mothership.retry(ctx.m.book, kernel.id, hash)
    assert_receive {:kernel, _, %{step: {:fetching, ^hash, _, _}}}, 20_000
    assert_receive {:kernel, _, %{step: {:rolled_back, ^hash, nil, _}}}, 20_000
  end

  test "nothing of a link outlives it: what it was fetching stops with it", ctx do
    bundle = TestBundles.demo("good", ctx.out)
    start(ctx)
    link = Process.whereis(Keel.Link)
    # The boot layer does not answer, so the work it began hangs in there.
    :sys.suspend(Stack)
    TestMothership.offer(bundle)
    send(link, :ask_again)
    [_ | _] = pids = eventually_at_work(link, 100)
    stop_supervised!(Keel.Link)
    refute Enum.any?(pids, &Process.alive?/1)
    :sys.resume(Stack)
  end

  defp eventually_at_work(link, n) do
    case :sys.get_state(link).at_work do
      [] when n > 0 -> Process.sleep(20) && eventually_at_work(link, n - 1)
      pids -> pids
    end
  end

  test "a bundle never called good goes back to the good one", ctx do
    first = TestBundles.demo("good", ctx.out, name: "first")
    start(ctx)
    good!(ctx, first)

    second = TestBundles.demo("good", ctx.out, name: "second")
    TestMothership.healthy(false)
    TestMothership.offer(second)
    :sys.replace_state(Stack, &%{&1 | gate_ms: 1_000})
    [kernel] = Map.values(Book.all(ctx.m.book))
    Keel.Mothership.ask_again(ctx.m.book, kernel.id)
    hash = second.hash
    to = first.hash
    assert_receive {:kernel, _, %{step: {:rolled_back, ^hash, ^to, why}}}, 20_000
    assert why =~ "did not prove itself"
    assert Keel.running() == first.hash
    assert started?()
  end

  test "busy: a fetched bundle waits for idle, or for the mothership to say now", ctx do
    first = TestBundles.demo("good", ctx.out, name: "first")
    start(ctx)
    good!(ctx, first)

    :persistent_term.put(:demo_app_waits, "2 of them would be cut off")
    second = TestBundles.demo("good", ctx.out, name: "second")
    TestMothership.offer(second)
    [kernel] = Map.values(Book.all(ctx.m.book))
    Keel.Mothership.ask_again(ctx.m.book, kernel.id)
    hash = second.hash

    assert_receive {:kernel, _, %{step: {:waiting, ^hash}, waits: "2 of them would be cut off"}},
                   20_000

    assert %{"what" => "waiting", "why" => "2 of them would be cut off"} = Stack.standing()
    refute_receive {:kernel, _, %{step: {:loading, ^hash}}}, 500
    assert Keel.running() == first.hash

    Keel.Mothership.now(ctx.m.book, kernel.id, hash)
    assert_receive {:kernel, _, %{step: {:good, ^hash}}}, 20_000
  end

  test "a host with no way yet is not waited on, and is dialed as soon as it gives one", ctx do
    TestMothership.offer(TestBundles.demo("good", ctx.out))
    way = TestMothership.way(ctx.m)
    flag = :atomics.new(1, [])
    ways = fn _ -> if :atomics.get(flag, 1) == 1, do: [main: way], else: [] end

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        start(ctx, ways: ways)
        refute_receive {:kernel, _, %{connected: true}}, 2_500
        :atomics.put(flag, 1, 1)
        # At once, not after the time it gives a way that does not answer
        # (a minute here).
        assert_receive {:kernel, _, %{connected: true}}, 5_000
      end)

    refute log =~ "waiting to hear"
  end

  # Every dial that reached the mothership's authenticate, until `ms` pass
  # with none.
  defp dials(ms, n \\ 0) do
    receive do
      {:dialed, _} -> dials(ms, n + 1)
    after
      ms -> n
    end
  end

  test "a node the mothership does not know says so once, asks again only every unknown_ms, " <>
         "runs its bundle meanwhile, and links the moment it is let in",
       ctx do
    seed = TestBundles.demo("good", ctx.out, name: "seed")
    TestMothership.known(false)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        start(ctx,
          seed: [seed.file],
          unknown_ms: 3_000,
          not_known: &"not known here; every #{&1} ms"
        )

        assert_receive {:dialed, false}, 10_000
        eventually(fn -> Keel.Link.info().unknown == :waiting end, "the node waiting")
        # The way's own backoff (200 ms to 1 s here) is not dialed again: the
        # link is let go until the wait is over.
        dials(0)
        assert dials(2_000) == 0
        assert Stack.info().running == seed.hash and started?()
        refute Keel.Link.info().up

        # Asked again after the wait, refused again: nothing new is said.
        assert_receive {:dialed, false}, 3_000
        eventually(fn -> Keel.Link.info().unknown == :waiting end, "the node waiting again")

        # Let in at the next ask: linked, and dialing as any node again.
        TestMothership.known(true)
        assert_receive {:dialed, true}, 5_000
        assert_receive {:kernel, _, %{connected: true}}, 5_000
        assert Keel.Link.info().unknown == false
      end)

    assert length(String.split(log, "not known here; every 3000 ms")) == 2
    refute log =~ "waiting to hear"
  end

  test "a mothership that cannot be reached is dialed again at the way's own pace, " <>
         "never taken for one that does not know the node",
       ctx do
    start(ctx)
    assert_receive {:kernel, _, %{connected: true}}, 10_000
    port = ctx.m.port

    # The mothership goes away (a restart, the network down) for a while.
    TestMothership.stop(ctx.m)
    eventually(fn -> not Keel.Link.info().up end, "the link down")
    Process.sleep(2_500)
    assert Keel.Link.info().unknown == false
    {:ok, info} = Tether.info(:sys.get_state(Keel.Link).peer)
    assert info.failed_dials >= 2
    refute match?({:refused, _}, info.dial_error)

    # Back at the same address: linked again within the backoff (1 s here).
    m = TestMothership.start(self(), port: port)
    on_exit(fn -> TestMothership.stop(m) end)
    assert_receive {:kernel, _, %{connected: true}}, 3_000
  end

  test "a node not known whose host takes its ways away and gives them back is dialed at once",
       ctx do
    way = TestMothership.way(ctx.m)
    flag = :atomics.new(1, [])
    :atomics.put(flag, 1, 1)
    ways = fn _ -> if :atomics.get(flag, 1) == 1, do: [main: way], else: [] end
    TestMothership.known(false)

    ExUnit.CaptureLog.capture_log(fn ->
      start(ctx, ways: ways, unknown_ms: 60_000)
      eventually(fn -> Keel.Link.info().unknown == :waiting end, "the node waiting")

      # Made one of the mothership's again: the host had no way while it asked.
      :atomics.put(flag, 1, 0)
      Process.sleep(1_500)
      TestMothership.known(true)
      :atomics.put(flag, 1, 1)
      assert_receive {:kernel, _, %{connected: true}}, 5_000
    end)
  end

  test "a bundle for another kernel is not offered, and so not fetched", ctx do
    needs = %{TestBundles.needs() | "build" => "0000000000000000"}
    bundle = TestBundles.demo("good", ctx.out, needs: needs)

    TestMothership.offer(bundle)
    start(ctx)
    hash = bundle.hash
    assert_receive {:kernel, _, %{connected: true, state: :first_boot}}, 20_000
    refute_receive {:kernel, _, %{step: {:fetching, ^hash, _, _}}}, 1_000
    refute started?()
    # Were one offered all the same, the kernel would refuse it unfetched.
    assert Keel.cannot_run(needs, Stack.about()) =~ "cut for another boot layer"
  end

  test "with no mothership it runs its good bundle; with nothing at all, the one it was shipped with",
       ctx do
    seed = TestBundles.demo("good", ctx.out, name: "seed")
    TestMothership.stop(ctx.m)
    start(ctx, seed: [seed.file], ways: fn _ -> [] end)
    eventually(&started?/0, "the shipped bundle starting")
    assert Stack.info().running == seed.hash
    # Taken for good, so a restart runs it from the store.
    assert Store.state(ctx.store)["good"] == seed.hash
    refute Keel.Link.info().up
  end

  test "seed_first: a kernel that dials nothing runs the bundle shipped with it, not an older good one",
       ctx do
    old = TestBundles.demo("good", ctx.out, name: "old")
    seed = TestBundles.demo("good", ctx.out, name: "new")
    TestMothership.stop(ctx.m)
    :ok = Store.usable(ctx.store)
    stored(ctx, [old], %{"good" => old.hash})

    start(ctx, seed: [seed.file], seed_first: true, ways: fn _ -> [] end)
    eventually(&started?/0, "the shipped bundle starting")
    assert Stack.info().running == seed.hash
    assert Store.state(ctx.store)["good"] == seed.hash
    assert Store.state(ctx.store)["previous"] == old.hash
    stop_supervised!(Keel.Link)
    stop_supervised!(Stack)

    # Without it, the good one in the store runs, as on a machine that
    # takes its bundles from its mothership.
    Store.put_state(ctx.store, %{Store.state(ctx.store) | "good" => old.hash})
    start(ctx, seed: [seed.file], ways: fn _ -> [] end)
    eventually(&started?/0, "the stored bundle starting")
    assert Stack.info().running == old.hash
  end

  test "a trial left over at start: back to where it came from, and said at hello", ctx do
    first = TestBundles.demo("good", ctx.out, name: "first")
    second = TestBundles.demo("good", ctx.out, name: "second")
    :ok = Store.usable(ctx.store)

    stored(ctx, [first, second], %{
      "good" => first.hash,
      "trial" => %{"stack" => second.hash, "from" => first.hash, "state" => %{}}
    })

    TestMothership.offer(first)
    start(ctx)
    hash = second.hash
    assert_receive {:kernel, _, %{state: {:rolled_back, ^hash, why}, running: running}}, 20_000
    assert running == first.hash
    assert why =~ "stopped while it was on trial"
    assert started?()
  end
end
