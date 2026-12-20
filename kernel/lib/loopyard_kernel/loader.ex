defmodule LoopyardKernel.Loader do
  @moduledoc """
  Runs a bundle in this VM, and takes it out again.

  `mount/3` puts the bundle's `ebin` folders first on the code path and
  loads every module in it at once (`:code.atomic_load/1`): all or none,
  in embedded mode as in interactive, and a beam this runtime cannot load
  refuses the whole bundle here instead of failing later, mid-call. Then
  the protocols consolidated for the bundle take the place of the
  kernel's, its applications start, and its entry is called with what the
  kernel knows (`enter`, the manifest says which module).

  `unmount/2` stops them, purges every module, takes the folders off the
  path and puts the kernel's own consolidated protocols back.

  Three traps the spike found, and what is done about each:

    1. A manifest in ETF names atoms the kernel has never seen, and
       `binary_to_term(_, [:safe])` refuses it. The manifest is JSON, and
       atoms come only from one whose hash was checked.
    2. Embedded mode does not load a module on first use. Unmounting by
       deleting the bundle's consolidated `Inspect` left none, and the
       kernel died the next time Logger inspected something. The kernel's
       own copies are loaded over the bundle's; none is deleted first.
    3. A protocol consolidated without the bundle's implementations does
       not dispatch to them: `@derive {Inspect, except: [:token]}` in a
       bundle printed the token, and `JSON.Encoder` raised. A bundle
       carries every protocol consolidated over the kernel's code and its
       own (`Loopyard.Bundle`), exact because it names the kernel build it
       was cut against (`LoopyardKernel.cannot_run/1`).
  """

  @doc """
  Mount the bundle unpacked in `dir` and enter it with `context`: `:ok`,
  or `{:error, text}` with nothing of it left in the VM.
  """
  def mount(dir, manifest, context) do
    apps = atoms(manifest["apps"])
    paths = Enum.map(apps, &ebin(dir, &1))
    clash = Enum.filter(apps, &(&1 in loaded_apps()))

    with [] <- clash,
         :ok <- :code.add_pathsa(Enum.map(paths, &String.to_charlist/1)),
         :ok <- load(modules(paths)),
         :ok <- load_consolidated(Path.join(dir, "consolidated")),
         :ok <- start(atoms(manifest["start"])),
         :ok <- enter(manifest["enter"], context) do
      :ok
    else
      [_ | _] ->
        {:error, "it carries applications the kernel runs: #{inspect(clash)}"}

      {:error, why} ->
        unmount(dir, manifest)
        {:error, why}
    end
  end

  @doc "Take the bundle unpacked in `dir` out of this VM."
  def unmount(dir, manifest) do
    apps = atoms(manifest["apps"])

    for app <- Enum.reverse(apps) do
      Application.stop(app)
      Application.unload(app)
    end

    paths = Enum.map(apps, &ebin(dir, &1))

    for mod <- modules(paths) do
      :code.purge(mod)
      :code.delete(mod)
      :code.purge(mod)
    end

    Enum.each(paths, &:code.del_path(String.to_charlist(&1)))

    # Loaded over the bundle's, never deleted first (trap 2). One only the
    # bundle had is no longer on the path, and simply goes.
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
      beam = Path.join(dir, Atom.to_string(mod) <> ".beam")
      :code.purge(mod)

      case :code.load_binary(mod, String.to_charlist(beam), File.read!(beam)) do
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

  # The bundle's entry: `enter(context)` of the module the manifest names,
  # `:ok` or `{:error, text}`. A raise is a failure like any other.
  defp enter(nil, _context), do: :ok

  defp enter(module, context) when is_binary(module) do
    case apply(String.to_atom(module), :enter, [context]) do
      :ok -> :ok
      {:error, why} when is_binary(why) -> {:error, why}
      other -> {:error, "its entry said #{inspect(other, limit: 8)}"}
    end
  rescue
    e -> {:error, "its entry raised: " <> Exception.message(e)}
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

  # Atoms only from a manifest already checked against its hash (trap 1).
  defp atoms(names) when is_list(names), do: Enum.map(names, &String.to_atom/1)
  defp atoms(_), do: []

  defp ebin(dir, app), do: Path.join([dir, "lib", Atom.to_string(app), "ebin"])
  defp loaded_apps, do: for({app, _, _} <- Application.loaded_applications(), do: app)
end
