defmodule LoopyardLink.MixProject do
  use Mix.Project

  # Loopyard's link layer: its choices for `Keel.Link` (the ways to the
  # server, the server's pin, this machine's key). The layer a machine
  # reaches its server through, under the runner and on the boot layer
  # (`kernel/`), replaced as any layer is.
  def project do
    [
      app: :loopyard_link,
      version: "0.2.0",
      elixir: "~> 1.18",
      elixirc_paths: if(Mix.env() == :test, do: ["lib", "test/support"], else: ["lib"]),
      deps: deps()
    ]
  end

  def application do
    [
      extra_applications: [:logger, :crypto, :ssl, :public_key],
      mod: {LoopyardLink.Application, []}
    ]
  end

  defp deps do
    [
      {:keel, path: "../../keel"},
      {:keel_link, path: "../../keel/link"},
      {:tether,
       git: "https://github.com/loopyard/tether.git",
       ref: "1529987295d349d705b9face6f74a5283f26f2e6"}
    ]
  end
end
