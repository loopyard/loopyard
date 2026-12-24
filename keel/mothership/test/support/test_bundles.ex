defmodule Keel.TestBundles do
  @moduledoc false
  # Layers for the tests, cut by `Keel.Bundle.cut/3` as a host cuts its
  # own: a stand-in application (`test/fixtures/demo_app.ex`) compiled
  # against this VM, for a boot layer that is this VM's Keel.

  @doc """
  A stack of one layer, the demo app in `mode` ("good", "crash", "hang" or
  "dies"), written under `dir`: `%{hash:, layer:, file:, size:}`, the
  stack's hash and its layer's. Options: `below:` (layers under it, as
  `Keel.Bundle.cut/3` returned them), `state:`, `consolidate: false` (the
  trap), `enter:`, `name:`, `needs:` (written over the manifest's).
  """
  def demo(mode, dir, opts \\ []) do
    app_dir = compiled(mode)

    below = Keyword.get(opts, :below, [])

    lib = fn
      :demo_app -> app_dir
      app -> List.to_string(:code.lib_dir(app))
    end

    # The layers under it may hold apps of a test's own.
    lib = fn app ->
      case Enum.find(below, &(app in &1.apps)) do
        nil -> lib.(app)
        layer -> layer.lib.(app)
      end
    end

    name = Keyword.get(opts, :name, "demo-" <> mode)
    File.mkdir_p!(dir)
    file = Path.join(dir, "#{name}-#{System.unique_integer([:positive])}.bundle")

    Keel.Bundle.cut(lib, file,
      kernel: :keel,
      exact: [:keel],
      root: :demo_app,
      state: opts[:state],
      below: below,
      runtime: Keyword.get(opts, :runtime, []),
      enter: Keyword.get(opts, :enter, "Elixir.DemoApp"),
      name: name
    )

    if opts[:consolidate] == false or opts[:needs] != nil or opts[:files] != nil,
      do: rewrite(file, opts)

    layer = Keel.Transfer.sha_file(file)

    %{
      hash: Keel.stack_id(Enum.map(below, & &1.hash) ++ [layer]),
      layer: layer,
      file: file,
      files: Enum.map(below, & &1.file) ++ [file],
      size: File.stat!(file).size
    }
  end

  # The same bundle with its consolidated protocols left out, or other
  # needs, or other files: the manifest made to agree.
  defp rewrite(file, opts) do
    {:ok, entries} = :erl_tar.extract(String.to_charlist(file), [:memory, :compressed])
    files = for {n, b} <- entries, n != ~c"manifest.json", into: %{}, do: {List.to_string(n), b}
    manifest = JSON.decode!(:proplists.get_value(~c"manifest.json", entries))

    files =
      if opts[:consolidate] == false,
        do: Map.reject(files, fn {n, _} -> String.starts_with?(n, "consolidated/") end),
        else: files

    files = Map.merge(files, Map.new(opts[:files] || []))
    manifest = if opts[:needs], do: %{manifest | "needs" => opts[:needs]}, else: manifest
    manifest = %{manifest | "files" => Map.new(files, fn {n, b} -> {n, Keel.Transfer.sha(b)} end)}
    write(file, [{"manifest.json", JSON.encode!(manifest)} | Enum.sort(files)])
  end

  @doc """
  A lowest layer: a stand-in for a host's link, `DemoBase`, compiled from
  source given here, `body` its `start/2`. As `Keel.Bundle.cut/3` returns it.
  """
  def base(dir, name \\ "base", body \\ "Agent.start_link(fn -> :up end, name: DemoBase)") do
    app = Path.join(dir, "#{name}-#{System.unique_integer([:positive])}/demo_base")
    ebin = Path.join(app, "ebin")
    File.mkdir_p!(ebin)

    source = """
    defmodule DemoBase do
      use Application
      # #{name}
      def start(_, _), do: #{body}
      def name, do: #{inspect(name)}
      def enter(_), do: :ok
    end
    """

    # In a VM of its own, as `demo/3`'s.
    file = Path.join(app, "demo_base.ex")
    File.write!(file, source)
    {_, 0} = System.cmd("elixirc", ["-o", ebin, file], stderr_to_stdout: true)

    spec =
      {:application, :demo_base,
       [
         vsn: ~c"0.1.0",
         modules: [DemoBase],
         applications: [:kernel, :stdlib, :elixir],
         mod: {DemoBase, []}
       ]}

    File.write!(Path.join(ebin, "demo_base.app"), :io_lib.format(~c"~p.~n", [spec]))

    lib = fn
      :demo_base -> app
      app -> List.to_string(:code.lib_dir(app))
    end

    Keel.Bundle.cut(lib, Path.join(dir, "#{name}-#{System.unique_integer([:positive])}.layer"),
      kernel: :keel,
      exact: [:keel],
      root: :demo_base,
      enter: "Elixir.DemoBase",
      name: name
    )
  end

  @doc "A tar.gz of exactly these entries."
  def write(file, entries) do
    File.rm(file)
    {:ok, tar} = :erl_tar.open(String.to_charlist(file), [:write, :compressed])
    for {n, b} <- entries, do: :ok = :erl_tar.add(tar, b, String.to_charlist(n), [])
    :ok = :erl_tar.close(tar)
    file
  end

  @doc "What this kernel would say a bundle cut for it needs."
  def needs do
    about = Keel.about(Keel.Case.carried())

    %{
      "otp" => about["otp"],
      "elixir" => about["elixir"],
      "build" => about["build"],
      "on" => "none"
    }
  end

  @doc "The offer for a bundle, as a mothership makes it."
  def offer(bundle), do: Keel.Bundle.offer(Keel.Bundle.read([bundle.file]))

  # Compiled once per mode per run, in a VM of its own: in this one the
  # modules would already be loaded, which is not what a bundle finds.
  defp compiled(mode) do
    key = {__MODULE__, mode}

    case :persistent_term.get(key, nil) do
      nil ->
        dir = Path.join(System.tmp_dir!(), "keel-demo-#{System.os_time()}-#{mode}/demo_app")
        ebin = Path.join(dir, "ebin")
        File.mkdir_p!(ebin)
        source = Path.expand("../fixtures/demo_app.ex", __DIR__)
        paths = Enum.flat_map(:code.get_path(), &["-pa", List.to_string(&1)])

        {out, status} =
          System.cmd("elixirc", ["--ignore-module-conflict", "-o", ebin] ++ paths ++ [source],
            env: [{"DEMO_MODE", mode}],
            stderr_to_stdout: true
          )

        if status != 0, do: raise("the demo app did not compile: " <> out)

        modules = for f <- File.ls!(ebin), do: f |> Path.basename(".beam") |> String.to_atom()

        app =
          {:application, :demo_app,
           [
             description: ~c"demo app",
             vsn: ~c"0.1.0",
             modules: modules,
             registered: [],
             applications: [:kernel, :stdlib, :elixir, :logger],
             mod: {DemoApp.Application, []}
           ]}

        File.write!(Path.join(ebin, "demo_app.app"), :io_lib.format(~c"~p.~n", [app]))
        :persistent_term.put(key, dir)
        dir

      dir ->
        dir
    end
  end
end
