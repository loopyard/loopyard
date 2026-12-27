defmodule Loopyard.Deploy.Manifest do
  @moduledoc """
  What a build is made of, as far as a deploy has to know: written into
  every packed build (`releases/<vsn>/deploy.json`, `mix package`), read by
  the server that is to take it, and compared with its own
  (`Loopyard.Deploy.Plan`).

  Worked out when packing, from the build itself, since the packed program
  carries stripped code. Nothing in it depends on the folder it was built
  in or on the order a compiler happened to put things in, so two builds of
  one commit say the same:

    * a dependency is its source (with the toolchain and config, which are
      in here too). Its compiled code is not compared: two compilations of
      the same Jason differ.
    * a module of ours is its expanded code, without line numbers.
  """

  alias Loopyard.{Format, StateVersion}

  @file_name "deploy.json"

  # --- reading ---

  @doc "The manifest of the build unpacked in `root`, or nil."
  def read(root) do
    with [file] <- Path.wildcard(Path.join([root, "releases", "*", @file_name])),
         {:ok, text} <- File.read(file),
         {:ok, %{"version" => 1} = manifest} <- JSON.decode(text),
         do: manifest,
         else: (_ -> nil)
  end

  @doc "Every module of ours in `manifest`: name => facts."
  def modules(manifest),
    do:
      Enum.reduce(manifest["ours"], %{}, fn {_app, %{"modules" => m}}, all ->
        Map.merge(all, m)
      end)

  # --- cutting ---

  @doc """
  Write the manifest of the release assembled in `release.path`. Options:
  `ours` (our applications), `sources` (`%{app => folder}` of the
  dependencies), `root` (the project's folder), `build` (mix's build folder,
  whose code still has its debug information), `launcher` (its text) and
  `entitlements` (what macOS lets the runtime do, or nil).
  """
  def cut(release, opts) do
    releases = Path.join([release.path, "releases", release.version])
    file = Path.join(releases, @file_name)
    File.write!(file, JSON.encode!(manifest(release, releases, Map.new(opts))))
    file
  end

  defp manifest(release, releases, opts) do
    apps = Map.keys(release.applications)

    lib = fn app ->
      Path.join([release.path, "lib", "#{app}-#{release.applications[app][:vsn]}"])
    end

    {deps, system} = Enum.split_with(apps -- opts.ours, &Map.has_key?(opts.sources, &1))

    %{
      "version" => 1,
      "runtime" =>
        Map.merge(
          %{
            "erts" => to_string(release.erts_version),
            "elixir" => System.version(),
            "launcher" => digest({flags(opts.launcher), opts[:entitlements]})
          },
          Map.new(system, &{Atom.to_string(&1), system(lib.(&1), release.applications[&1][:vsn])})
        ),
      "deps" =>
        Map.new(deps, fn app ->
          vsn = to_string(release.applications[app][:vsn])
          {Atom.to_string(app), vsn <> " " <> source(opts.sources[app], lib.(app))}
        end),
      "config" => config(Path.join(releases, "sys.config"), apps, opts.root),
      "ours" =>
        for app <- opts.ours, app in apps, into: %{} do
          ebin = Path.join([opts.build, "lib", Atom.to_string(app), "ebin"])

          {Atom.to_string(app),
           %{"spec" => spec(ebin, app), "modules" => modules(ebin, opts.root)}}
        end,
      "protocols" => protocols(Path.join(releases, "consolidated"), Enum.map(apps, lib)),
      "tree" => tree(),
      "format" => Format.current()
    }
  end

  @doc false
  # How the launcher starts the VM, which a running one was started with.
  # The rest of it (unpacking, a runner's trial) is nothing to a server that
  # runs. A launcher it cannot be found in is not packed.
  def flags(launcher) do
    [_, flags] = Regex.split(~r/\n(?=exec [^\n]*"\$root\/erts-)/, launcher)
    flags
  end

  # Erlang's and Elixir's own: their version, and their native libraries.
  defp system(dir, vsn) do
    native =
      Path.wildcard(Path.join(dir, "priv/**/*.so")) |> Enum.sort() |> Enum.map(&File.read!/1)

    "#{vsn} #{digest(native)}"
  end

  defp source(dir, built) do
    from = ["{lib,src,include,c_src,native}/**/*", "mix.exs", "rebar.*"]

    files =
      for pattern <- from, path <- Path.wildcard(Path.join(dir, pattern)), File.regular?(path) do
        {Path.relative_to(path, dir), digest(File.read!(path))}
      end

    priv =
      for path <- Path.wildcard(Path.join(built, "priv/**/*")), File.regular?(path) do
        {Path.relative_to(path, built), digest(File.read!(path))}
      end

    digest({Enum.sort(files), Enum.sort(priv)})
  end

  defp config(file, apps, root) do
    {:ok, [config]} = :file.consult(String.to_charlist(file))

    for {app, env} <- config,
        app in apps,
        into: %{},
        do: {Atom.to_string(app), digest(plain(env, root))}
  end

  defp spec(ebin, app) do
    {:ok, [{:application, ^app, spec}]} =
      :file.consult(String.to_charlist(Path.join(ebin, "#{app}.app")))

    digest(spec |> Keyword.drop([:modules, :vsn, :description]) |> Enum.sort())
  end

  defp protocols(consolidated, libs) do
    ebins = Enum.map(libs, &String.to_charlist(Path.join(&1, "ebin")))

    for beam <- Path.wildcard(Path.join(consolidated, "*.beam")), into: %{} do
      protocol = beam |> Path.basename(".beam") |> String.to_atom()
      impls = protocol |> Protocol.extract_impls(ebins) |> Enum.sort()
      {Atom.to_string(protocol), digest(impls)}
    end
  end

  # The children the server starts, as it starts them (`Loopyard.Application`),
  # and the sockets its endpoint keeps processes for.
  defp tree do
    home = Application.get_env(:loopyard, :home)
    Application.put_env(:loopyard, :home, "/home")

    children =
      for child <- Loopyard.Application.children(Loopyard.Application.example()) do
        spec = Supervisor.child_spec(child, [])
        {inspect(spec.id), digest(plain(spec, "/home"))}
      end

    sockets = {"sockets", digest(plain(LoopyardWeb.Endpoint.__sockets__(), "/home"))}

    if home,
      do: Application.put_env(:loopyard, :home, home),
      else: Application.delete_env(:loopyard, :home)

    Enum.map(children ++ [sockets], &Tuple.to_list/1)
  end

  # --- one module ---

  defp modules(ebin, root) do
    for beam <- Path.wildcard(Path.join(ebin, "*.beam")), into: %{} do
      {beam |> Path.basename(".beam"), module(beam, root)}
    end
  end

  @doc "What a deploy has to know of the module compiled in `beam`."
  def module(beam, root) do
    beam = String.to_charlist(beam)

    {:ok, {module, [attributes: attributes, exports: exports]}} =
      :beam_lib.chunks(beam, [:attributes, :exports])

    code = debug(beam)

    %{
      "code" =>
        digest({
          for(
            {fa, kind, _, clauses} <- code.definitions,
            do: {fa, kind, bare(clauses(clauses), root)}
          ),
          plain(code.attributes, root),
          plain(code.struct, root)
        }),
      "starts" => starts(code, root),
      "roles" =>
        for({:behaviour, list} <- attributes, role <- list, do: inspect(role)) |> Enum.sort(),
      "struct" => fields(code),
      "on_load" => Keyword.has_key?(attributes, :on_load),
      "state" => if({:__state_version__, 0} in exports, do: state(module))
    }
    |> Map.reject(fn {_, v} -> v in [nil, false, []] end)
  end

  defp debug(beam) do
    case :beam_lib.chunks(beam, [:debug_info]) do
      {:ok, {_, [debug_info: {:debug_info_v1, :elixir_erl, {:elixir_v1, map, _}}]}} ->
        %{
          definitions: Enum.sort_by(map.definitions, &elem(&1, 0)),
          attributes: map.attributes |> Keyword.delete(:vsn) |> Enum.sort(),
          struct: map.struct
        }

      # Without it a module is its compiled code: never thought the same
      # when it is not.
      _ ->
        {:ok, {_, md5}} = :beam_lib.md5(beam)
        %{definitions: [], attributes: [md5: md5], struct: nil}
    end
  end

  defp fields(%{struct: nil}), do: nil
  defp fields(%{struct: list}), do: list |> Enum.map(&Atom.to_string(&1.field)) |> Enum.sort()

  # How a process of it starts: `init/1` and every function of the module
  # it leads to.
  defp starts(%{definitions: definitions}, root) do
    defs = Map.new(definitions, fn {fa, _, _, clauses} -> {fa, clauses} end)

    if Map.has_key?(defs, {:init, 1}) do
      reached = reach([{:init, 1}], defs, MapSet.new())
      digest(for fa <- Enum.sort(reached), do: {fa, bare(clauses(defs[fa]), root)})
    end
  end

  defp reach([], _defs, seen), do: MapSet.to_list(seen)

  defp reach([fa | rest], defs, seen) do
    if MapSet.member?(seen, fa) do
      reach(rest, defs, seen)
    else
      called = called(clauses(defs[fa]), [])
      next = called |> Enum.uniq() |> Enum.filter(&Map.has_key?(defs, &1))
      reach(next ++ rest, defs, MapSet.put(seen, fa))
    end
  end

  # The functions of the module that code calls or captures. Expanded code
  # is not strictly quoted code (it holds data as it is), so it is walked as
  # a term.
  defp called({:/, _, [{name, _, context}, arity]}, found)
       when is_atom(name) and is_atom(context) and is_integer(arity),
       do: [{name, arity} | found]

  defp called({name, meta, args}, found) when is_atom(name) and is_list(meta) and is_list(args),
    do: called(args, [{name, length(args)} | found])

  defp called([head | tail], found), do: called(tail, called(head, found))
  defp called(tuple, found) when is_tuple(tuple), do: called(Tuple.to_list(tuple), found)
  defp called(_other, found), do: found

  defp clauses(clauses), do: for({_meta, args, guards, body} <- clauses, do: {args, guards, body})

  defp state(module) do
    declared = StateVersion.of(module)

    %{
      "handler" => declared.handler,
      "version" => declared.version,
      "converts" => declared.converts,
      "keys" =>
        if(is_list(declared.keys),
          do: Enum.sort(Enum.map(declared.keys, &Atom.to_string/1) ++ inner(declared.inner)),
          else: Atom.to_string(declared.keys)
        )
    }
  end

  defp inner(inner), do: for({key, keys} <- inner, k <- keys, do: "#{key}.#{k}")

  # --- the same thing said the same way ---

  @doc false
  # A term without what differs between two builds of one source: the
  # order of a map, the folder it was built in.
  def plain(text, root) when is_binary(text), do: String.replace(text, root, "@")
  def plain([head | tail], root), do: [plain(head, root) | plain(tail, root)]

  def plain(tuple, root) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> Enum.map(&plain(&1, root)) |> List.to_tuple()

  def plain(map, root) when is_map(map),
    do: map |> :maps.to_list() |> Enum.map(&plain(&1, root)) |> Enum.sort()

  def plain(fun, _root) when is_function(fun) do
    info = Function.info(fun)
    {info[:module], if(info[:type] == :external, do: info[:name]), info[:arity]}
  end

  def plain(other, _root) when is_pid(other) or is_reference(other) or is_port(other), do: nil
  def plain(other, _root), do: other

  # The same for expanded code, without its line numbers and other
  # metadata. Data in code is escaped, so a three-part tuple with a list
  # in the middle is always a node here, and only here.
  defp bare({:%{}, meta, pairs}, root) when is_list(meta) and is_list(pairs),
    do: {:%{}, [], pairs |> bare(root) |> Enum.sort()}

  defp bare({form, meta, args}, root) when is_list(meta) and (is_list(args) or is_atom(args)),
    do: {bare(form, root), [], bare(args, root)}

  defp bare([head | tail], root), do: [bare(head, root) | bare(tail, root)]

  defp bare(tuple, root) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> Enum.map(&bare(&1, root)) |> List.to_tuple()

  defp bare(other, root), do: plain(other, root)

  defp digest(term) do
    :sha256
    |> :crypto.hash(:erlang.term_to_binary(term, [:deterministic, minor_version: 2]))
    |> Base.encode16(case: :lower)
    |> binary_part(0, 32)
  end
end
