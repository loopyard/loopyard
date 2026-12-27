defmodule Keel.Bundle do
  @moduledoc """
  Cutting a layer, and reading a stack of them to offer.

  A layer is a bundle: a gzipped tar of

    * `manifest.json`: its name, its applications, which to start and the
      module to enter, the runtime's libraries it asks for, what it `needs`
      (OTP, Elixir, the boot layer's build it was cut against,
      `Keel.build/1`, and the stack of layers under it), the format of the
      state it keeps (`Keel.State`), whatever the host adds (`extra:`),
      and a SHA-256 per file
    * `lib/<app>/{ebin,priv}`: the root application and every one it
      needs that nothing under it carries
    * `consolidated/*.beam`: every protocol, consolidated over all the code
      under it and its own, so a struct of the layer's that derives
      `Inspect` prints as it says (`Keel.Loader`)

  The same source gives the same bytes: files in order, every entry dated
  1 January 2000 and owned by nobody. Its hash is the SHA-256 of those
  bytes.

      lib = fn app -> List.to_string(:code.lib_dir(app)) end
      boot = [kernel: :thing_boot, exact: [:keel, :thing_boot], runtime: [:ssl]]
      link = Keel.Bundle.cut(lib, "1-link.layer", boot ++ [root: :thing_link, enter: "Elixir.Link"])
      Keel.Bundle.cut(lib, "2-thing.layer", boot ++ [below: [link], root: :thing, enter: "Elixir.Thing"])
  """

  alias Keel.Transfer

  # 2000-01-01T00:00:00Z: tar's dates for every entry.
  @epoch 946_684_800

  @doc """
  Cut a layer into `file`. `lib` gives an application's folder in the
  build it is cut from (`:code.lib_dir/1`, or a release's
  `lib/<app>-<vsn>`). Options:

    * `kernel:` (required) the boot layer's root application: it and every
      application it needs are left out
    * `exact:` the boot layer's apps named by their modules' MD5s
    * `runtime:` the runtime's libraries the boot layer lends
    * `below:` the layers under this one, lowest first, as this function
      returned them
    * `root:` the layer's root application (its closure less all that), or
      `apps:` the list itself
    * `asks:` runtime libraries it uses without its applications saying so
    * `start:` the applications to start (default `[root]`)
    * `enter:` the entry module's name (`"Elixir.Thing.Entry"`,
      `Keel.Stack`)
    * `state:` the state it keeps (`Keel.State`)
    * `name:` what people see
    * `extra:` a map added to the manifest
    * `erts:` the ERTS version of the boot layer (default this VM's)

  Returns `%{hash:, size:, name:, files:, build:, apps:, file:, lib:}`. Raises
  when the layer would need an OTP or Elixir application that is neither
  the boot layer's nor lent by it.
  """
  def cut(lib, file, opts) do
    kernel_root = Keyword.fetch!(opts, :kernel)
    exact = Keyword.get(opts, :exact, [])
    lent = Keyword.get(opts, :runtime, [])
    lib = or_lent(lib, lent)
    below = Keyword.get(opts, :below, [])
    needs = &needs(lib, &1)
    kernel = Keel.closure([kernel_root], needs)
    under = Enum.flat_map(below, & &1.apps)

    asked =
      if apps = opts[:apps],
        do: apps,
        else: Keel.closure([Keyword.fetch!(opts, :root)], needs)

    apps = asked -- (kernel ++ lent ++ under)

    runtime =
      (asked ++ Keyword.get(opts, :asks, []))
      |> Keel.closure(needs)
      |> Enum.filter(&(&1 in lent and &1 not in kernel))

    case Enum.filter(apps, &system?/1) do
      [] -> :ok
      apps -> raise "the layer needs #{inspect(apps)}, which the boot layer neither has nor lends"
    end

    files =
      for app <- apps,
          dir = lib.(app),
          path <- Path.wildcard(Path.join(dir, "{ebin,priv}/**/*")),
          File.regular?(path),
          into: %{},
          do: {"lib/#{app}/" <> Path.relative_to(path, dir), File.read!(path)}

    ebins = Enum.map(kernel ++ under ++ apps, &Path.join(lib.(&1), "ebin"))
    files = Map.merge(files, consolidate(ebins))
    build = build(lib, kernel, exact, Keyword.get(opts, :erts), lent)
    name = Keyword.get(opts, :name, "layer")
    start = Keyword.get(opts, :start, [Keyword.get(opts, :root, hd(apps))])

    manifest =
      Map.merge(Keyword.get(opts, :extra, %{}), %{
        "name" => name,
        "apps" => Enum.map(Enum.sort(apps), &Atom.to_string/1),
        "start" => Enum.map(start, &Atom.to_string/1),
        "enter" => Keyword.get(opts, :enter),
        "runtime" => Enum.map(runtime, &Atom.to_string/1),
        "state" => Keyword.get(opts, :state),
        "needs" => %{
          "otp" => List.to_string(:erlang.system_info(:otp_release)),
          "elixir" => System.version(),
          "build" => build,
          "on" => Keel.stack_id(Enum.map(below, & &1.hash))
        },
        "files" => Map.new(files, fn {path, bin} -> {path, Transfer.sha(bin)} end)
      })
      |> Map.reject(fn {_k, v} -> is_nil(v) end)

    write(file, [{"manifest.json", JSON.encode!(manifest)} | Enum.sort(files)])

    %{
      hash: Transfer.sha_file(file),
      size: File.stat!(file).size,
      name: name,
      files: map_size(files),
      build: build,
      apps: apps,
      file: file,
      lib: lib
    }
  end

  @doc """
  The boot layer's build a layer cut from `lib` is for: `Keel.build/1` of
  the `kernel` apps and those it lends as their beams and `.app` files on
  disk say, as a node running them works it out (`Keel.carried/3`).
  """
  def build(lib, kernel, exact, erts \\ nil, lent \\ []) do
    Keel.build(%{
      exact:
        for app <- kernel, app in exact do
          beams = Path.wildcard(Path.join([lib.(app), "ebin", "*.beam"]))

          {app,
           Enum.map(beams, fn beam ->
             {:ok, {mod, md5}} = :beam_lib.md5(String.to_charlist(beam))
             {mod, md5}
           end)}
        end,
      versions:
        for(app <- kernel ++ (lent -- kernel), app not in exact, do: {app, vsn(lib, app)}),
      erts: erts || List.to_string(:erlang.system_info(:version))
    })
  end

  defp spec(lib, app) do
    with dir when is_binary(dir) <- safe_lib(lib, app),
         {:ok, [{:application, ^app, spec}]} <-
           :file.consult(String.to_charlist(Path.join([dir, "ebin", "#{app}.app"]))) do
      spec
    else
      _ -> nil
    end
  end

  # A library the runtime lends may be one the build it is cut from does not
  # have on its path (`Keel.Loader.runtime_dir/1` finds it as a node does).
  defp or_lent(lib, lent) do
    fn app ->
      dir = safe_lib(lib, app)

      if app in lent and not (is_binary(dir) and File.dir?(dir)),
        do:
          with(ebin when is_binary(ebin) <- Keel.Loader.runtime_dir(app), do: Path.dirname(ebin)),
        else: dir
    end
  end

  defp safe_lib(lib, app) do
    lib.(app)
  rescue
    _ -> nil
  end

  defp needs(lib, app) do
    case spec(lib, app) do
      nil ->
        :missing

      spec ->
        Keyword.get(spec, :applications, []) ++ Keyword.get(spec, :included_applications, [])
    end
  end

  defp vsn(lib, app), do: to_string(Keyword.fetch!(spec(lib, app), :vsn))

  # OTP's and Elixir's own applications: a kernel's release has them.
  defp system?(app) do
    case :code.lib_dir(app) do
      {:error, _} ->
        false

      dir ->
        dir = List.to_string(dir)
        elixir = :elixir |> :code.lib_dir() |> List.to_string() |> Path.dirname()
        String.starts_with?(dir, [List.to_string(:code.root_dir()), elixir])
    end
  end

  @doc "Every protocol on `paths`, consolidated with every implementation on them."
  def consolidate(paths) do
    paths = Enum.map(paths, &String.to_charlist/1)

    for protocol <- Protocol.extract_protocols(paths), into: %{} do
      {:ok, bin} = Protocol.consolidate(protocol, Protocol.extract_impls(protocol, paths))
      {"consolidated/#{protocol}.beam", in_order(bin)}
    end
  end

  # What the compiler leaves there for itself is written in an order that
  # changes from one VM to the next, so the same source would be another
  # layer: written again in one order. (Not left out: consolidating needs it,
  # and a node that runs a layer may cut the next.)
  defp in_order(beam) do
    {:ok, _, chunks} = :beam_lib.all_chunks(beam)

    chunks =
      for {name, bin} <- chunks do
        if name == ~c"ExCk",
          do: {name, bin |> :erlang.binary_to_term() |> :erlang.term_to_binary([:deterministic])},
          else: {name, bin}
      end

    {:ok, beam} = :beam_lib.build_module(chunks)
    beam
  end

  defp write(file, entries) do
    File.mkdir_p!(Path.dirname(file))
    part = file <> ".part"
    File.rm(part)
    {:ok, tar} = :erl_tar.open(String.to_charlist(part), [:write, :compressed])
    fixed = [mtime: @epoch, atime: @epoch, ctime: @epoch, uid: 0, gid: 0]

    for {name, bin} <- entries,
        do: :ok = :erl_tar.add(tar, bin, String.to_charlist(name), fixed)

    :ok = :erl_tar.close(tar)
    File.rename!(part, file)
  end

  # --- offering it ---

  @doc """
  The stack whose layers are the files `paths`, lowest first, to offer:
  `%{hash, name, size, layers: [%{path, hash, size, parts, name, needs}]}`,
  or nil when one is not there or not a layer. It is called what its
  highest layer is. Each file is read once (kept while its size and time
  are the same).
  """
  def read(paths) when is_list(paths) and paths != [] do
    layers = Enum.map(paths, &layer/1)

    if Enum.all?(layers) do
      %{
        hash: Keel.stack_id(Enum.map(layers, & &1.hash)),
        name: List.last(layers).name,
        size: layers |> Enum.map(& &1.size) |> Enum.sum(),
        layers: layers
      }
    end
  end

  def read(_paths), do: nil

  defp layer(path) do
    with {:ok, %{size: size, mtime: mtime}} <- File.stat(path) do
      key = {path, size, mtime}

      case :persistent_term.get({__MODULE__, path}, nil) do
        {^key, layer} -> layer
        _ -> study(path, key)
      end
    else
      _ -> nil
    end
  end

  @doc "What is in `path`'s manifest, or nil."
  def manifest(path) do
    with {:ok, [{_, json}]} <-
           :erl_tar.extract(String.to_charlist(path), [
             :memory,
             :compressed,
             files: [~c"manifest.json"]
           ]),
         {:ok, manifest} <- JSON.decode(json) do
      manifest
    else
      _ -> nil
    end
  end

  defp study(path, {_, size, _} = key) do
    with %{} = manifest <- manifest(path) do
      layer = %{
        path: path,
        hash: Transfer.sha_file(path),
        size: size,
        parts: Transfer.parts(size),
        name: manifest["name"],
        needs: manifest["needs"]
      }

      :persistent_term.put({__MODULE__, path}, {key, layer})
      layer
    end
  end

  @doc "What the contract offers for `stack` (`read/1`)."
  def offer(stack) do
    %{
      "hash" => stack.hash,
      "name" => stack.name,
      "layers" =>
        for layer <- stack.layers do
          Map.new(~w(hash size parts name needs)a, &{Atom.to_string(&1), Map.fetch!(layer, &1)})
        end
    }
  end

  @doc "Part `n` of the layer `hash` of `stack`: `{:ok, bytes}` or `{:error, :no_such_part}`."
  def part(stack, hash, n) do
    case Enum.find(stack.layers, &(&1.hash == hash)) do
      nil -> {:error, :no_such_part}
      layer -> Transfer.part(layer.path, layer.size, n)
    end
  end

  @doc "Why a node that is `about` cannot run `stack`, or nil (`Keel.cannot_run/3`)."
  def cannot_run(stack, about) do
    stack.layers
    |> Enum.with_index()
    |> Enum.find_value(fn {layer, n} ->
      below = stack.layers |> Enum.take(n) |> Enum.map(& &1.hash) |> Keel.stack_id()
      Keel.cannot_run(layer.needs, about, below)
    end)
  end
end
