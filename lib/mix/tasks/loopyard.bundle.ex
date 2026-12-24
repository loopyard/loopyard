defmodule Mix.Tasks.Loopyard.Bundle do
  @shortdoc "Cut the layers a machine runs, from this checkout's build"
  @moduledoc """
  The stack of layers a machine runs (`Loopyard.Bundle`), cut from this
  checkout's build into a folder, for a server started from the checkout
  and for tests:

      mix loopyard.bundle /tmp/layers [--name NAME]

  A server takes it with `config :loopyard, bundle: folder` (or
  `LOOPYARD_BUNDLE=folder`). `mix package` cuts its own from the release.
  """
  use Mix.Task

  @impl true
  def run(args) do
    {opts, [dir], _} = OptionParser.parse(args, strict: [name: :string])
    Mix.Task.run("compile")
    Mix.Task.run("loadpaths")

    lib = fn app -> List.to_string(:code.lib_dir(app)) end
    cut = Loopyard.Bundle.cut(lib, Path.expand(dir), Keyword.take(opts, [:name]))

    Mix.shell().info("Cut #{cut.name}: #{cut.hash} (#{cut.size} bytes) into #{dir}")

    for layer <- cut.layers,
        do: Mix.shell().info("  #{layer.name}: #{layer.hash} (#{layer.size} bytes)")
  end
end
