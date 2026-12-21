defmodule LyKernel.MixProject do
  use Mix.Project

  # A spike, not shipped: the kernel a machine would keep, and (in dev/)
  # a throwaway mothership and the bundle packer that drive it.
  def project do
    [
      app: :ly_kernel,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      # Dev packs bundles and consolidates their protocols itself (`LyKernel.Dev.Pack`).
      consolidate_protocols: Mix.env() == :prod,
      releases: [
        ly_kernel: [include_executables_for: [:unix], applications: [ly_kernel: :permanent]]
      ]
    ]
  end

  def application do
    [extra_applications: [:logger, :crypto, :ssl, :public_key], mod: {LyKernel.Application, []}]
  end

  defp elixirc_paths(:prod), do: ["lib"]
  defp elixirc_paths(_), do: ["lib", "dev"]

  # The same Tether the server and runner are built with today.
  defp deps do
    [
      {:tether,
       git: "https://github.com/loopyard/tether.git",
       ref: "e2d0415aaa3ebb0981edf1d727c53924c42ffde7"}
    ]
  end
end
