defmodule Mix.Tasks.Runner do
  @shortdoc "Run a runner from this checkout"
  @moduledoc """
  `loopyard runner start`, from a checkout instead of the packed program:

      mix runner --url http://127.0.0.1:4040 --name studio

  The flags are the ones `loopyard runner start` takes (`LoopyardRunner.CLI`).
  """
  use Mix.Task

  @impl true
  def run(args) do
    Mix.Task.run("app.start")

    case LoopyardRunner.CLI.start(args) do
      :ok -> Process.sleep(:infinity)
      {:error, text} -> Mix.raise(text <> "\n\n" <> LoopyardRunner.CLI.usage())
    end
  end
end
