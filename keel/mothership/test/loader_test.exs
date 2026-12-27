defmodule Keel.LoaderTest do
  # The traps the spike found, each held here, and the rule that a bundle
  # adds code and never replaces the kernel's.
  use Keel.Case, async: false

  defp unpacked(ctx, mode, opts \\ []) do
    bundle = TestBundles.demo(mode, ctx.out, opts)
    :ok = Store.usable(ctx.store)
    {:ok, mhash} = Store.install(ctx.store, bundle.layer, bundle.file)
    {:ok, manifest} = Store.verify(ctx.store, bundle.layer, mhash)
    {Store.dir(ctx.store, bundle.layer), manifest}
  end

  defp context, do: %{bundle: "h", key: :not_kept}
  defp secret, do: apply(DemoApp, :secret, [])

  test "a struct of the bundle's prints, encodes and says itself as it declares", ctx do
    {dir, manifest} = unpacked(ctx, "good")
    assert :ok = Loader.mount(dir, manifest, context())

    try do
      refute inspect(secret()) =~ "s3cr3t"
      assert JSON.encode!(secret()) == ~s({"name":"x"})
      assert to_string(secret()) == "secret named x"
      assert %{bundle: "h"} = :persistent_term.get(:demo_app_entered)
      assert started?()
    after
      Loader.unmount(dir, manifest)
    end

    refute :code.is_loaded(DemoApp)
    refute started?()
    assert {:file, _} = :code.is_loaded(Inspect)
    assert inspect(%{a: Date.new!(2026, 12, 20)}) =~ "~D[2026-12-20]"
  end

  test "the trap: without its own consolidated protocols a bundle's struct prints its secret",
       ctx do
    {dir, manifest} = unpacked(ctx, "good", consolidate: false, name: "unconsolidated")
    assert :ok = Loader.mount(dir, manifest, context())

    try do
      assert inspect(secret()) =~ "s3cr3t"
      assert_raise Protocol.UndefinedError, fn -> to_string(secret()) end
    after
      Loader.unmount(dir, manifest)
    end
  end

  test "an application that does not start is taken out whole", ctx do
    {dir, manifest} = unpacked(ctx, "crash")
    assert {:error, why} = Loader.mount(dir, manifest, context())
    assert why =~ "demo_app did not start"
    refute :code.is_loaded(DemoApp)
    refute Enum.any?(:code.get_path(), &(List.to_string(&1) =~ dir))
  end

  test "an entry that fails says its kind, never what it was given", ctx do
    {dir, manifest} = unpacked(ctx, "good", enter: "Elixir.NoSuchModule", name: "no-entry")
    assert {:error, why} = Loader.mount(dir, manifest, %{key: "PRIVATE-KEY-BYTES"})
    assert why =~ "its entry raised UndefinedFunctionError"
    refute why =~ "PRIVATE"
    refute started?()
  end

  test "a bundle may not carry an application the kernel has", ctx do
    {dir, manifest} = unpacked(ctx, "good", name: "clash")
    assert {:error, why} = Loader.allowed(dir, %{manifest | "apps" => ["keel_link"]})
    assert why =~ "applications the kernel has"
    assert {:error, _} = Loader.mount(dir, %{manifest | "apps" => ["crypto"]}, context())
    assert List.to_string(:code.which(Tether)) =~ "tether"
  end

  test "a bundle may not carry a module the kernel has: its own, Tether's, :crypto's", ctx do
    for {mod, name} <- [
          {Keel.Store, "own"},
          {Tether, "tether"},
          {:crypto, "crypto"},
          {:ssl, "ssl"}
        ] do
      {_file, bin} = {nil, elem(:code.get_object_code(mod), 1)}
      beam = "lib/demo_app/ebin/#{mod}.beam"
      {dir, manifest} = unpacked(ctx, "good", name: "shadow-" <> name, files: [{beam, bin}])
      assert {:error, why} = Loader.mount(dir, manifest, context()), name
      assert why =~ "modules the kernel has"
      # Refused before anything loaded: the kernel's own is still the one.
      assert :code.which(mod) != Path.join(dir, beam) |> String.to_charlist()
      refute started?()
    end
  end

  test "the same code cut in two VMs is one bundle" do
    # A flag's name is an atom before Elixir is loaded: each VM holds these
    # in its own order, as two builds' do.
    cut = fn atoms ->
      code = """
      ebin = to_string(:code.lib_dir(:elixir, :ebin))
      IO.write(:erlang.phash2(Keel.Bundle.consolidate([ebin])))
      """

      flags = ["--erl", Enum.map_join(atoms, " ", &"-#{&1} 1")]
      paths = Enum.flat_map(:code.get_path(), &["-pa", to_string(&1)])
      {out, 0} = System.cmd("elixir", flags ++ paths ++ ["-e", code])
      out
    end

    atoms = ~w(tuple fun negation union optional bitmap)
    assert cut.(atoms) == cut.(Enum.reverse(atoms))
  end

  test "consolidated/ holds only protocols", ctx do
    bin = elem(:code.get_object_code(Keel.Store), 1)

    {dir, manifest} =
      unpacked(ctx, "good",
        name: "not-protocol",
        files: [{"consolidated/Elixir.Keel.Store.beam", bin}]
      )

    assert {:error, why} = Loader.mount(dir, manifest, context())
    assert why =~ "not a protocol"
    assert function_exported?(Keel.Store, :install, 3)
  end

  test "confined, the code path holds only what is loaded and the consolidated protocols", ctx do
    extra = Path.join(ctx.root, "other_app/ebin")
    File.mkdir_p!(extra)
    true = :code.add_patha(String.to_charlist(extra))
    taken = Loader.confine()
    assert extra in taken
    refute Enum.any?(:code.get_path(), &(List.to_string(&1) == extra))
    assert List.to_string(:code.which(Keel.Store)) =~ "keel"
    for path <- taken, do: :code.add_pathz(String.to_charlist(path))
  end
end
