defmodule Loopyard.Bundle do
  @moduledoc """
  The runner as a bundle a machine's kernel runs (`LoopyardKernel`): cut
  from the same build as the server, so the two always match, and served
  by the server over the kernel's contract (`Loopyard.KernelLink`).

  A bundle is a gzipped tar of:

    * `manifest.json`: its name, its applications, which to start and the
      module to enter, what it `needs` (the contract version, OTP, Elixir,
      and the kernel build it was cut against), the `Loopyard.Wire`
      version it speaks, and a SHA-256 per file
    * `lib/<app>/{ebin,priv}`: the runner and every library it needs that
      the kernel does not carry (it carries `:loopyard_kernel` and everything
      that needs)
    * `consolidated/*.beam`: every protocol, consolidated over the
      kernel's code and the bundle's, so a struct of the bundle's that
      derives `Inspect` is printed as it says (`LoopyardKernel.Loader`)

  Its hash is the SHA-256 of those bytes, and the same source gives the
  same bytes: files in order, every entry dated 1 January 2000 and owned
  by nobody (`cut/3`).

  `mix package` cuts one from the release it just assembled and puts it in
  the server's `priv/runner.bundle`; `mix loopyard.bundle` cuts one from
  this checkout's build, for tests and a server started from a checkout
  (`config :loopyard, bundle: path`).
  """

  @kernel :loopyard_kernel
  @runner :loopyard_runner
  @entry "Elixir.LoopyardRunner.UnderKernel"
  # 2000-01-01T00:00:00Z: tar's dates for every entry, so the bytes are
  # the source's alone.
  @epoch 946_684_800

  @doc """
  Cut the bundle into `file`. `lib` gives an application's folder in the
  build it is cut from (`:code.lib_dir/1`, or a release's `lib/<app>-<vsn>`).
  Options: `name` (what people see), `apps` (instead of the runner's, for
  tests), `start` and `enter`. Returns `%{hash:, size:, name:, files:}`.
  """
  def cut(lib, file, opts \\ []) do
    kernel = closure([@kernel], lib)
    apps = Keyword.get_lazy(opts, :apps, fn -> closure([@runner], lib) -- kernel end)

    case Enum.filter(apps, &system?(&1, lib)) do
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
    name = Keyword.get(opts, :name, to_string(Application.spec(:loopyard, :vsn) || "dev"))

    manifest = %{
      "name" => name,
      "apps" => Enum.map(Enum.sort(apps), &Atom.to_string/1),
      "start" => Enum.map(Keyword.get(opts, :start, [@runner]), &Atom.to_string/1),
      "enter" => Keyword.get(opts, :enter, @entry),
      "needs" => %{
        "contract" => hd(LoopyardKernel.Contract.versions()),
        "otp" => List.to_string(:erlang.system_info(:otp_release)),
        "elixir" => System.version(),
        "build" => build(lib)
      },
      "wire" => Loopyard.Wire.version(),
      "files" => Map.new(files, fn {path, bin} -> {path, sha(bin)} end)
    }

    write(file, [{"manifest.json", JSON.encode!(manifest)} | Enum.sort(files)])

    %{
      hash: LoopyardKernel.Store.sha_file(file),
      size: File.stat!(file).size,
      name: name,
      files: map_size(files)
    }
  end

  @doc """
  The kernel build a bundle cut from `lib` is for: `LoopyardKernel.build/0`,
  from the beams on disk rather than the modules loaded.
  """
  def build(lib) do
    LoopyardKernel.built_against()
    |> Enum.flat_map(&Path.wildcard(Path.join([lib.(&1), "ebin", "*.beam"])))
    |> Enum.map(fn beam ->
      {:ok, {mod, md5}} = :beam_lib.md5(String.to_charlist(beam))
      {mod, md5}
    end)
    |> LoopyardKernel.fingerprint()
  end

  # An application and every one it needs, as their `.app` files say.
  defp closure(apps, lib), do: closure(apps, lib, [])

  defp closure([], _lib, seen), do: Enum.reverse(seen)

  defp closure([app | rest], lib, seen) do
    if app in seen do
      closure(rest, lib, seen)
    else
      {:ok, [{:application, ^app, spec}]} =
        :file.consult(String.to_charlist(Path.join([lib.(app), "ebin", "#{app}.app"])))

      needs =
        Keyword.get(spec, :applications, []) ++ Keyword.get(spec, :included_applications, [])

      closure(needs ++ rest, lib, [app | seen])
    end
  end

  # OTP's and Elixir's own applications: the kernel's release has them.
  defp system?(app, _lib) do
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
      {"consolidated/#{protocol}.beam", bin}
    end
  end

  defp write(file, entries) do
    File.mkdir_p!(Path.dirname(file))
    part = file <> ".part"
    {:ok, tar} = :erl_tar.open(String.to_charlist(part), [:write, :compressed])
    fixed = [mtime: @epoch, atime: @epoch, ctime: @epoch, uid: 0, gid: 0]

    for {name, bin} <- entries,
        do: :ok = :erl_tar.add(tar, bin, String.to_charlist(name), fixed)

    :ok = :erl_tar.close(tar)
    File.rename!(part, file)
  end

  defp sha(bin), do: LoopyardKernel.Store.sha(bin)

  # --- serving it ---

  @doc """
  The bundle this server offers: `%{path, hash, size, parts, name, needs}`,
  or nil when it has none. The packed server's is `priv/runner.bundle`;
  one run from a checkout has the one `config :loopyard, bundle:` or
  `LOOPYARD_BUNDLE` names, or none. Read once per file.
  """
  def current do
    with path when is_binary(path) <- path(),
         {:ok, %{size: size, mtime: mtime}} <- File.stat(path) do
      key = {path, size, mtime}

      case :persistent_term.get({__MODULE__, :current}, nil) do
        {^key, bundle} -> bundle
        _ -> read(path, key)
      end
    else
      _ -> nil
    end
  end

  defp read(path, key) do
    {:ok, [{_, json}]} =
      :erl_tar.extract(String.to_charlist(path), [
        :memory,
        :compressed,
        files: [~c"manifest.json"]
      ])

    manifest = JSON.decode!(json)
    size = File.stat!(path).size

    bundle = %{
      path: path,
      hash: LoopyardKernel.Store.sha_file(path),
      size: size,
      parts:
        div(size + LoopyardKernel.Contract.part_bytes() - 1, LoopyardKernel.Contract.part_bytes()),
      name: manifest["name"],
      needs: manifest["needs"]
    }

    :persistent_term.put({__MODULE__, :current}, {key, bundle})
    bundle
  end

  defp path do
    Application.get_env(:loopyard, :bundle) || System.get_env("LOOPYARD_BUNDLE") ||
      with dir when is_list(dir) <- :code.priv_dir(:loopyard),
           file = Path.join(List.to_string(dir), "runner.bundle"),
           true <- File.regular?(file),
           do: file,
           else: (_ -> nil)
  end

  @doc "What the kernel contract offers for `bundle`."
  def offer(bundle),
    do: %{
      "hash" => bundle.hash,
      "size" => bundle.size,
      "parts" => bundle.parts,
      "name" => bundle.name,
      "needs" => bundle.needs
    }

  @doc "Part `n` of `bundle`'s bytes, or nil."
  def part(bundle, n) when is_integer(n) and n >= 0 do
    size = LoopyardKernel.Contract.part_bytes()

    with true <- n < bundle.parts,
         {:ok, io} <- File.open(bundle.path, [:read, :binary]) do
      try do
        case :file.pread(io, n * size, size) do
          {:ok, bin} -> bin
          _ -> nil
        end
      after
        File.close(io)
      end
    else
      _ -> nil
    end
  end
end
