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
      deps: deps()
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

  defp aliases do
    [
      setup: ["deps.get", "cmd --cd runner mix deps.get", "assets.setup", "assets.build"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": ["tailwind loopyard", "esbuild loopyard"],
      "assets.deploy": ["tailwind loopyard --minify", "esbuild loopyard --minify", "phx.digest"]
    ]
  end
end
