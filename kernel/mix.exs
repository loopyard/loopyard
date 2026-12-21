defmodule LoopyardKernel.MixProject do
  use Mix.Project

  # Loopyard's kernel: what a machine keeps and never takes from the
  # server. The generic part (fetching, checking, loading and going back
  # from bundles, and the contract) is `keel/`; this is Loopyard's choices
  # on top of it: the machine's key and the server's pin, where its files
  # are, the command line it is started with, and the kernel link's name.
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
      {:keel, path: "../keel"},
      {:tether,
       git: "https://github.com/loopyard/tether.git",
       ref: "ff3340c564dd2750b76663009393de4c26760571"}
    ]
  end
end
