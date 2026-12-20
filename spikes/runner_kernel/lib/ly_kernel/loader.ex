defmodule LyKernel.Loader do
  @moduledoc """
  Runs a bundle in this VM, and takes it out again.

  `mount/2` puts the bundle's `ebin` folders first on the code path and
  loads every module in it at once (`:code.atomic_load/1`): all or none,
  in embedded mode as in interactive, and a beam this runtime cannot load
  (built by a newer OTP) refuses the whole bundle here instead of failing
  later, mid-call. Then the protocols consolidated for the bundle replace
  the kernel's (see the README: a struct of the bundle's that derives
  `Inspect` is otherwise printed whole), and its applications start.

  `unmount/2` stops them, purges every module, takes the folders off the
  path and puts the kernel's own consolidated protocols back.
  """

  def mount(dir, manifest) do
    paths = Enum.map(apps(manifest), &ebin(dir, &1))
    clash = Enum.filter(apps(manifest), &(&1 in loaded_apps()))

    with [] <- clash,
         :ok <- :code.add_pathsa(Enum.map(paths, &String.to_charlist/1)),
         :ok <- load(modules(paths)),
         :ok <- load_consolidated(Path.join(dir, "consolidated")),
         :ok <- start(Enum.map(manifest["start"], &String.to_atom/1)) do
      :ok
    else
      [_ | _] -> {:error, "the bundle carries apps the kernel runs: #{inspect(clash)}"}
      {:error, reason} -> with(:ok <- unmount(dir, manifest), do: {:error, reason})
    end
  end

  def unmount(dir, manifest) do
    for app <- Enum.reverse(apps(manifest)) do
      Application.stop(app)
      Application.unload(app)
    end

    paths = Enum.map(apps(manifest), &ebin(dir, &1))

    for mod <- modules(paths) do
      :code.purge(mod)
      :code.delete(mod)
      :code.purge(mod)
    end

    Enum.each(paths, &:code.del_path(String.to_charlist(&1)))

    # The kernel's own consolidated protocols go back by loading them over
    # the bundle's, never by deleting the bundle's first: Logger inspects
    # as it reports, and in embedded mode nothing loads a missing module
    # again (2026-12-20: the kernel died here). A protocol only the bundle
    # had is not found on the path any more and simply goes.
    for mod <- consolidated(Path.join(dir, "consolidated")) do
      case :code.get_object_code(mod) do
        {^mod, bin, file} ->
          {:module, ^mod} = :code.load_binary(mod, file, bin)
          :code.soft_purge(mod)

        :error ->
          :code.purge(mod)
          :code.delete(mod)
      end
    end

    :ok
  end

  defp load([]), do: :ok

  defp load(mods) do
    case :code.atomic_load(mods) do
      :ok -> :ok
      {:error, errors} -> {:error, "these modules did not load: #{inspect(Enum.take(errors, 5))}"}
    end
  end

  defp load_consolidated(dir) do
    Enum.find_value(consolidated(dir), :ok, fn mod ->
      bin = File.read!(Path.join(dir, Atom.to_string(mod) <> ".beam"))
      :code.purge(mod)

      case :code.load_binary(mod, ~c"#{dir}/#{mod}.beam", bin) do
        {:module, ^mod} -> nil
        {:error, why} -> {:error, "consolidated #{inspect(mod)} did not load: #{inspect(why)}"}
      end
    end)
  end

  defp start(apps) do
    Enum.find_value(apps, :ok, fn app ->
      case Application.ensure_all_started(app) do
        {:ok, _} -> nil
        {:error, why} -> {:error, "#{app} did not start: #{inspect(why, limit: 8)}"}
      end
    end)
  end

  defp modules(paths) do
    for path <- paths, beam <- Path.wildcard(Path.join(path, "*.beam")) do
      beam |> Path.basename(".beam") |> String.to_atom()
    end
  end

  defp consolidated(dir) do
    for beam <- Path.wildcard(Path.join(dir, "*.beam")),
        do: beam |> Path.basename(".beam") |> String.to_atom()
  end

  # Atoms only from a manifest already checked against its hash.
  defp apps(manifest), do: Enum.map(manifest["apps"], &String.to_atom/1)
  defp ebin(dir, app), do: Path.join([dir, "lib", Atom.to_string(app), "ebin"])
  defp loaded_apps, do: for({app, _, _} <- Application.loaded_applications(), do: app)
end
