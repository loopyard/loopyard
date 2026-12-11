defmodule Relay.MixProject do
  use Mix.Project

  def project do
    [
      app: :relay,
      version: "0.1.0",
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description:
        "A server's end of a relay: it dials out from behind NAT, proves its key, " <>
          "and is handed each visitor's connection, still sealed. The relay itself " <>
          "is a separate program."
    ]
  end

  def application, do: [extra_applications: [:logger, :crypto, :public_key, :ssl]]

  defp deps, do: [{:jason, "~> 1.4"}]
end
