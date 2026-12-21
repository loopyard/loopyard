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
      {:tether,
       git: "https://github.com/loopyard/tether.git",
       ref: "79abb424a79f6b5a00b5cc3ae8d4e1822f785357"}
    ]
  end
end
