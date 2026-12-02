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
    [mod: {Loopyard.Application, []}, extra_applications: [:logger, :runtime_tools, :crypto]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:phoenix, "~> 1.8"},
      {:phoenix_html, "~> 4.2"},
      {:phoenix_live_view, "~> 1.0"},
      {:phoenix_live_reload, "~> 1.5", only: :dev},
      {:bandit, "~> 1.6"},
      {:jason, "~> 1.4"},
      {:mdex, "~> 0.11"},
      {:tailwind, "~> 0.2", runtime: Mix.env() == :dev},
      {:esbuild, "~> 0.8", runtime: Mix.env() == :dev},
      {:lazy_html, ">= 0.1.0", only: :test},
      # The mark, its motion and the color tokens, shared with the marketing site.
      {:brand, path: "packages/brand"},
      # The runner is its own project (it runs on other machines). The
      # mothership depends on it for `Loopyard.Wire`, the one vocabulary both
      # ends share; with no mothership URL configured it starts idle here.
      {:loopyard_runner, path: "runner"}
    ]
  end

  defp releases do
    [loopyard: [include_executables_for: [:unix], steps: [:assemble, &pack/1]]]
  end

  # The release, packed behind `rel/launcher.sh` as one file to run. The
  # launcher unpacks it on first use; see the comments there.
  defp pack(release) do
    erts = to_string(release.erts_version)
    carry_libraries(release.path)
    payload = Path.join(Mix.Project.build_path(), "loopyard-payload.tar.gz")
    folders = ["erts-" <> erts, "lib", "releases"]
    {_, 0} = System.cmd("tar", ["-czf", payload, "-C", release.path | folders])
    payload = File.read!(payload)
    digest = :sha256 |> :crypto.hash(payload) |> Base.encode16(case: :lower)

    launcher =
      "rel/launcher.sh"
      |> File.read!()
      |> String.replace("@ID@", release.version <> "-" <> binary_part(digest, 0, 12))
      |> String.replace("@ERTS@", erts)
      |> String.replace("@VSN@", release.version)

    lines = launcher |> String.split("\n") |> length()
    launcher = String.replace(launcher, "@PAYLOAD_LINE@", Integer.to_string(lines))

    file = Path.join("dist", "loopyard-" <> platform())
    File.mkdir_p!("dist")
    File.write!(file, [launcher, payload])
    File.chmod!(file, 0o755)

    Mix.shell().info(
      "Packed #{file} (#{Float.round(File.stat!(file).size / 1_000_000, 1)} MB). " <>
        "Run it as: #{file} server start"
    )

    release
  end

  # On a Mac, Erlang's own libraries may lean on ones outside the system
  # (Homebrew's OpenSSL, for `crypto`), which another Mac does not have. Each
  # such library is put beside the one that needs it and looked for there.
  # Changing a library ends its signature, so it is signed again, by no one.
  defp carry_libraries(path) do
    if :os.type() == {:unix, :darwin} do
      for lib <- Path.wildcard(Path.join(path, "**/*.so")),
          {out, 0} = System.cmd("otool", ["-L", lib]),
          [_, needs] <- Regex.scan(~r/^\t(\/\S+)/m, out),
          not String.starts_with?(needs, ["/usr/lib/", "/System/"]),
          File.regular?(needs) do
        beside = Path.join(Path.dirname(lib), Path.basename(needs))
        name = "@loader_path/" <> Path.basename(needs)

        unless File.exists?(beside) do
          File.cp!(needs, beside)
          File.chmod!(beside, 0o644)
          {_, 0} = System.cmd("install_name_tool", ["-id", name, beside], stderr_to_stdout: true)
          {_, 0} = System.cmd("codesign", ["--force", "-s", "-", beside], stderr_to_stdout: true)
        end

        File.chmod!(lib, 0o755)

        {_, 0} =
          System.cmd("install_name_tool", ["-change", needs, name, lib], stderr_to_stdout: true)

        {_, 0} = System.cmd("codesign", ["--force", "-s", "-", lib], stderr_to_stdout: true)
        Mix.shell().info("Carried #{Path.basename(needs)} for #{Path.basename(lib)}")
      end
    end

    :ok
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
      package: ["assets.deploy", "release --overwrite", "phx.digest.clean --all"],
      setup: ["deps.get", "cmd --cd runner mix deps.get", "assets.setup", "assets.build"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["tailwind loopyard", "esbuild loopyard"],
      "assets.deploy": ["tailwind loopyard --minify", "esbuild loopyard --minify", "phx.digest"]
    ]
  end
end
