defmodule Keel.MixProject do
  use Mix.Project

  # Send code to a small kernel, boot something bigger on it, and tether
  # back (`Keel`). Generic: it knows nothing of who uses it. Tether and the
  # standard library are all it needs.
  def project do
    [
      app: :keel,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths: if(Mix.env() == :test, do: ["lib", "test/support"], else: ["lib"]),
      test_ignore_filters: [~r{test/fixtures/}],
      deps: deps()
    ]
  end

  def application, do: [extra_applications: [:logger, :crypto, :ssl, :public_key]]

  defp deps do
    [
      {:tether,
       git: "https://github.com/loopyard/tether.git",
       ref: "e2d0415aaa3ebb0981edf1d727c53924c42ffde7"}
    ]
  end
end
