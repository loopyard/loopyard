defmodule Keel.Link.MixProject do
  use Mix.Project

  # The link between a node and its mothership (`Keel.Link`), the contract
  # both speak and the transfer both use. A layer of its own on a node, so
  # it is replaced as any layer is.
  def project do
    [
      app: :keel_link,
      version: "0.2.0",
      elixir: "~> 1.18",
      deps: deps()
    ]
  end

  def application, do: [extra_applications: [:logger, :crypto, :ssl, :public_key]]

  defp deps do
    [
      {:keel, path: ".."},
      {:tether,
       git: "https://github.com/loopyard/tether.git",
       ref: "4576cc85710677794a9cc78c1c8acbdcbc946455"}
    ]
  end
end
