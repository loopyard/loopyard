defmodule Mix.Tasks.Loopyard.Bundle do
  @shortdoc "Cut the runner bundle a kernel runs, from this checkout's build"
  @moduledoc """
  The runner as a bundle (`Loopyard.Bundle`), cut from this checkout's
  build, for a server started from the checkout and for tests:

      mix loopyard.bundle /tmp/runner.bundle [--name NAME]

  A server takes it with `config :loopyard, bundle: path` (or
  `LOOPYARD_BUNDLE=path`). `mix package` cuts its own from the release.
  """
  use Mix.Task

  @impl true
  def run(args) do
    {opts, [file], _} = OptionParser.parse(args, strict: [name: :string])
    Mix.Task.run("compile")
    Mix.Task.run("loadpaths")

    lib = fn app -> List.to_string(:code.lib_dir(app)) end
    cut = Loopyard.Bundle.cut(lib, Path.expand(file), Keyword.take(opts, [:name]))

    Mix.shell().info(
      "Cut #{cut.name}: #{cut.hash} (#{cut.size} bytes, #{cut.files} files) into #{file}"
    )
  end
end
