defmodule LoopyardKernel.TestBundles do
  @moduledoc false
  # Bundles for the kernel's tests, made as `Loopyard.Bundle` cuts the
  # runner's: a stand-in application (`test/fixtures/demo_runner.ex`)
  # compiled against this VM's Elixir and kernel, a JSON manifest, and every
  # protocol consolidated over the kernel's code and the bundle's.

  alias LoopyardKernel.Store

  @kernel_apps [:elixir, :logger, :loopyard_kernel, :tether, :telemetry]

  @doc """
  A bundle of the demo runner in `mode` ("good" or "crash"), written under
  `dir`: `%{hash:, file:, size:}`. Options: `consolidate: false` (the
  trap), `enter:`, `needs:` (instead of this kernel's), `name:`.
  """
  def demo(mode, dir, opts \\ []) do
    app_dir = compiled(mode)
    ebin = Path.join(app_dir, "ebin")

    files =
      for path <- Path.wildcard(Path.join(ebin, "*")),
          into: %{},
          do: {"lib/demo_runner/ebin/" <> Path.basename(path), File.read!(path)}

    files =
      if opts[:consolidate] == false,
        do: files,
        else: Map.merge(files, consolidate([ebin | Enum.map(@kernel_apps, &ebin/1)]))

    manifest = %{
      "name" => Keyword.get(opts, :name, "demo-" <> mode),
      "apps" => ["demo_runner"],
      "start" => ["demo_runner"],
      "enter" => Keyword.get(opts, :enter, "Elixir.DemoRunner"),
      "needs" => Keyword.get(opts, :needs, needs()),
      "files" => Map.new(files, fn {k, v} -> {k, Store.sha(v)} end)
    }

    File.mkdir_p!(dir)
    file = Path.join(dir, "#{manifest["name"]}-#{System.unique_integer([:positive])}.bundle")
    {:ok, tar} = :erl_tar.open(String.to_charlist(file), [:write, :compressed])

    for {name, bin} <- [{"manifest.json", JSON.encode!(manifest)} | Enum.sort(files)],
        do: :ok = :erl_tar.add(tar, bin, String.to_charlist(name), mtime: 0)

    :ok = :erl_tar.close(tar)
    %{hash: Store.sha_file(file), file: file, size: File.stat!(file).size}
  end

  @doc "What this kernel would say a bundle cut for it needs."
  def needs do
    about = LoopyardKernel.about()

    %{
      "contract" => 1,
      "otp" => about["otp"],
      "elixir" => about["elixir"],
      "build" => about["build"]
    }
  end

  @doc "The offer for a bundle, as a server makes it."
  def offer(%{hash: hash, size: size}, needs \\ needs()),
    do: %{
      "hash" => hash,
      "size" => size,
      "parts" =>
        div(size + LoopyardKernel.Contract.part_bytes() - 1, LoopyardKernel.Contract.part_bytes()),
      "name" => "demo",
      "needs" => needs
    }

  # Compiled once per mode per run, in a VM of its own: in this one the
  # modules would already be loaded, which is not what a bundle finds.
  defp compiled(mode) do
    key = {__MODULE__, mode}

    case :persistent_term.get(key, nil) do
      nil ->
        dir = Path.join(System.tmp_dir!(), "kernel-test-#{System.os_time()}-#{mode}/demo_runner")
        ebin = Path.join(dir, "ebin")
        File.mkdir_p!(ebin)
        source = Path.expand("../fixtures/demo_runner.ex", __DIR__)
        paths = Enum.flat_map(:code.get_path(), &["-pa", List.to_string(&1)])

        {out, status} =
          System.cmd("elixirc", ["--ignore-module-conflict", "-o", ebin] ++ paths ++ [source],
            env: [{"DEMO_MODE", mode}],
            stderr_to_stdout: true
          )

        if status != 0, do: raise("the demo runner did not compile: " <> out)

        modules = for f <- File.ls!(ebin), do: f |> Path.basename(".beam") |> String.to_atom()

        app =
          {:application, :demo_runner,
           [
             description: ~c"demo runner",
             vsn: ~c"0.1.0",
             modules: modules,
             registered: [],
             applications: [:kernel, :stdlib, :elixir, :logger],
             mod: {DemoRunner.Application, []}
           ]}

        File.write!(Path.join(ebin, "demo_runner.app"), :io_lib.format(~c"~p.~n", [app]))
        :persistent_term.put(key, dir)
        dir

      dir ->
        dir
    end
  end

  defp ebin(app), do: Path.join(List.to_string(:code.lib_dir(app)), "ebin")

  defp consolidate(paths) do
    paths = Enum.map(paths, &String.to_charlist/1)

    for protocol <- Protocol.extract_protocols(paths), into: %{} do
      {:ok, bin} = Protocol.consolidate(protocol, Protocol.extract_impls(protocol, paths))
      {"consolidated/#{protocol}.beam", bin}
    end
  end
end
