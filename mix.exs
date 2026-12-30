defmodule Loopyard.MixProject do
  use Mix.Project

  def project do
    [
      app: :loopyard,
      version: "2.0.0-dev",
      elixir: "~> 1.17",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      listeners: [Phoenix.CodeReloader],
      aliases: aliases(),
      deps: deps(),
      releases: releases()
    ]
  end

  def application do
    [
      mod: {Loopyard.Application, []},
      extra_applications: [:logger, :runtime_tools, :crypto, :inets, :ssl, :public_key]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:phoenix, "~> 1.8"},
      {:phoenix_html, "~> 4.2"},
      {:phoenix_live_view, "~> 1.0"},
      # The server's side of the native app (Hyperkit): telling the app from
      # a browser, its screens' performance reports, pictures at the size
      # the screen needs.
      {:hyperkit, github: "hyperkitapp/hyperkit", sparse: "elixir", tag: "0.41.0"},
      {:phoenix_live_reload, "~> 1.5", only: :dev},
      {:bandit, "~> 1.6"},
      {:jason, "~> 1.4"},
      # The connect link as a QR code, for a phone's camera: on a page and in
      # the terminal at start-up. Pure Elixir, no dependencies of its own.
      {:eqrcode, "~> 0.2"},
      {:mdex, "~> 0.16"},
      # The parser mdex calls; without one all Markdown shows as plain text.
      {:mdex_native, "~> 0.5"},
      # Code in colour (a block in what Claude writes, a file it wrote or
      # changed): Lumis on its own, with a parser for each language it is to
      # know. MDEx's own build with Lumis inside is 150 MB; this is 12, and
      # the parsers are small (`Loopyard.Code`).
      {:lumis, "~> 0.10"},
      {:lumis_wasm_bundle_web, "~> 0.1"},
      {:lumis_wasm_elixir, "~> 0.26"},
      {:lumis_wasm_heex, "~> 0.26"},
      {:lumis_wasm_bash, "~> 0.26"},
      {:lumis_wasm_diff, "~> 0.26"},
      {:lumis_wasm_python, "~> 0.26"},
      {:lumis_wasm_ruby, "~> 0.26"},
      {:lumis_wasm_rust, "~> 0.26"},
      {:lumis_wasm_go, "~> 0.26"},
      {:lumis_wasm_swift, "~> 0.26"},
      {:lumis_wasm_yaml, "~> 0.26"},
      {:lumis_wasm_toml, "~> 0.26"},
      {:lumis_wasm_markdown, "~> 0.26"},
      {:lumis_wasm_make, "~> 0.26"},
      {:lumis_wasm_dockerfile, "~> 0.26"},
      {:tailwind, "~> 0.2", runtime: Mix.env() == :dev},
      {:esbuild, "~> 0.8", runtime: Mix.env() == :dev},
      {:lazy_html, ">= 0.1.0", only: :test},
      # The mark, its motion and the color tokens, shared with the marketing site.
      {:brand, path: "packages/brand"},
      # A sound to work to, streamed. Off to the side: this line, one in
      # config, a `forward` in the router and the link to it are all of it.
      {:aural, path: "packages/aural"},
      # The runner is its own project (it runs on other machines). The
      # mothership depends on it for `Loopyard.Wire`, the one vocabulary both
      # ends share; with no mothership URL configured it starts idle here.
      {:loopyard_runner, path: "runner"},
      # The boot layer a machine keeps, packed with its layers, and the link
      # among them (`kernel/`).
      {:loopyard_kernel, path: "kernel"},
      {:loopyard_link, path: "kernel/link"},
      # Offering layers to machines (`Loopyard.KernelLink`).
      {:keel, path: "keel"},
      {:keel_link, path: "keel/link"},
      {:keel_mothership, path: "keel/mothership"},
      # Being reached from anywhere through a relay: this server's end of it.
      {:relay, path: "packages/relay", override: true},
      # The runner's link on this machine (`Loopyard.RunnerLink`). Said here as
      # well as in runner/ so the relay's tests, which bring their own, use it.
      {:tether,
       git: "https://github.com/loopyard/tether.git",
       ref: "b63319acc6eb155342e6c4e9cc69d5cfe74744e7",
       override: true}
    ] ++ relay_for_tests()
  end

  # The relay itself is a separate program, kept elsewhere. Tests that need a
  # real one (tagged `:relay`) run against it when its source is at hand: a
  # checkout next to this one, or wherever LOOPYARD_RELAY says. Without it
  # they are left out (`test/test_helper.exs`).
  defp relay_for_tests do
    path = System.get_env("LOOPYARD_RELAY", "../relay")

    if File.exists?(Path.join(path, "lib/relay/server.ex")),
      do: [{:loopyard_relay, path: path, only: :test}],
      else: []
  end

  defp releases do
    [
      loopyard: [
        include_executables_for: [:unix],
        # Loaded, never started: the runner starts os_mon's cpu_sup alone for
        # each core's use (`LoopyardRunner.OS.per_cpu/0`), under the kernel too.
        applications: [sasl: :load, os_mon: :load],
        steps: [&afresh/1, &kernel_boot/1, :assemble, &bundle/1, &manifest/1, &pack/1]
      ]
    ]
  end

  # `release --overwrite` writes over what is there and removes nothing, so
  # every library a build ever had stayed in `lib/` and was packed (five
  # Hyperkits, two castores and a library no longer used, found 2026-12-20).
  # Each release starts from an empty `lib/` and `releases/`.
  defp afresh(release) do
    for dir <- ["lib", "releases"], do: File.rm_rf!(Path.join(release.path, dir))
    release
  end

  # A second boot script, `kernel`, beside `start`: only the boot layer's
  # applications (`:loopyard_kernel` and all it needs: the runtime and
  # Keel), so `loopyard runner start` boots the machine's boot layer and
  # never this program's own runner or server (`rel/launcher.sh`). What it
  # runs are layers (below).
  defp kernel_boot(release) do
    needs = fn app ->
      case release.applications[app] do
        nil ->
          []

        spec ->
          Keyword.get(spec, :applications, []) ++ Keyword.get(spec, :included_applications, [])
      end
    end

    kernel = closure([:loopyard_kernel], needs, [])
    start = release.boot_scripts.start
    script = for {app, mode} <- start, app in kernel, do: {app, mode}
    %{release | boot_scripts: Map.put(release.boot_scripts, :kernel, script)}
  end

  defp closure([], _needs, seen), do: seen

  defp closure([app | rest], needs, seen) do
    if app in seen,
      do: closure(rest, needs, seen),
      else: closure(needs.(app) ++ rest, needs, [app | seen])
  end

  # The layers machines run, cut from the libraries this release just
  # assembled, so they always match this server (`Loopyard.Bundle`): put in
  # the kernel's own folder, where the server offers them from and where the
  # packed program's boot layer finds them as its first stack
  # (`LoopyardKernel.seed/0`).
  defp bundle(release) do
    lib = fn app ->
      vsn = release.applications[app][:vsn] || Mix.raise("The release has no #{app}.")
      Path.join([release.path, "lib", "#{app}-#{vsn}"])
    end

    dir = Path.join(lib.(:loopyard_kernel), "priv/layers")

    cut =
      Loopyard.Bundle.cut(lib, dir, name: release.version, erts: to_string(release.erts_version))

    Mix.shell().info(
      "Cut the layers for boot layer #{cut.build}, as stack #{binary_part(cut.hash, 0, 12)}:"
    )

    for layer <- cut.layers do
      hash = binary_part(layer.hash, 0, 12)
      Mix.shell().info("  #{Path.basename(layer.path)} #{hash} (#{layer.size} bytes)")
    end

    release
  end

  # What this build is made of, for a running server to tell whether it can
  # take it as it runs or has to start again (`Loopyard.Deploy`).
  defp manifest(release) do
    ours = [:loopyard | for({app, Mix.SCM.Path} <- Mix.Project.deps_scms(), do: app)]

    file =
      Loopyard.Deploy.Manifest.cut(release,
        ours: ours,
        sources: Map.drop(Mix.Project.deps_paths(), ours),
        root: File.cwd!(),
        build: Mix.Project.build_path(),
        launcher: File.read!("rel/launcher.sh"),
        entitlements: File.read!("rel/macos/runtime.entitlements")
      )

    Mix.shell().info("Said what it is made of in #{Path.relative_to_cwd(file)}")
    release
  end

  # The release, packed as one file to run: `rel/launcher.sh` with the copy
  # after it, or on a Mac a signed native program carrying both
  # (`rel/macos/`). The launcher unpacks it on first use; see the comments
  # there. Not built for other systems yet: Windows would have a
  # `rel/windows/` of the same shape, a native program (Authenticode) that
  # stays in front of the runtime.
  defp pack(release) do
    erts = to_string(release.erts_version)
    carry_libraries(release.path)
    payload = Path.join(Mix.Project.build_path(), "loopyard-payload.tar.gz")
    mac? = match?({:unix, :darwin}, :os.type())
    if mac?, do: Code.require_file("rel/macos/pack.exs")
    mac = LoopyardPack.MacOS
    more = if mac?, do: mac.prepare(release.path, release.version), else: []
    folders = ["erts-" <> erts, "lib", "releases"] ++ more
    {_, 0} = System.cmd("tar", ["-czf", payload, "-C", release.path | folders])
    digest = :sha256 |> :crypto.hash(File.read!(payload)) |> Base.encode16(case: :lower)
    id = release.version <> "-" <> binary_part(digest, 0, 12)

    launcher =
      "rel/launcher.sh"
      |> File.read!()
      |> String.replace("@ID@", id)
      |> String.replace("@ERTS@", erts)
      |> String.replace("@VSN@", release.version)

    lines = launcher |> String.split("\n") |> length()
    launcher = String.replace(launcher, "@PAYLOAD_LINE@", Integer.to_string(lines))

    file = Path.join("dist", "loopyard-" <> platform())
    File.mkdir_p!("dist")
    File.rm(file)

    if mac?,
      do: mac.pack(file, launcher, Path.expand(payload), id, release.version),
      else: File.write!(file, [launcher, File.read!(payload)])

    File.chmod!(file, 0o755)

    Mix.shell().info(
      "Packed #{file} (#{Float.round(File.stat!(file).size / 1_000_000, 1)} MB). " <>
        "Run it as: #{file} server start"
    )

    release
  end

  # Erlang's own libraries may lean on ones a bare machine does not have:
  # OpenSSL, for `crypto` (Homebrew's on a Mac, the distribution's on Linux).
  # Each such library is put beside the one that needs it and looked for
  # there, so the file runs where OpenSSL is not installed.
  defp carry_libraries(path) do
    for lib <- Path.wildcard(Path.join(path, "**/*.so")),
        needs <- needs(:os.type(), lib) do
      beside = Path.join(Path.dirname(lib), Path.basename(needs))
      unless File.exists?(beside), do: File.cp!(needs, beside)
      File.chmod!(beside, 0o644)
      File.chmod!(lib, 0o755)
      look_beside(:os.type(), lib, needs, beside)
      Mix.shell().info("Carried #{Path.basename(needs)} for #{Path.basename(lib)}")
    end

    :ok
  end

  # On a Mac: anything from outside the system.
  defp needs({:unix, :darwin}, lib) do
    {out, 0} = System.cmd("otool", ["-L", lib])

    for [_, needs] <- Regex.scan(~r/^\t(\/\S+)/m, out),
        not String.starts_with?(needs, ["/usr/lib/", "/System/"]),
        File.regular?(needs),
        do: needs
  end

  # On Linux: OpenSSL. The C library and its kin are every machine's own.
  defp needs({:unix, :linux}, lib) do
    {out, _} = System.cmd("ldd", [lib], stderr_to_stdout: true)

    for [_, needs] <- Regex.scan(~r/=> (\/\S+)/, out),
        String.starts_with?(Path.basename(needs), ["libcrypto", "libssl"]),
        do: needs
  end

  defp needs(_other, _lib), do: []

  # Changing a Mac library ends its signature, so it is signed again, by no one.
  defp look_beside({:unix, :darwin}, lib, needs, beside) do
    name = "@loader_path/" <> Path.basename(needs)
    tool!("install_name_tool", ["-id", name, beside])
    tool!("codesign", ["--force", "-s", "-", beside])
    tool!("install_name_tool", ["-change", needs, name, lib])
    tool!("codesign", ["--force", "-s", "-", lib])
  end

  defp look_beside({:unix, :linux}, lib, _needs, _beside),
    do: tool!("patchelf", ["--set-rpath", "$ORIGIN", lib])

  defp tool!(name, args) do
    unless System.find_executable(name),
      do: Mix.raise("Packing needs `#{name}`, which is not installed here.")

    {_, 0} = System.cmd(name, args, stderr_to_stdout: true)
  end

  defp platform do
    os =
      case :os.type() do
        {:unix, :darwin} -> "macos"
        {:unix, name} -> to_string(name)
      end

    arch =
      case to_string(:erlang.system_info(:system_architecture)) do
        "aarch64" <> _ -> "arm64"
        "arm64" <> _ -> "arm64"
        "x86_64" <> _ -> "x86_64"
        other -> other |> String.split("-") |> hd()
      end

    os <> "-" <> arch
  end

  defp aliases do
    [
      # MIX_ENV=prod mix package: the one file that is Loopyard, in dist/.
      package: [
        "assets.deploy",
        "release --overwrite",
        "phx.digest.clean --all",
        "cmd elixir rel/check_runner.exs dist/loopyard-#{platform()} " <>
          "_build/#{Mix.env()}/rel/loopyard/bin/loopyard"
      ],
      setup: ["deps.get", "cmd --cd runner mix deps.get", "assets.setup", "assets.build"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["tailwind loopyard", "esbuild loopyard", "esbuild loopyard_screen"],
      "assets.deploy": [
        "tailwind loopyard --minify",
        "esbuild loopyard --minify",
        "esbuild loopyard_screen --minify",
        "phx.digest"
      ]
    ]
  end
end
