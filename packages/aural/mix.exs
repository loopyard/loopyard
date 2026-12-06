defmodule Aural.MixProject do
  use Mix.Project

  def project do
    [
      app: :aural,
      version: "0.2.0",
      elixir: "~> 1.17",
      elixirc_paths: ["lib"],
      start_permanent: Mix.env() == :prod,
      deps: [{:plug, "~> 1.16"}],
      description:
        "A low sound to work to, made on the server and streamed to an <audio> element."
    ]
  end

  def application, do: [mod: {Aural.Application, []}, extra_applications: [:logger]]
end
