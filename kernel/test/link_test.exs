defmodule LoopyardKernel.LinkTest do
  # The state machine against a stand-in server (`LoopyardKernel.TestServer`):
  # over TLS 1.3 with keys both ways, as for real.
  use LoopyardKernel.Case, async: false

  setup %{home: home} do
    server = TestServer.start(self())
    on_exit(fn -> Process.exit(server.listener, :shutdown) end)
    write_settings(home, server.port, server.pin)
    {:ok, server: server, out: Path.join(home, "out")}
  end

  defp write_settings(home, port, pin) do
    # The kernel dials one above the machine link it is told.
    File.write!(
      Path.join(home, "kernel.json"),
      JSON.encode!(%{"link" => "127.0.0.1:#{port - 1}", "server" => "Test"})
    )

    File.write!(Path.join(home, "server-key"), pin)
  end

  defp start(opts \\ []) do
    start_supervised!(
      {LoopyardKernel.Link, Keyword.merge([gate_ms: 20_000, switch_ms: 60_000], opts)}
    )
  end

  defp started?, do: List.keymember?(Application.started_applications(), :demo_runner, 0)

  # Hello, then everything said until `until` arrives.
  defp said_until(until, timeout \\ 20_000) do
    receive do
      {:progress, pid, ^until} ->
        {pid, [until]}

      {:progress, _pid, other} ->
        with {pid, rest} <- said_until(until, timeout), do: {pid, [other | rest]}
    after
      timeout -> flunk("never said #{inspect(until)}")
    end
  end

  defp good!(bundle) do
    TestServer.answer({:run, TestBundles.offer(bundle), bundle.file})
    start()
    assert_receive {:hello, _, about, nil, :first_boot}, 20_000
    assert LoopyardKernel.Contract.about?(about)
    {pid, events} = said_until({:trial, bundle.hash})
    assert {:fetching, _, 0, _} = hd(events)
    assert {:verifying, bundle.hash} in events
    assert {:loading, bundle.hash} in events
    assert started?()
    Tether.cast(pid, {:good, bundle.hash})
    said_until({:good, bundle.hash})
    pid
  end

  test "first start: fetched, checked, started on trial, good when the server says", ctx do
    bundle = TestBundles.demo("good", ctx.out)
    good!(bundle)
    assert Store.state()["good"] == bundle.hash
    assert Store.state()["trial"] == nil
    assert LoopyardKernel.running() == bundle.hash
    # The download is gone; the bundle is kept.
    refute File.exists?(Store.download(bundle.hash))
    assert File.dir?(Store.dir(bundle.hash))
  end

  test "a bundle that does not start goes back, and is not fetched again until retried", ctx do
    bundle = TestBundles.demo("crash", ctx.out)
    TestServer.answer({:run, TestBundles.offer(bundle), bundle.file})
    start()
    {pid, _} = said_until({:loading, bundle.hash})
    assert_receive {:progress, ^pid, {:rolled_back, hash, nil, why}}, 20_000
    assert hash == bundle.hash
    assert why =~ "demo_runner did not start"
    refute started?()
    assert Store.state()["refused"][bundle.hash] == why

    # Offered again: refused unfetched, and it says how it got here.
    flush_parts()
    Tether.cast(pid, :ask_again)
    assert_receive {:hello, ^pid, _, nil, {:rolled_back, ^hash, ^why}}, 20_000
    assert_receive {:progress, ^pid, {:refused, ^hash, :already_failed, ^why}}, 20_000
    refute_received {:part, _}

    # Told to retry: fetched and tried again.
    TestServer.answer({:retry, TestBundles.offer(bundle), bundle.file})
    Tether.cast(pid, :ask_again)
    assert_receive {:part, 0}, 20_000
    assert_receive {:progress, ^pid, {:rolled_back, ^hash, nil, _}}, 20_000
  end

  test "a bundle that never reaches the server goes back to the good one", ctx do
    first = TestBundles.demo("good", ctx.out, name: "first")
    pid = good!(first)

    second = TestBundles.demo("good", ctx.out, name: "second")
    TestServer.answer({:run, TestBundles.offer(second), second.file})
    :sys.replace_state(LoopyardKernel.Link, &%{&1 | gate_ms: 1_000})
    Tether.cast(pid, :ask_again)
    said_until({:trial, second.hash})
    # No good: the gate runs out.
    assert_receive {:progress, ^pid, {:rolled_back, hash, to, why}}, 20_000
    assert {hash, to} == {second.hash, first.hash}
    assert why =~ "did not reach Test"
    assert LoopyardKernel.running() == first.hash
    assert started?()
    assert Store.state()["good"] == first.hash
  end

  test "a bundle for another runtime is refused unfetched", ctx do
    bundle = TestBundles.demo("good", ctx.out)
    needs = %{TestBundles.needs() | "build" => "0000000000000000"}
    TestServer.answer({:run, TestBundles.offer(bundle, needs), bundle.file})
    start()

    {_pid, _} =
      said_until(
        {:refused, bundle.hash, :wrong_runtime,
         "it was cut for another kernel (0000000000000000), and this one is #{LoopyardKernel.build()}"}
      )

    refute_received {:part, _}
    refute started?()
  end

  test "bytes that do not match the offered hash are refused", ctx do
    bundle = TestBundles.demo("good", ctx.out)
    lie = String.duplicate("ef", 32)
    TestServer.answer({:run, %{TestBundles.offer(bundle) | "hash" => lie}, bundle.file})
    start()
    assert_receive {:progress, _pid, {:refused, ^lie, :hash_mismatch, _}}, 20_000
    refute File.exists?(Store.dir(lie))
    assert Store.state()["refused"][lie]
  end

  test "with no server it runs its good bundle from disk", ctx do
    bundle = TestBundles.demo("good", ctx.out)
    {:ok, mhash} = Store.install(bundle.hash, bundle.file)

    Store.put_state(%{
      Store.state()
      | "good" => bundle.hash,
        "manifests" => %{bundle.hash => mhash}
    })

    write_settings(ctx.home, 1, ctx.server.pin)
    start()
    eventually(&started?/0, "the good bundle starting from disk")
    assert LoopyardKernel.Link.info().running == bundle.hash
    refute LoopyardKernel.Link.info().up
  end

  test "a trial left over at start: back to where it came from, and said at hello", ctx do
    first = TestBundles.demo("good", ctx.out, name: "first")
    second = TestBundles.demo("good", ctx.out, name: "second")
    {:ok, m1} = Store.install(first.hash, first.file)
    {:ok, m2} = Store.install(second.hash, second.file)

    Store.put_state(%{
      Store.state()
      | "good" => first.hash,
        "trial" => %{"hash" => second.hash, "from" => first.hash},
        "manifests" => %{first.hash => m1, second.hash => m2}
    })

    start()
    hash = second.hash
    running = first.hash
    assert_receive {:hello, _, _, ^running, {:rolled_back, ^hash, why}}, 20_000
    assert why =~ "stopped while it was on trial"
    assert started?()
  end

  test "started as its own application with a good bundle on disk, it does not hang", ctx do
    bundle = TestBundles.demo("good", ctx.out)
    {:ok, mhash} = Store.install(bundle.hash, bundle.file)

    Store.put_state(%{
      Store.state()
      | "good" => bundle.hash,
        "manifests" => %{bundle.hash => mhash}
    })

    write_settings(ctx.home, 1, ctx.server.pin)

    Application.stop(:loopyard_kernel)
    Application.put_env(:loopyard_kernel, :boot, true)

    on_exit(fn ->
      Application.stop(:loopyard_kernel)
      Application.put_env(:loopyard_kernel, :boot, false)
      Application.ensure_all_started(:loopyard_kernel)
    end)

    task = Task.async(fn -> Application.ensure_all_started(:loopyard_kernel) end)
    assert {:ok, {:ok, _}} = Task.yield(task, 30_000)
    eventually(&started?/0, "the bundle starting")
    Application.stop(:loopyard_kernel)
    refute started?()
  end

  defp flush_parts do
    receive do
      {:part, _} -> flush_parts()
    after
      0 -> :ok
    end
  end
end
