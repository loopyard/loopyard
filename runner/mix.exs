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
      # The link to a mothership on the same machine (`Loopyard.Wire.Shapes`).
      {:hermetic,
       git: "https://github.com/loopyard/hermetic.git",
       ref: "688b3d2d1ecb0ef696db02fb16588448ba0f5d9c"}
    ]
  end
end
