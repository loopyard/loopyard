defmodule LyKernel.Dev.Pack do
  @moduledoc """
  Makes a bundle: the compiled beams of the runner's applications, a
  manifest, and the protocols consolidated over the kernel's code AND the
  bundle's (built here, where the Elixir and Tether are the kernel's: the
  manifest's `needs` says so, and the kernel refuses a bundle that differs).

  Writes `<out>/<hash>.bundle` and `<out>/<name>` holding the hash.
  """

  @kernel_apps [:elixir, :logger, :tether, :telemetry]

  def pack(name, apps, out, opts \\ []) do
    files =
      for {app, dir} <- apps,
          f <- Path.wildcard(Path.join(dir, "{ebin,priv}/**/*")),
          File.regular?(f),
          into: %{} do
        {"lib/#{app}/" <> Path.relative_to(f, dir), File.read!(f)}
      end

    files = if opts[:consolidate] == false, do: files, else: Map.merge(files, consolidate(apps))

    # JSON, not ETF: the kernel reads it with no atoms of the bundle's yet
    # (`binary_to_term(_, [:safe])` refused an ETF manifest naming its app).
    manifest = %{
      "name" => name,
      "apps" => Enum.map(Keyword.keys(apps), &Atom.to_string/1),
      "start" => Enum.map(opts[:start] || [elem(hd(apps), 0)], &Atom.to_string/1),
      "needs" => Map.take(LyKernel.runtime(), ~w(kernel otp elixir tether)),
      "files" => Map.new(files, fn {k, v} -> {k, LyKernel.Store.sha(v)} end)
    }

    entries =
      [{~c"manifest.json", JSON.encode!(manifest)}] ++
        for {k, v} <- Enum.sort(files), do: {String.to_charlist(k), v}

    File.mkdir_p!(out)
    tmp = Path.join(out, name <> ".tmp")
    :ok = :erl_tar.create(String.to_charlist(tmp), entries, [:compressed])
    bin = File.read!(tmp)
    File.rm!(tmp)
    hash = LyKernel.Store.sha(bin)
    File.write!(Path.join(out, hash <> ".bundle"), bin)
    File.write!(Path.join(out, name), hash)
    IO.puts("packed #{name}: #{hash} #{byte_size(bin)} bytes, #{map_size(files)} files")
    {hash, byte_size(bin)}
  end

  @doc "Every protocol on the kernel's and the bundle's paths, consolidated with every impl on them."
  def consolidate(apps) do
    paths =
      Enum.map(@kernel_apps, &(:code.lib_dir(&1) |> Path.join("ebin"))) ++
        Enum.map(apps, &Path.join(elem(&1, 1), "ebin"))

    paths = Enum.map(paths, &String.to_charlist/1)

    for protocol <- Protocol.extract_protocols(paths), into: %{} do
      impls = Protocol.extract_impls(protocol, paths)
      {:ok, bin} = Protocol.consolidate(protocol, impls)
      {"consolidated/#{protocol}.beam", bin}
    end
  end

  @doc """
  The demo runner in one of its modes (good, crash, silent), compiled
  against this VM's Tether and kernel: `{app, ebin}`.
  """
  def demo(mode, build) do
    ebin = Path.join([build, "demo_runner_#{mode}", "ebin"])
    File.rm_rf!(ebin)
    File.mkdir_p!(ebin)
    src = Path.expand("../fixtures/demo_runner.ex", __DIR__)

    {out, 0} =
      System.cmd(
        "elixirc",
        ["--ignore-module-conflict", "-o", ebin] ++
          Enum.flat_map(:code.get_path(), &["-pa", List.to_string(&1)]) ++ [src],
        env: [{"DEMO_MODE", mode}],
        stderr_to_stdout: true
      )

    IO.write(out)

    app =
      {:application, :demo_runner,
       [
         description: ~c"demo runner (#{mode})",
         vsn: ~c"0.1.0",
         modules: for(f <- File.ls!(ebin), do: f |> Path.basename(".beam") |> String.to_atom()),
         registered: [],
         applications: [:kernel, :stdlib, :elixir, :logger, :tether],
         mod: {DemoRunner.Application, []}
       ]}

    File.write!(Path.join(ebin, "demo_runner.app"), :io_lib.format(~c"~p.~n", [app]))
    {:demo_runner, Path.dirname(ebin)}
  end
end
