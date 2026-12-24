defmodule Keel.Bundle do
  @moduledoc """
  Cutting a bundle, and reading one to offer.

  A bundle is a gzipped tar of:

    * `manifest.json`: its name, its applications, which to start and the
      module to enter, what it `needs` (the contract version, OTP, Elixir,
      and the kernel build it was cut against, `Keel.build/1`), whatever
      the host adds (`extra:`), and a SHA-256 per file
    * `lib/<app>/{ebin,priv}`: the root application and every one it
      needs that the kernel does not carry
    * `consolidated/*.beam`: every protocol, consolidated over the
      kernel's code and the bundle's, so a struct of the bundle's that
      derives `Inspect` prints as it says (`Keel.Loader`)

  The same source gives the same bytes: files in order, every entry dated
  1 January 2000 and owned by nobody. Its hash is the SHA-256 of those
  bytes.

      lib = fn app -> List.to_string(:code.lib_dir(app)) end
      Keel.Bundle.cut(lib, "/tmp/thing.bundle",
        kernel: :thing_kernel, exact: [:keel, :thing_kernel, :tether],
        root: :thing, enter: "Elixir.Thing.Entry")
  """

  alias Keel.Transfer

  # 2000-01-01T00:00:00Z: tar's dates for every entry.
  @epoch 946_684_800

  @doc """
  Cut a bundle into `file`. `lib` gives an application's folder in the
  build it is cut from (`:code.lib_dir/1`, or a release's
  `lib/<app>-<vsn>`). Options:

    * `kernel:` (required) the kernel's root application: it and every
      application it needs are what the kernel carries, and left out
    * `exact:` the carried apps named by their modules' MD5s (`Keel.build/1`)
    * `root:` the bundle's root application (its closure less the
      kernel's), or `apps:` the list itself
    * `start:` the applications to start (default `[root]`)
    * `enter:` the entry module's name (`"Elixir.Thing.Entry"`): `enter/1`
      when a kernel runs it, `run/1` for a one-shot command, `idle?/0`
      when it may be switched from
    * `name:` what people see
    * `extra:` a map added to the manifest
    * `erts:` the ERTS version of the kernel (default this VM's)

  Returns `%{hash:, size:, name:, files:, build:}`. Raises when the bundle
  would need an OTP or Elixir application the kernel does not carry.
  """
  def cut(lib, file, opts) do
    kernel_root = Keyword.fetch!(opts, :kernel)
    exact = Keyword.get(opts, :exact, [])
    needs = &needs(lib, &1)
    kernel = Keel.closure([kernel_root], needs)

    apps =
      Keyword.get_lazy(opts, :apps, fn ->
        Keel.closure([Keyword.fetch!(opts, :root)], needs) -- kernel
      end)

    case Enum.filter(apps, &system?/1) do
      [] -> :ok
      apps -> raise "the bundle needs #{inspect(apps)}, which the kernel does not carry"
    end

    files =
      for app <- apps,
          dir = lib.(app),
          path <- Path.wildcard(Path.join(dir, "{ebin,priv}/**/*")),
          File.regular?(path),
          into: %{},
          do: {"lib/#{app}/" <> Path.relative_to(path, dir), File.read!(path)}

    files = Map.merge(files, consolidate(Enum.map(kernel ++ apps, &Path.join(lib.(&1), "ebin"))))
    build = build(lib, kernel, exact, Keyword.get(opts, :erts))
    name = Keyword.get(opts, :name, "bundle")
    start = Keyword.get(opts, :start, [Keyword.get(opts, :root, hd(apps))])

    manifest =
      Map.merge(Keyword.get(opts, :extra, %{}), %{
        "name" => name,
        "apps" => Enum.map(Enum.sort(apps), &Atom.to_string/1),
        "start" => Enum.map(start, &Atom.to_string/1),
        "enter" => Keyword.get(opts, :enter),
        "needs" => %{
          "contract" => hd(Keel.Contract.versions()),
          "otp" => List.to_string(:erlang.system_info(:otp_release)),
          "elixir" => System.version(),
          "build" => build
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
      build: build
    }
  end

  @doc """
  The kernel build a bundle cut from `lib` is for: `Keel.build/1` of the
  `kernel` apps as their beams and `.app` files on disk say, as a kernel
  running them works it out (`Keel.carried/2`).
  """
  def build(lib, kernel, exact, erts \\ nil) do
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
      versions: for(app <- kernel, app not in exact, do: {app, vsn(lib, app)}),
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

  @doc """
  Every protocol on `paths`, consolidated with every implementation on
  them. The same code cut twice is the same bundle.
  """
  def consolidate(paths) do
    paths = Enum.map(paths, &String.to_charlist/1)

    for protocol <- Protocol.extract_protocols(paths), into: %{} do
      {:ok, bin} = Protocol.consolidate(protocol, Protocol.extract_impls(protocol, paths))
      {"consolidated/#{protocol}.beam", ordered(bin)}
    end
  end

  # What Elixir's compiler keeps for itself in a module is a map written in
  # whatever order this VM holds it; written again in a fixed one.
  defp ordered(bin) do
    {:ok, _module, chunks} = :beam_lib.all_chunks(bin)

    {:ok, bin} =
      :beam_lib.build_module(
        for {name, data} <- chunks do
          if name == ~c"ExCk",
            do:
              {name, data |> :erlang.binary_to_term() |> :erlang.term_to_binary([:deterministic])},
            else: {name, data}
        end
      )

    bin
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
  The bundle in `path`, to offer: `%{path, hash, size, parts, name,
  needs}`, or nil when there is none. Read once per file (kept while its
  size and time are the same).
  """
  def read(path) when is_binary(path) do
    with {:ok, %{size: size, mtime: mtime}} <- File.stat(path) do
      key = {path, size, mtime}

      case :persistent_term.get({__MODULE__, path}, nil) do
        {^key, bundle} -> bundle
        _ -> study(path, key)
      end
    else
      _ -> nil
    end
  end

  def read(_path), do: nil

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
      bundle = %{
        path: path,
        hash: Transfer.sha_file(path),
        size: size,
        parts: Transfer.parts(size),
        name: manifest["name"],
        needs: manifest["needs"]
      }

      :persistent_term.put({__MODULE__, path}, {key, bundle})
      bundle
    end
  end

  @doc "What the contract offers for `bundle`."
  def offer(bundle),
    do: %{
      "hash" => bundle.hash,
      "size" => bundle.size,
      "parts" => bundle.parts,
      "name" => bundle.name,
      "needs" => bundle.needs
    }
end
