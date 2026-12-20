defmodule LoopyardKernel.LoaderTest do
  # The three traps the spike found, each held here: a JSON manifest, the
  # kernel's own protocols never deleted, and a bundle's protocols
  # consolidated over the kernel's code and its own.
  use LoopyardKernel.Case, async: false

  defp unpacked(home, mode, opts \\ []) do
    bundle = TestBundles.demo(mode, Path.join(home, "out"), opts)
    {:ok, mhash} = Store.install(bundle.hash, bundle.file)
    {:ok, manifest} = Store.verify(bundle.hash, mhash)
    {Store.dir(bundle.hash), manifest}
  end

  defp context, do: %{home: "/tmp/x", bundle: "h", key: :not_kept}

  defp secret, do: apply(DemoRunner, :secret, [])

  test "a struct of the bundle's prints, encodes and says itself as it declares", %{home: home} do
    {dir, manifest} = unpacked(home, "good")
    assert :ok = Loader.mount(dir, manifest, context())

    try do
      # `@derive {Inspect, except: [:token]}`: the token is not printed.
      refute inspect(secret()) =~ "s3cr3t"
      assert inspect(secret()) =~ "DemoRunner.Secret"
      assert JSON.encode!(secret()) == ~s({"name":"x"})
      assert to_string(secret()) == "secret named x"
      # Its entry was called with the context.
      assert %{bundle: "h"} = :persistent_term.get(:demo_runner_entered)

      assert {:demo_runner, _, _} =
               List.keyfind(Application.started_applications(), :demo_runner, 0)
    after
      Loader.unmount(dir, manifest)
    end

    # Out again: none of its modules, its app stopped, the kernel's own
    # protocols still loaded (Logger inspects as it reports).
    refute :code.is_loaded(DemoRunner)
    refute List.keyfind(Application.started_applications(), :demo_runner, 0)
    assert {:file, _} = :code.is_loaded(Inspect)
    assert inspect(%{a: Date.new!(2026, 12, 20)}) =~ "~D[2026-12-20]"

    assert ExUnit.CaptureLog.capture_log(fn ->
             require Logger
             Logger.error("after #{inspect(self())}")
           end) =~ "after"
  end

  test "the trap: without its own consolidated protocols a bundle's struct prints its secret",
       %{home: home} do
    {dir, manifest} = unpacked(home, "good", consolidate: false, name: "unconsolidated")
    assert :ok = Loader.mount(dir, manifest, context())

    try do
      assert inspect(secret()) =~ "s3cr3t"
      assert_raise Protocol.UndefinedError, fn -> to_string(secret()) end
    after
      Loader.unmount(dir, manifest)
    end
  end

  test "an application that does not start is taken out whole", %{home: home} do
    {dir, manifest} = unpacked(home, "crash")
    assert {:error, why} = Loader.mount(dir, manifest, context())
    assert why =~ "demo_runner did not start"
    refute :code.is_loaded(DemoRunner)
    refute Enum.any?(:code.get_path(), &(List.to_string(&1) =~ dir))
    assert inspect(%{ok: true}) == "%{ok: true}"
  end

  test "an entry that fails is a failure like any other", %{home: home} do
    {dir, manifest} = unpacked(home, "good", enter: "Elixir.NoSuchModule", name: "no-entry")
    assert {:error, why} = Loader.mount(dir, manifest, context())
    assert why =~ "its entry raised"
    refute List.keyfind(Application.started_applications(), :demo_runner, 0)
    refute :code.is_loaded(DemoRunner)
  end

  test "a bundle carrying an application the kernel runs is refused", %{home: home} do
    {dir, manifest} = unpacked(home, "good", name: "clash")
    manifest = %{manifest | "apps" => ["tether"]}
    assert {:error, why} = Loader.mount(dir, manifest, context())
    assert why =~ "applications the kernel runs"
    assert {:file, _} = :code.is_loaded(Tether)
  end
end
