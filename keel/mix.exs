defmodule Keel.MixProject do
  use Mix.Project

  # The boot layer's own library: finds a stack of layers on disk, checks
  # it, loads it, watches it prove itself and goes back from a bad one
  # (`Keel`). Generic: it knows nothing of who uses it. It opens no
  # connection and needs only the standard library; the link that fetches
  # layers is a layer itself (`keel/link`), and the other end of it is
  # `keel/mothership`.
  def project do
    [
      app: :keel,
      version: "0.2.0",
      elixir: "~> 1.18",
      deps: []
    ]
  end

  def application, do: [extra_applications: [:logger, :crypto]]
end
