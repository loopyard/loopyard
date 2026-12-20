defmodule Loopyard.BundleTest do
  # The runner as a bundle, cut from this build as `mix package` cuts the
  # server's: the same source gives the same bytes, and the manifest says
  # what the kernel needs to know before it runs any of it.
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
    one = Bundle.cut(&lib/1, Path.join(dir, "one.bundle"), name: "test")
    two = Bundle.cut(&lib/1, Path.join(dir, "two.bundle"), name: "test")
    assert one.hash == two.hash
    assert File.read!(Path.join(dir, "one.bundle")) == File.read!(Path.join(dir, "two.bundle"))
    assert Keel.Transfer.sha_file(Path.join(dir, "one.bundle")) == one.hash
  end

  test "the runner and what it needs, less what the kernel carries", %{tmp_dir: dir} do
    file = Path.join(dir, "runner.bundle")
    Bundle.cut(&lib/1, file, name: "test")
    m = manifest(file)

    assert "loopyard_runner" in m["apps"]

    for app <- ~w(loopyard_kernel keel tether telemetry elixir kernel stdlib),
        do: refute(app in m["apps"])

    assert m["start"] == ["loopyard_runner"]
    assert m["enter"] == "Elixir.LoopyardRunner.UnderKernel"
    assert m["wire"] == Loopyard.Wire.version()
    assert Enum.sort(Map.keys(m["needs"])) == ~w(build contract elixir otp)

    # Cut for this kernel: the build read off the beams on disk is the one
    # the loaded kernel says it is (the MD5 a module was loaded with is the
    # one `:beam_lib` reads from its file).
    assert m["needs"]["build"] == LoopyardKernel.about()["build"]
    assert Keel.cannot_run(m["needs"], LoopyardKernel.about()) == nil

    # Protocols consolidated over the kernel's code and the bundle's.
    assert "consolidated/Elixir.Inspect.beam" in Map.keys(m["files"])
    assert "consolidated/Elixir.JSON.Encoder.beam" in Map.keys(m["files"])

    # Only what the kernel accepts, each with its hash.
    for {path, sha} <- m["files"] do
      assert path =~ ~r{^(lib/[a-z_0-9]+/(ebin|priv)/|consolidated/)}
      assert Contract.hash?(sha)
    end
  end

  test "served part by part, the parts are the bundle", %{tmp_dir: dir} do
    file = Path.join(dir, "served.bundle")
    cut = Bundle.cut(&lib/1, file, name: "served", apps: [:castore, :hpax, :mint], start: [])
    Application.put_env(:loopyard, :bundle, file)
    on_exit(fn -> Application.delete_env(:loopyard, :bundle) end)

    bundle = Bundle.current()
    assert bundle.hash == cut.hash
    offer = Bundle.offer(bundle)
    assert Contract.offer?(offer)
    assert offer["parts"] > 1

    bytes = for n <- 0..(offer["parts"] - 1), into: <<>>, do: Bundle.part(bundle, n)
    assert bytes == File.read!(file)
    assert Bundle.part(bundle, offer["parts"]) == nil
  end
end
