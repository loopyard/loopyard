defmodule Mix.Tasks.Loopyard do
  @shortdoc "The loopyard command, from this checkout"
  @moduledoc """
  `loopyard`, from a checkout instead of the packed program:

      mix loopyard server start --port 4040

  The words after `mix loopyard` are the ones `loopyard` takes (`Loopyard.CLI`).
  """
  use Mix.Task

  @impl true
  def run(args) do
    # Persistent, so that loading the application's own settings afterwards
    # does not forget what was typed.
    Application.put_env(:loopyard, :argv, args, persistent: true)
    Mix.Tasks.Run.run(["--no-halt"])
  end
end
