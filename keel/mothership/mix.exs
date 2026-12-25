defmodule Keel.Mothership.MixProject do
  use Mix.Project

  # The mothership's side: cutting layers (`Keel.Bundle`), offering stacks
  # of them and keeping what each node says (`Keel.Mothership`). No node
  # carries it. The tests of all three parts together are here.
  def project do
    [
      app: :keel_mothership,
      version: "0.2.0",
      elixir: "~> 1.18",
      elixirc_paths: if(Mix.env() == :test, do: ["lib", "test/support"], else: ["lib"]),
      test_ignore_filters: [~r{test/fixtures/}],
      deps: deps()
    ]
  end

  def application, do: [extra_applications: [:logger, :crypto, :ssl, :public_key]]

  defp deps do
    [
      {:keel, path: ".."},
      {:keel_link, path: "../link"},
      {:tether,
       git: "https://github.com/loopyard/tether.git",
       ref: "6a1bb68b04424a1f285d646d3cf9cfec6df525e0"}
    ]
  end
end
