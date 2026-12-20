defmodule LoopyardKernel.MixProject do
  use Mix.Project

  # The part of Loopyard a machine keeps and never takes from the server:
  # its key, the server's pin, the bundles on disk, and one Tether link
  # that is told which bundle to run (`LoopyardKernel`). The runner is
  # built on it (`runner/`), and the server on the runner, so the one
  # contract both ends speak (`LoopyardKernel.Contract`) is one file.
  def project do
    [
      app: :loopyard_kernel,
      version: "0.1.0",
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: if(Mix.env() == :test, do: ["lib", "test/support"], else: ["lib"]),
      deps: deps(),
      releases: [
        loopyard_kernel: [
          include_executables_for: [:unix],
          applications: [loopyard_kernel: :permanent]
        ]
      ]
    ]
  end

  def application do
    [
      extra_applications: [:logger, :crypto, :ssl, :public_key],
      mod: {LoopyardKernel.Application, []},
      # Started as a dependency (by the runner or the server) it is a
      # library and runs nothing; its own release says `boot: true`.
      env: [boot: false]
    ]
  end

  defp deps do
    [
      {:tether,
       git: "https://github.com/loopyard/tether.git",
       ref: "e2d0415aaa3ebb0981edf1d727c53924c42ffde7"}
    ]
  end
end
