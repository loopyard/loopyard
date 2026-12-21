defmodule LoopyardRunner.MixProject do
  use Mix.Project

  def project do
    [
      app: :loopyard_runner,
      version: "0.1.0",
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [extra_applications: [:logger, :crypto, :ssl], mod: {LoopyardRunner.Application, []}]
  end

  defp deps do
    [
      {:mint_web_socket, "~> 1.0"},
      {:castore, "~> 1.0"},
      # What a machine keeps and never takes from the server: its key, the
      # server's pin (`Loopyard.Pin`), and the kernel that runs this runner
      # as a bundle (`LoopyardRunner.UnderKernel`).
      {:loopyard_kernel, path: "../kernel"},
      # Generic: bundles, their transfer and the contract (`keel/`).
      {:keel, path: "../keel"},
      # The link to a mothership on the same machine (`Loopyard.Wire.Shapes`).
      {:tether,
       git: "https://github.com/loopyard/tether.git",
       ref: "ff3340c564dd2750b76663009393de4c26760571"}
    ]
  end
end
