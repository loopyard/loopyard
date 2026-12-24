defmodule Keel.StackTest do
  # The boot layer alone, no link: stacks handed to it as a link would hand
  # them, and every way one can fail to prove itself. The same with a link
  # that is itself a layer, in a VM of its own, is `Keel.LinkLayerTest`.
  use Keel.Case, async: false

  @moduletag :capture_log

  setup ctx do
    :persistent_term.put(:demo_app_waits, nil)
    :persistent_term.put(:demo_migrates, :well)
    dir = Path.join(ctx.root, "state")
    File.mkdir_p!(dir)
    {:ok, dir: dir}
  end

  defp start(ctx, opts \\ []) do
    test = self()

    start_supervised!(
      {Stack,
       Keyword.merge(
         [
           store: ctx.store,
           carried: carried(),
           gate_ms: 20_000,
           idle_ms: 100,
           state_dir: ctx.dir,
           stopped: &send(test, {:vm_ends, &1})
         ],
         opts
       )}
    )

    Stack.subscribe()
  end

  # What a link does with an offer: fetch what is missing, hand it over.
  defp offer(ctx, bundle, how \\ :run) do
    offer = Keel.Bundle.offer(Keel.Bundle.read(bundle.files))

    case Stack.consider(offer, how) do
      {:fetch, hashes} ->
        for {layer, file} <- Enum.zip(offer["layers"], bundle.files), layer["hash"] in hashes do
          copy = Path.join(ctx.root, "fetched")
          File.cp!(file, copy)
          :ok = Stack.take(ctx.store, layer["hash"], copy)
        end

        {hashes, Stack.consider(offer, :run)}

      other ->
        {[], other}
    end
  end

  defp step(pattern_fun, ms \\ 20_000) do
    receive do
      {Stack, event} -> if pattern_fun.(event), do: event, else: step(pattern_fun, ms)
    after
      ms -> flunk("the step never came")
    end
  end

  defp kind(kind), do: step(&(elem(&1, 0) == kind))

  defp good!(ctx, bundle) do
    offer(ctx, bundle)
    kind(:trial)
    Stack.good(bundle.hash)
    kind(:good)
  end

  defp on_disk(ctx),
    do:
      ctx.store
      |> Path.join("bundles/*")
      |> Path.wildcard()
      |> Enum.map(&Path.basename/1)
      |> MapSet.new()

  test "only the layers that differ are fetched and swapped", ctx do
    base = TestBundles.base(ctx.out)
    one = TestBundles.demo("good", ctx.out, name: "one", below: [base])
    two = TestBundles.demo("good", ctx.out, name: "two", below: [base])
    start(ctx)
    assert {[_, _], :nothing} = offer(ctx, one)
    kind(:trial)
    Stack.good(one.hash)
    kind(:good)
    under = Process.whereis(DemoBase)
    assert is_pid(under) and started?()

    assert {[layer], :nothing} = offer(ctx, two)
    assert layer == two.layer
    kind(:trial)
    # The one under it never stopped.
    assert Process.whereis(DemoBase) == under
    assert Stack.info().layers == [base.hash, two.layer]

    # Another lowest layer: everything on it goes with it.
    new = TestBundles.base(ctx.out, "newer")
    three = TestBundles.demo("good", ctx.out, name: "three", below: [new])
    Stack.good(two.hash)
    good!(ctx, three)
    assert Process.whereis(DemoBase) != under
    assert apply(DemoBase, :name, []) == "newer"
  end

  for {how, said} <- [
        {"crash", "did not start"},
        {"hang", "did not start within 2 s"},
        {"dies", "demo_app stopped"}
      ] do
    test "a layer that #{how}s on trial is gone back from by itself", ctx do
      base = TestBundles.base(ctx.out)
      first = TestBundles.demo("good", ctx.out, name: "first", below: [base])
      start(ctx, start_ms: 2_000)
      # Room for a slow machine where nothing is meant to hang.
      :sys.replace_state(Stack, &%{&1 | start_ms: 30_000})
      good!(ctx, first)
      :sys.replace_state(Stack, &%{&1 | start_ms: 2_000})

      bad = TestBundles.demo(unquote(how), ctx.out, below: [base])
      offer(ctx, bad)
      id = bad.hash
      to = first.hash
      assert {:rolled_back, ^id, ^to, why} = kind(:rolled_back)
      assert why =~ unquote(said)
      assert Stack.info().running == first.hash
      assert started?()
      assert %{"what" => "went back", "why" => ^why, "name" => _} = Stack.standing()
      # Not taken again until told to.
      assert {[], :nothing} = offer(ctx, bad)
      assert {:refused, ^id, :already_failed, ^why} = kind(:refused)
      refute_received {:vm_ends, _}
    end
  end

  test "an application of the good stack that stops ends the VM, to start again whole", ctx do
    start(ctx)
    good!(ctx, TestBundles.demo("good", ctx.out))
    Process.exit(Process.whereis(DemoApp.Supervisor), :kill)
    assert_receive {:vm_ends, "demo_app stopped"}, 5_000
  end

  test "called good, it is good only once it has run for a while; ended before, it is gone back from",
       ctx do
    base = TestBundles.base(ctx.out)
    [one, two, three] = for n <- ~w(one two three), do: demo(ctx, n, base)
    start(ctx, settle_ms: 0)
    good!(ctx, one)

    :sys.replace_state(Stack, &%{&1 | settle_ms: 1_000})
    offer(ctx, two)
    kind(:trial)
    at = System.monotonic_time(:millisecond)
    Stack.good(two.hash)
    assert Stack.info().state == :trial
    assert Store.state(ctx.store)["trial"]["from"] == one.hash
    # What comes meanwhile is asked for again after it.
    assert {[], :later} = offer(ctx, three)
    kind(:good)
    assert System.monotonic_time(:millisecond) - at > 900
    assert Store.state(ctx.store)["trial"] == nil

    :sys.replace_state(Stack, &%{&1 | settle_ms: 60_000})
    offer(ctx, three)
    kind(:trial)
    Stack.good(three.hash)
    Process.exit(Process.whereis(DemoApp.Supervisor), :kill)
    assert {:rolled_back, _, _, "demo_app stopped"} = kind(:rolled_back)
    assert Stack.info().running == two.hash
    refute_received {:vm_ends, _}
  end

  test "a good one that ends start after start is gone back from; one stopped on purpose is not",
       ctx do
    base = TestBundles.base(ctx.out)
    [one, two] = for n <- ~w(one two), do: demo(ctx, n, base)
    start(ctx)
    for s <- [one, two], do: good!(ctx, s)
    id = two.hash
    to = one.hash

    # Three starts that did not last are three of these in a row; a node
    # stopped in order, or that says it is leaving, starts from none.
    again = fn n ->
      stop_supervised!(Stack)
      assert Store.started(ctx.store) == nil
      if n > 0, do: Store.started(ctx.store, {id, n})
      start(ctx, settle_ms: 60_000)
      Stack.info()
    end

    assert again.(0).running == id
    assert Store.started(ctx.store) == {id, 1}
    Stack.leaving()
    assert again.(2).running == id
    assert Store.started(ctx.store) == {id, 3}

    assert %{running: ^to, state: {:rolled_back, ^id, why}} = again.(3)
    assert why =~ "ended 3 times in a row"
    assert {:rolled_back, ^id, ^to, ^why} = kind(:rolled_back)
    assert %{"good" => ^to, "previous" => nil} = Store.state(ctx.store)
    assert {[], :nothing} = offer(ctx, two)
    assert {:refused, ^id, :already_failed, ^why} = kind(:refused)

    # The only one there is runs, however it does.
    stop_supervised!(Stack)
    Store.started(ctx.store, {to, 9})
    start(ctx)
    assert Stack.info().running == to
  end

  defp demo(ctx, name, base), do: TestBundles.demo("good", ctx.out, name: name, below: [base])

  test "a layer cut for another stack below it is not run", ctx do
    one = TestBundles.base(ctx.out, "one")
    other = TestBundles.base(ctx.out, "other")
    app = TestBundles.demo("good", ctx.out, below: [one])
    start(ctx)
    mixed = %{app | files: [other.file, app.file]}
    assert {[], :nothing} = offer(ctx, mixed)
    assert {:refused, _, :wrong_runtime, why} = kind(:refused)
    assert why =~ "cut to stand on"
  end

  test "it asks for a library of the runtime that is not lent: refused before it loads", ctx do
    start(ctx)
    bundle = TestBundles.demo("good", ctx.out)
    good!(ctx, bundle)

    {:ok, manifest} =
      Store.verify(ctx.store, bundle.layer, Store.state(ctx.store)["manifests"][bundle.layer])

    assert {:error, "it asks for ssl, which this node does not lend"} =
             Loader.mount("/none", %{manifest | "apps" => [], "runtime" => ["ssl"]}, %{})
  end

  describe "what is kept on disk" do
    test "the current, the good one before it and one more; nothing goes before the new is good",
         ctx do
      base = TestBundles.base(ctx.out)

      stacks =
        for n <- 1..5, do: TestBundles.demo("good", ctx.out, name: "n#{n}", below: [base])

      start(ctx)
      [a, b, c, d, e] = stacks
      for s <- [a, b, c, d], do: good!(ctx, s)
      layers = &MapSet.new([base.hash | Enum.map(&1, fn s -> s.layer end)])
      assert on_disk(ctx) == layers.([b, c, d])

      # On trial: what was kept still is, the fallback above all.
      offer(ctx, e)
      kind(:trial)
      assert on_disk(ctx) == layers.([b, c, d, e])
      Stack.good(e.hash)
      kind(:good)
      eventually(fn -> on_disk(ctx) == layers.([c, d, e]) end, "the oldest going")
      st = Store.state(ctx.store)
      assert {st["good"], st["previous"], st["older"]} == {e.hash, d.hash, c.hash}
      assert Enum.sort(Map.keys(st["stacks"])) == Enum.sort([c.hash, d.hash, e.hash])
      assert Path.wildcard(Path.join(ctx.store, "downloads/*")) == []
    end

    test "one that failed goes, and one passed over while it waited; what runs never does", ctx do
      start(ctx)
      good = TestBundles.demo("good", ctx.out, name: "good")
      good!(ctx, good)
      bad = TestBundles.demo("crash", ctx.out)
      offer(ctx, bad)
      kind(:rolled_back)
      eventually(fn -> on_disk(ctx) == MapSet.new([good.layer]) end, "the bad one going")

      :persistent_term.put(:demo_app_waits, "1 of them would be cut off")

      for n <- 1..4 do
        offer(ctx, TestBundles.demo("good", ctx.out, name: "waits#{n}"))
        assert {:waiting, id} = kind(:waiting)
        {:waiting, ^id, "1 of them would be cut off"} = kind(:waiting)
      end

      assert MapSet.size(on_disk(ctx)) == 2
      assert Stack.info().running == good.hash
    end
  end

  describe "state whose format changes" do
    @state %{
      "name" => "demo",
      "version" => 2,
      "reads" => [1, 2],
      "migrate" => "Elixir.DemoApp.State"
    }

    setup ctx do
      File.write!(Path.join(ctx.dir, "ledger.txt"), "a\nb\n")
      File.mkdir_p!(Path.join(ctx.dir, "queue/deep"))
      File.write!(Path.join(ctx.dir, "queue/deep/1"), "one")
      File.chmod!(Path.join(ctx.dir, "queue/deep/1"), 0o600)
      File.write!(Path.join(ctx.dir, "other"), "not touched")
      old = TestBundles.demo("good", ctx.out, name: "old")
      new = TestBundles.demo("good", ctx.out, name: "new", state: @state)
      {:ok, old: old, new: new}
    end

    # Every file and what is in it, its mode, as `find` would list it.
    defp tree(dir) do
      for path <- Path.wildcard(Path.join(dir, "**"), match_dot: true), into: %{} do
        stat = File.lstat!(path)

        {Path.relative_to(path, dir),
         {stat.type, stat.mode, stat.type == :regular && File.read!(path)}}
      end
    end

    test "it is changed before the layer starts, once, and the copy goes when it is good", ctx do
      start(ctx)
      good!(ctx, ctx.old)
      offer(ctx, ctx.new)
      assert {:migrated, _, "demo 1 to 2"} = kind(:migrated)
      kind(:trial)
      assert File.read!(Path.join(ctx.dir, "ledger.json")) == ~s(["a","b"])
      refute File.exists?(Path.join(ctx.dir, "ledger.txt"))
      assert File.exists?(Path.join(ctx.store, "snapshot/demo/index.json"))
      Stack.good(ctx.new.hash)
      kind(:good)
      eventually(fn -> not File.exists?(Path.join(ctx.store, "snapshot")) end, "the copy going")
      assert Stack.info().numbers == "demo 2"

      # Again from the store: nothing to change.
      stop_supervised!(Stack)
      File.write!(Path.join(ctx.dir, "ledger.json"), ~s(["c"]))
      start(ctx)
      eventually(fn -> Stack.info().running == ctx.new.hash end)
      assert File.read!(Path.join(ctx.dir, "ledger.json")) == ~s(["c"])

      # A layer that says nothing of state it does not read is not stopped
      # by it; one that says it reads only format 1 is refused.
      one = %{@state | "version" => 1, "reads" => [1]}
      offer(ctx, TestBundles.demo("good", ctx.out, name: "older", state: one))
      assert {:rolled_back, _, _, why} = kind(:rolled_back)
      assert why =~ "in format 2, which it does not read"
      assert Stack.info().running == ctx.new.hash
      assert Stack.info().numbers == "demo 2"
    end

    test "not called good: all of it is back as it was before the old stack starts", ctx do
      start(ctx, gate_ms: 1_500)
      before = tree(ctx.dir)
      good!(ctx, ctx.old)
      offer(ctx, ctx.new)
      kind(:trial)
      # The new code writes its own, meanwhile.
      File.write!(Path.join(ctx.dir, "ledger.json"), ~s(["a","b","new"]))
      File.mkdir_p!(Path.join(ctx.dir, "queue"))
      File.write!(Path.join(ctx.dir, "queue/new"), "new")
      assert {:undone, _, _} = kind(:undone)
      assert {:rolled_back, _, _, why} = kind(:rolled_back)
      assert why =~ "did not prove itself"
      assert tree(ctx.dir) == before
      assert Stack.info().numbers == nil
      assert Stack.info().running == ctx.old.hash
    end

    for {how, said} <- [
          badly: "its migration failed: no room",
          raises: "its migration raised RuntimeError",
          halts: "did not start within"
        ] do
      test "a migration that #{how} half way leaves the old state and the old stack", ctx do
        start(ctx)
        before = tree(ctx.dir)
        good!(ctx, ctx.old)
        :persistent_term.put(:demo_migrates, unquote(how))
        if unquote(how) == :halts, do: :sys.replace_state(Stack, &%{&1 | start_ms: 2_000})
        offer(ctx, ctx.new)
        assert {:rolled_back, _, _, why} = kind(:rolled_back)
        assert why =~ unquote(said)
        refute why =~ "secret"
        assert tree(ctx.dir) == before
        assert Stack.info().running == ctx.old.hash and started?()

        # Told to try again, from the same start: it goes well now.
        :persistent_term.put(:demo_migrates, :well)
        :sys.replace_state(Stack, &%{&1 | start_ms: 30_000})
        offer(ctx, ctx.new, :retry)
        kind(:trial)
        assert File.read!(Path.join(ctx.dir, "ledger.json")) == ~s(["a","b"])
      end
    end

    test "the VM dies in the trial: the next start puts it back first", ctx do
      start(ctx)
      before = tree(ctx.dir)
      good!(ctx, ctx.old)
      offer(ctx, ctx.new)
      kind(:trial)
      assert tree(ctx.dir) != before
      ledger = File.read!(Path.join(ctx.store, "state.json"))
      # As a VM that is killed leaves it.
      stop_supervised!(Stack)
      assert File.read!(Path.join(ctx.store, "state.json")) == ledger
      start(ctx)
      eventually(fn -> Stack.info().running == ctx.old.hash end)
      assert tree(ctx.dir) == before
      assert {:rolled_back, _, why} = Stack.info().state
      assert why =~ "stopped while it was on trial"
      assert {:undone, _, _} = kind(:undone)
      assert {:rolled_back, _, _, _} = kind(:rolled_back)
    end

    test "a program's own stack that migrated is undone by the program before it", ctx do
      # The program on trial: its seed migrates; it is not good until the
      # mothership says so, though nothing here is on trial.
      stored(ctx, [ctx.old], %{"good" => ctx.old.hash})
      before = tree(ctx.dir)
      start(ctx, seed: [ctx.new.file], seed_first: true)
      eventually(fn -> Stack.info().running == ctx.new.hash end)
      assert Stack.info().state == :trial
      stop_supervised!(Stack)

      # Started again as the same program: gone on with, nothing undone.
      start(ctx, seed: [ctx.new.file], seed_first: true)
      eventually(fn -> Stack.info().running == ctx.new.hash end)
      assert tree(ctx.dir) != before
      stop_supervised!(Stack)

      # The launcher went back: the program before, another build.
      Store.put_state(ctx.store, put_in(Store.state(ctx.store), ["undo", "build"], "another"))
      start(ctx)
      eventually(fn -> Stack.info().running == ctx.old.hash end)
      assert tree(ctx.dir) == before
      assert Stack.info().state == :good
    end

    test "more than can be kept a copy of: refused, nothing touched", ctx do
      big = Path.join(ctx.dir, "queue/big")
      {:ok, io} = File.open(big, [:write, :raw])
      {:ok, _} = :file.position(io, 65 * 1024 * 1024)
      :ok = :file.truncate(io)
      File.close(io)
      start(ctx)
      good!(ctx, ctx.old)
      offer(ctx, ctx.new)
      assert {:rolled_back, _, _, why} = kind(:rolled_back)
      assert why =~ "more state than can be kept a copy of"
      assert File.exists?(Path.join(ctx.dir, "ledger.txt"))
      refute File.exists?(Path.join(ctx.store, "snapshot"))
    end
  end
end
