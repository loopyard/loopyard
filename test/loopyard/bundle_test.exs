defmodule Loopyard.BundleTest do
  # The layers a machine runs, cut from this build as `mix package` cuts
  # the server's: the same source gives the same bytes, and the manifests
  # say what the boot layer needs to know before it runs any of it.
  use ExUnit.Case, async: false

  alias Loopyard.Bundle
  alias Keel.Contract

  @moduletag :tmp_dir

  defp lib(app), do: List.to_string(:code.lib_dir(app))

  defp manifest(file) do
    {:ok, [{_, json}]} =
      :erl_tar.extract(String.to_charlist(file), [
        :memory,
        :compressed,
        files: [~c"manifest.json"]
      ])

    JSON.decode!(json)
  end

  test "cut twice, the same bytes", %{tmp_dir: dir} do
    one = Bundle.cut(&lib/1, Path.join(dir, "one"), name: "test")
    two = Bundle.cut(&lib/1, Path.join(dir, "two"), name: "test")
    assert one.hash == two.hash
    assert one.hash == Keel.stack_id(Enum.map(one.layers, & &1.hash))

    for {a, b} <- Enum.zip(one.layers, two.layers) do
      assert File.read!(a.path) == File.read!(b.path)
      assert Keel.Transfer.sha_file(a.path) == a.hash
    end
  end

  test "the link, then the runner on it, less what the boot layer carries", %{tmp_dir: dir} do
    cut = Bundle.cut(&lib/1, dir, name: "test")
    [link, runner] = for layer <- cut.layers, do: manifest(layer.path)

    assert link["apps"] == ~w(keel_link loopyard_link telemetry tether)
    assert link["enter"] == "Elixir.LoopyardLink"
    assert link["name"] == "link"
    assert "ssl" in link["runtime"]
    assert link["needs"]["on"] == "none"

    assert "loopyard_runner" in runner["apps"]
    for app <- link["apps"], do: refute(app in runner["apps"])
    assert runner["start"] == ["loopyard_runner"]
    assert runner["enter"] == "Elixir.LoopyardRunner.UnderKernel"
    assert runner["wire"] == Loopyard.Wire.version()
    assert runner["state"] == LoopyardRunner.UnderKernel.state()
    assert runner["needs"]["on"] == Keel.stack_id([hd(cut.layers).hash])
    # For each core's use (`LoopyardRunner.OS.per_cpu/0`).
    assert "os_mon" in runner["runtime"]

    for m <- [link, runner] do
      for app <- ~w(loopyard_kernel keel elixir kernel stdlib ssl),
          do: refute(app in m["apps"])

      # Cut for this boot layer: the build read off the beams on disk is the
      # one the loaded one says it is (the MD5 a module was loaded with is
      # the one `:beam_lib` reads from its file).
      assert Enum.sort(Map.keys(m["needs"])) == ~w(build elixir on otp)
      assert m["needs"]["build"] == LoopyardKernel.about()["build"]

      # Protocols consolidated over the code under it and its own.
      assert "consolidated/Elixir.Inspect.beam" in Map.keys(m["files"])
      assert "consolidated/Elixir.JSON.Encoder.beam" in Map.keys(m["files"])

      # Only what the boot layer accepts, each with its hash.
      for {path, sha} <- m["files"] do
        assert path =~ ~r{^(lib/[a-z_0-9]+/(ebin|priv)/|consolidated/)}
        assert Keel.hash?(sha)
      end
    end

    assert Keel.Bundle.cannot_run(cut, LoopyardKernel.about()) == nil
  end

  # Forwarded ports change with the software: their code is the runner's,
  # and none of it the boot layer's or the link's. A change to it alone is
  # one new layer on the same link, never a new program.
  test "ports code is the runner's, and changing it leaves the link and the boot layer alone",
       %{tmp_dir: dir} do
    ports = [LoopyardRunner.Forward, LoopyardRunner.Ports, LoopyardRunner.Link.Handler]

    kernel_modules =
      for {_app, mods} <- LoopyardKernel.carried().exact, {mod, _md5} <- mods, do: mod

    for mod <- ports, do: refute(mod in kernel_modules)
    refute Enum.any?(kernel_modules, &(inspect(&1) =~ ~r/^LoopyardRunner|^Loopyard\.Ports/))
    assert function_exported?(LoopyardRunner.Link.Handler, :handle_stream, 2)

    before = Bundle.cut(&lib/1, Path.join(dir, "before"), name: "test")
    files = manifest(List.last(before.layers).path)["files"]
    for mod <- ports, do: assert(Map.has_key?(files, "lib/loopyard_runner/ebin/#{mod}.beam"))

    # The same runner with one function more in Forward, compiled from
    # its own debug info without loading it here.
    copy = Path.join(dir, "loopyard_runner")
    File.cp_r!(lib(:loopyard_runner), copy)
    beam = Path.join([copy, "ebin", "Elixir.LoopyardRunner.Forward.beam"])

    {:ok, {mod, [debug_info: {:debug_info_v1, backend, data}]}} =
      :beam_lib.chunks(String.to_charlist(beam), [:debug_info])

    {:ok, forms} = backend.debug_info(:erlang_v1, mod, data, [])
    changed = {:function, 1, :changed, 0, [{:clause, 1, [], [], [{:atom, 1, true}]}]}

    forms =
      Enum.flat_map(forms, fn
        {:attribute, _, :module, _} = m -> [m, {:attribute, 1, :export, [{:changed, 0}]}]
        form -> [form]
      end) ++ [changed]

    {:ok, ^mod, bin} = :compile.forms(forms, [:binary, :debug_info])
    File.write!(beam, bin)

    lib = fn
      :loopyard_runner -> copy
      app -> lib(app)
    end

    after_ = Bundle.cut(lib, Path.join(dir, "after"), name: "test")
    changed_files = manifest(List.last(after_.layers).path)["files"]

    assert after_.hash != before.hash
    assert hd(after_.layers).hash == hd(before.layers).hash
    assert after_.build == before.build
    assert after_.build == LoopyardKernel.about()["build"]

    assert for({path, sha} <- changed_files, files[path] != sha, do: path) ==
             ["lib/loopyard_runner/ebin/Elixir.LoopyardRunner.Forward.beam"]
  end

  # The allow rule (`Keel.Loader.allowed/2`), with Loopyard's boot layer
  # and the link under a layer: neither, nor OTP, can come in a layer above
  # them, as an application or as one module under another application's
  # name. Checked before anything is loaded.
  test "a layer cannot carry or shadow the boot layer, the link under it, or OTP", %{
    tmp_dir: dir
  } do
    for mod <- [
          LoopyardKernel,
          LoopyardLink.MachineKey,
          Loopyard.Pin,
          Keel.Link,
          Keel.Loader,
          Tether.Stream,
          :ssl,
          :lists,
          Kernel
        ] do
      bundle = Path.join(dir, "shadow-#{mod}")
      ebin = Path.join([bundle, "lib", "thing", "ebin"])
      File.mkdir_p!(ebin)
      {^mod, bin, _} = :code.get_object_code(mod)
      File.write!(Path.join(ebin, "#{mod}.beam"), bin)

      assert {:error, why} = Keel.Loader.allowed(bundle, %{"apps" => ["thing"]}), inspect(mod)
      assert why =~ "modules the kernel has"
    end

    for app <- ~w(loopyard_kernel loopyard_link keel tether ssl crypto) do
      assert {:error, why} = Keel.Loader.allowed(Path.join(dir, "none"), %{"apps" => [app]})
      assert why =~ "applications the kernel has"
    end
  end

  test "served part by part, the parts are the layer", %{tmp_dir: dir} do
    cut = Bundle.cut(&lib/1, dir, name: "served", apps: [:castore, :hpax, :mint])
    Application.put_env(:loopyard, :bundle, dir)
    on_exit(fn -> Application.delete_env(:loopyard, :bundle) end)

    bundle = Bundle.current()
    assert bundle.hash == cut.hash
    offer = Bundle.offer(bundle)
    assert Contract.offer?(offer)
    [%{"parts" => parts, "hash" => hash}] = offer["layers"]
    assert parts > 1

    bytes = for n <- 0..(parts - 1), into: <<>>, do: Bundle.part(bundle, hash, n)
    assert bytes == File.read!(hd(bundle.layers).path)
    assert Bundle.part(bundle, hash, parts) == nil
    # A layer by its own hash, never the stack's.
    assert Bundle.part(bundle, bundle.hash, 0) == nil
  end
end
