defmodule Mix.Tasks.Keel.Bundle do
  @shortdoc "Cut a layer for a Keel node from this project's build"
  @moduledoc """
  Cut a lowest layer (`Keel.Bundle.cut/3`) from this project's build:

      mix keel.bundle FILE --kernel APP --root APP [--exact APP ...] [--enter MODULE] [--name NAME]

  `--kernel` is the kernel's root application (left out, with all it
  needs), `--root` the bundle's, `--exact` each carried application named
  by its modules' MD5s, `--enter` the entry module (`Elixir.Thing.Entry`).
  A release cuts its own the same way, from its `lib/` folder, in a step.
  """
  use Mix.Task

  @impl true
  def run(args) do
    {opts, [file], _} =
      OptionParser.parse(args,
        strict: [kernel: :string, root: :string, exact: :keep, enter: :string, name: :string]
      )

    Mix.Task.run("compile")
    Mix.Task.run("loadpaths")

    lib = fn app -> List.to_string(:code.lib_dir(app)) end

    cut =
      Keel.Bundle.cut(lib, Path.expand(file),
        kernel: String.to_atom(opts[:kernel] || Mix.raise("Say --kernel APP")),
        root: String.to_atom(opts[:root] || Mix.raise("Say --root APP")),
        exact: Enum.map(Keyword.get_values(opts, :exact), &String.to_atom/1),
        enter: opts[:enter],
        name: opts[:name] || "bundle"
      )

    Mix.shell().info(
      "Cut #{cut.name}: #{cut.hash} (#{cut.size} bytes, #{cut.files} files, boot layer #{cut.build}) into #{file}"
    )
  end
end
