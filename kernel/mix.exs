defmodule LoopyardKernel.MixProject do
  use Mix.Project

  # Loopyard's boot layer: what a machine keeps and never takes from the
  # server while it runs. The generic part (finding, checking, loading and
  # going back from stacks of layers) is `keel/`; this is where the files
  # are and the command line it is started with. It needs the runtime,
  # Elixir and Keel, and nothing that opens a connection: the link to the
  # server is a layer (`link/`).
  def project do
    [
      app: :loopyard_kernel,
      version: "0.2.0",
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
      extra_applications: [:logger, :crypto],
      mod: {LoopyardKernel.Application, []},
      # Started as a dependency (by the runner or the server) it is a
      # library and runs nothing; its own release says `boot: true`.
      env: [boot: false]
    ]
  end

  defp deps do
    [
      {:keel, path: "../keel"}
    ]
  end
end
