defmodule Keel.Loader do
  @moduledoc """
  Runs a layer in this VM, and takes it out again.

  `mount/4` checks what the layer would load against what is under it: the
  boot layer (called the kernel here) and the layers mounted before it
  (`allowed/2`), puts the layer's `ebin` folders first on the code
  path and loads every module in it at once (`:code.atomic_load/1`): all
  or none, and a beam this runtime cannot load refuses the whole bundle
  here instead of failing later, mid-call. Then the protocols
  consolidated for the bundle take the place of the kernel's, its
  applications start, and its entry is called (`enter/1` of the module
  the manifest names).

  `unmount/2` stops them, purges every module, takes the folders off the
  path and puts the kernel's own consolidated protocols back.

  ## What a bundle may not replace

  A bundle adds code; it never replaces the kernel's. A module the kernel
  has (loaded, or on its code path: its own, a layer's under it, OTP's
  `:crypto` and `:ssl`, Elixir) may not be in a bundle's apps, and an
  application the kernel has may not be one of the bundle's. So the code
  that checks a layer's files and goes back from a bad one is always the
  boot layer's own. The one exception is consolidated protocols,
  which must cover the bundle's implementations: `consolidated/` may hold
  only protocols (modules exporting `__protocol__/1` and `impl_for/1`),
  each either one the kernel has or one the bundle defines.

  Code a bundle runs can still load anything once it runs, as any code
  in a VM can: the rule keeps a bundle from taking the kernel's place by
  what it carries, so a mistake or a mismatched build is refused before a
  byte of it runs, not after.

  ## Traps

    1. A manifest in ETF names atoms the kernel has never seen, and
       `binary_to_term(_, [:safe])` refuses it. The manifest is JSON, and
       atoms come only from one whose hash was checked.
    2. Embedded mode does not load a module on first use. Unmounting by
       deleting the bundle's consolidated `Inspect` left none, and the
       kernel died the next time Logger inspected something. The kernel's
       own copies are loaded over the bundle's; none is deleted first.
    3. A protocol consolidated without the bundle's implementations does
       not dispatch to them: `@derive {Inspect, except: [:token]}` in a
       bundle printed the token. A bundle carries every protocol
       consolidated over the kernel's code and its own (`Keel.Bundle`),
       exact because it names the kernel build it was cut against.
  """

  @doc """
  Keep the code path to the kernel's own: the `ebin` of every application
  loaded now (what the kernel's boot script loaded) and its consolidated
  protocols. Called once, as a kernel starts, before any bundle.

  A release booted in interactive mode puts every application in its
  `lib/` on the path, those its boot script leaves out too; a program that
  is a kernel and more (a whole server, say) would then find its own copy
  of a bundle's code before the bundle's, and a bundle would be refused as
  replacing what the kernel "has". Returns the paths taken off.
  """
  def confine do
    keep =
      for {app, _, _} <- Application.loaded_applications(),
          dir = :code.lib_dir(app),
          is_list(dir),
          do: Path.join(List.to_string(dir), "ebin")

    for path <- :code.get_path(),
        text = List.to_string(path),
        text not in keep and Path.basename(text) != "consolidated" and text != "." do
      :code.del_path(path)
      text
    end
  end

  @doc """
  Whether the bundle unpacked in `dir` may load here: `:ok`, or
  `{:error, text}`. Nothing is loaded to find out.
  """
  def allowed(dir, manifest) do
    apps = names(manifest["apps"])
    mods = modules(Enum.map(apps, &ebin(dir, &1)))
    kernel_apps = for {app, _, _} <- Application.loaded_applications(), do: Atom.to_string(app)

    cond do
      (clash = Enum.filter(apps, &(&1 in kernel_apps or lib_dir?(&1)))) != [] ->
        {:error, "it carries applications the kernel has: #{Enum.join(clash, ", ")}"}

      (clash = Enum.filter(mods, &kernel_has?/1)) != [] ->
        {:error, "it carries modules the kernel has: #{inspect(Enum.take(clash, 3))}"}

      (bad = Enum.reject(consolidated(Path.join(dir, "consolidated")), &protocol?(&1, dir, mods))) !=
          [] ->
        {:error, "its consolidated/ holds what is not a protocol: #{inspect(Enum.take(bad, 3))}"}

      true ->
        :ok
    end
  end

  @doc """
  Mount the layer unpacked in `dir` and enter it with `context`: `:ok`, or
  `{:error, text}` with nothing of it left in the VM. Options:

    * `enter: false`: mount and start it without entering
    * `runtime:` the runtime's own libraries a layer may ask for
      (`"runtime"` in its manifest); one not listed refuses the layer
    * `before_start:` called once its code is loaded and before any of it
      starts, `:ok` or `{:error, text}` (its state is migrated there,
      `Keel.State`)
  """
  def mount(dir, manifest, context, opts \\ []) do
    paths = Enum.map(names(manifest["apps"]), &ebin(dir, &1))
    before_start = Keyword.get(opts, :before_start, fn -> :ok end)

    with :ok <- allowed(dir, manifest),
         :ok <- lend(names(manifest["runtime"]), Keyword.get(opts, :runtime, [])) do
      with :ok <- :code.add_pathsa(Enum.map(paths, &String.to_charlist/1)),
           :ok <- load(modules(paths)),
           :ok <- load_consolidated(Path.join(dir, "consolidated")),
           :ok <- before_start.(),
           :ok <- start(names(manifest["start"])),
           :ok <-
             if(Keyword.get(opts, :enter, true), do: enter(manifest["enter"], context), else: :ok) do
        :ok
      else
        {:error, why} ->
          unmount(dir, manifest)
          {:error, why}
      end
    end
  end

  @doc "Take the bundle unpacked in `dir` out of this VM."
  def unmount(dir, manifest) do
    apps = names(manifest["apps"])

    for app <- Enum.reverse(apps), atom = String.to_atom(app) do
      Application.stop(atom)
      Application.unload(atom)
    end

    paths = Enum.map(apps, &ebin(dir, &1))

    for mod <- modules(paths) do
      :code.purge(mod)
      :code.delete(mod)
      :code.purge(mod)
    end

    Enum.each(paths, &:code.del_path(String.to_charlist(&1)))
    :code.del_path(String.to_charlist(Path.join(dir, "consolidated")))

    # What is under this layer (the boot layer, or the layer below, whose
    # own `consolidated/` is still on the path) is loaded over it, never
    # deleted first (trap 2). One only this layer had is no longer on the
    # path, and simply goes.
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

  # The runtime's libraries this layer asked for, put last on the code
  # path. They stay there: they are the runtime's, and load only when used.
  defp lend(apps, lent) do
    Enum.find_value(apps, :ok, fn name ->
      app = Enum.find(lent, &(Atom.to_string(&1) == name))
      dir = app && runtime_dir(app)

      cond do
        app == nil -> {:error, "it asks for #{name}, which this node does not lend"}
        dir == nil -> {:error, "it asks for #{name}, which is not here"}
        true -> :code.add_pathz(String.to_charlist(dir)) && nil
      end
    end)
  end

  @doc "The `ebin` folder of one of the runtime's own libraries, on the code path or not; nil if it is not here."
  def runtime_dir(app) do
    on_path =
      case :code.where_is_file(~c"#{app}.app") do
        :non_existing -> nil
        file -> file |> List.to_string() |> Path.dirname()
      end

    on_path || newest(List.to_string(:code.lib_dir()), app)
  end

  defp newest(lib, app) do
    [lib, List.to_string(:code.root_dir()) |> Path.join("lib")]
    |> Enum.uniq()
    |> Enum.flat_map(&Path.wildcard(Path.join(&1, "#{app}-*/ebin")))
    |> Enum.filter(&File.regular?(Path.join(&1, "#{app}.app")))
    |> Enum.sort()
    |> List.last()
  end

  @doc "The entry module a manifest names, or nil."
  def entry(%{"enter" => module}) when is_binary(module), do: String.to_atom(module)
  def entry(_manifest), do: nil

  defp kernel_has?(mod), do: :code.which(mod) != :non_existing or :code.is_loaded(mod) != false

  # An application the kernel could load: its `.app` on the kernel's code
  # path. (Not `:code.lib_dir/1`, which also finds the folders of a release
  # the kernel's boot script leaves off its path.)
  defp lib_dir?(app), do: :code.where_is_file(~c"#{app}.app") != :non_existing

  # A protocol, as its beam says, that is the kernel's or the bundle's own.
  defp protocol?(mod, dir, bundle_mods) do
    beam = Path.join([dir, "consolidated", Atom.to_string(mod) <> ".beam"])

    with {:ok, {^mod, [exports: exports]}} <-
           :beam_lib.chunks(String.to_charlist(beam), [:exports]),
         true <- {:__protocol__, 1} in exports and {:impl_for, 1} in exports do
      mod in bundle_mods or kernel_protocol?(mod)
    else
      _ -> false
    end
  end

  defp kernel_protocol?(mod) do
    kernel_has?(mod) and Code.ensure_loaded?(mod) and function_exported?(mod, :__protocol__, 1)
  end

  defp load([]), do: :ok

  defp load(mods) do
    case :code.atomic_load(mods) do
      :ok -> :ok
      {:error, errors} -> {:error, "these modules did not load: #{inspect(Enum.take(errors, 5))}"}
    end
  end

  # On the path too, so that a layer taken off this one puts these back.
  defp load_consolidated(dir) do
    if File.dir?(dir), do: :code.add_patha(String.to_charlist(dir))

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
      case Application.ensure_all_started(String.to_atom(app)) do
        {:ok, _} -> nil
        {:error, why} -> {:error, "#{app} did not start: #{inspect(why, limit: 8)}"}
      end
    end)
  end

  defp enter(nil, _context), do: :ok

  # The context can hold what a host must not have printed (a key), so a
  # failure is said by its kind alone, never with what the entry was given
  # or gave back (a KeyError's message prints the map it looked in).
  defp enter(module, context) when is_binary(module) do
    case apply(String.to_atom(module), :enter, [context]) do
      :ok -> :ok
      {:error, why} when is_binary(why) -> {:error, why}
      _other -> {:error, "its entry did not say :ok"}
    end
  rescue
    e -> {:error, "its entry raised #{inspect(e.__struct__)}"}
  catch
    kind, _ -> {:error, "its entry failed (#{kind})"}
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

  # Names from a manifest already checked against its hash (trap 1, and
  # `Keel.Store.manifest/1`).
  defp names(list) when is_list(list), do: list
  defp names(_), do: []

  defp ebin(dir, app), do: Path.join([dir, "lib", app, "ebin"])
end
