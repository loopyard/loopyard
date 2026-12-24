defmodule Keel.LocalTest do
  # A one-shot command runs the bundle the kernel runs, from disk, with no
  # link: the one named in the environment, else good, else shipped.
  use Keel.Case, async: false

  defp opts(ctx, more \\ []),
    do: [store: ctx.store, carried: carried(), running_env: "KEEL_LOCAL_RUNS"] ++ more

  setup do
    System.delete_env("KEEL_LOCAL_RUNS")
    on_exit(fn -> System.delete_env("KEEL_LOCAL_RUNS") end)
    :ok
  end

  defp unmount(ctx, more) do
    {:ok, _id, layers} = Keel.Local.choose(opts(ctx, more))
    for {hash, manifest} <- layers, do: Loader.unmount(Store.dir(ctx.store, hash), manifest)
  end

  test "with nothing in the store, the bundle the kernel was shipped with", ctx do
    seed = TestBundles.demo("good", ctx.out, name: "seed")
    assert 2 == Keel.Local.run(["a", "b"], opts(ctx, seed: [seed.file]))
    assert :persistent_term.get(:demo_app_ran) == ["a", "b"]
    assert Keel.running() == seed.hash
    unmount(ctx, seed: [seed.file])
  end

  test "the one the kernel runs, named in the environment, before the good one", ctx do
    good = TestBundles.demo("good", ctx.out, name: "good")
    trial = TestBundles.demo("good", ctx.out, name: "trial")
    stored(ctx, [good, trial], %{"good" => good.hash})

    assert {:ok, hash, _} = Keel.Local.choose(opts(ctx))
    assert hash == good.hash
    System.put_env("KEEL_LOCAL_RUNS", trial.hash)
    assert {:ok, hash, _} = Keel.Local.choose(opts(ctx))
    assert hash == trial.hash

    # One changed on disk is passed over.
    [beam | _] =
      Path.wildcard(Path.join(Store.dir(ctx.store, trial.layer), "lib/demo_app/ebin/*.beam"))

    File.write!(beam, "changed")
    assert {:ok, hash, _} = Keel.Local.choose(opts(ctx))
    assert hash == good.hash
  end

  test "nothing it can run: said, not crashed", ctx do
    assert {:error, text} = Keel.Local.run([], opts(ctx))
    assert text =~ "no stack"
  end
end
