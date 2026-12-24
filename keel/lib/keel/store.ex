defmodule Keel.Store do
  @moduledoc """
  The layers on disk, and the boot layer's one ledger, in a folder the host
  chooses (`store`):

      state.json                  good, previous, older, trial, refused...
      starts                      a stack, and how often in a row it was
                                  started without lasting (`Keel.Stack`)
      bundles/<hash>/manifest.json   what is in it, a SHA-256 per file
      bundles/<hash>/lib/<app>/ebin  the beams
      bundles/<hash>/consolidated    the protocols consolidated for it
      downloads/<hash>               a layer being fetched
      snapshot/                      files kept from before a migration
                                     (`Keel.State`)

  `<hash>` is the SHA-256 of the layer as the mothership sent it, checked
  before anything is unpacked. The manifest's own SHA-256 is kept in the
  ledger, so every time a layer is run its files are checked against the
  manifest, and the manifest against the ledger, before a byte of it
  loads. That finds a damaged file or one changed by anyone but this
  folder's owner; it is no defence against the owner's own programs, which
  could rewrite the ledger too.

  The folder is the owner's alone: it is made 0700, and a store that is a
  link, or that someone else owns or may write to, is not used. Files are
  written owner-only beside their place and renamed into it, so each is
  always whole. The ledger is JSON: what it names is read with no atoms.

  ## The ledger

    * `stacks`: a stack's hash to `%{"name", "layers"}`, lowest first
    * `good`: the stack that last proved good, run at start
    * `previous`, `older`: the two before it, run if `good` cannot be
    * `trial`: `%{"stack", "from", "state", "build"}` while a stack is on
      trial. Found at start, the VM died in the trial: that stack is
      refused and the node goes back to `from`
    * `undo`: `%{"stack", "from", "state", "build", "done"}` while the
      stack shipped with a program ran a migration and has not been called
      good yet (`Keel.Stack`, "The program's own stack")
    * `refused`: a stack's hash to the reason it failed here. Never
      fetched or run again until the mothership says retry
    * `manifests`: a layer's hash to the SHA-256 of its manifest
    * `state`: each kind of state's format version (`Keel.State`)

  ## What a layer may hold

  Checked before it is unpacked (`install/3`) and again before it runs
  (`verify/3`): a gzipped tar of plain files only, at most
  #{10_000} of them and #{div(256 * 1024 * 1024, 1024 * 1024)} MB unpacked, named
  `manifest.json`, `lib/<app>/{ebin,priv}/...` or `consolidated/<Module>.beam`,
  relative, with no `..`; a manifest that lists exactly those files with
  their hashes, apps named as OTP names them, the apps it starts among
  them and an entry module that is one of its own. Which modules it may
  load at all is `Keel.Loader`'s rule.
  """

  import Bitwise

  @empty %{
    "good" => nil,
    "previous" => nil,
    "older" => nil,
    "trial" => nil,
    "undo" => nil,
    "refused" => %{},
    "stacks" => %{},
    "manifests" => %{},
    "state" => %{}
  }

  # At most this many refusals are remembered.
  @refusals 32
  @max_files 10_000
  @max_unpacked 256 * 1024 * 1024
  @max_manifest 4 * 1024 * 1024

  @doc """
  Whether `store` may be used: `:ok`, or `{:error, text}` when it is a
  link, or someone else's, or others may write to it. Made, owner-only,
  when it is not there.
  """
  def usable(store) do
    case File.lstat(store) do
      {:error, :enoent} ->
        mkdir_private!(store)
        usable(store)

      {:ok, %File.Stat{type: :directory, uid: uid, mode: mode}} ->
        cond do
          uid != own_uid(store) -> {:error, "#{store} belongs to someone else"}
          (mode &&& 0o022) != 0 -> {:error, "others may write to #{store}"}
          true -> :ok
        end

      {:ok, _} ->
        {:error, "#{store} is not a folder"}

      {:error, reason} ->
        {:error, "#{store} cannot be read (#{reason})"}
    end
  end

  # Who this VM runs as: the owner of a file it has just made in the
  # store (which it made, or which is checked to be its own by this).
  defp own_uid(store) do
    case :persistent_term.get({__MODULE__, :uid}, nil) do
      nil ->
        probe = Path.join(store, ".uid-#{System.unique_integer([:positive])}")

        uid =
          with {:ok, io} <- File.open(probe, [:write, :exclusive, :raw]),
               :ok <- File.close(io),
               {:ok, %File.Stat{uid: uid}} <- File.lstat(probe) do
            File.rm(probe)
            uid
          else
            _ -> -1
          end

        if uid >= 0, do: :persistent_term.put({__MODULE__, :uid}, uid)
        uid

      uid ->
        uid
    end
  end

  @doc "An empty ledger."
  def none, do: @empty

  @doc "The ledger as kept, or an empty one."
  def state(store) do
    with {:ok, %File.Stat{type: :regular}} <- File.lstat(file(store)),
         {:ok, text} <- File.read(file(store)),
         {:ok, %{} = kept} <- JSON.decode(text) do
      Map.merge(@empty, Map.take(kept, Map.keys(@empty)))
    else
      _ -> @empty
    end
  end

  @doc "Keep the ledger `state`, whole or not at all. Returns it."
  def put_state(store, state) do
    refused = state["refused"] |> Enum.take(-@refusals) |> Map.new()
    state = %{state | "refused" => refused}
    write_private!(file(store), JSON.encode!(state))
    state
  end

  @doc "Remember that `hash` failed here, and why."
  def refuse(state, hash, why), do: %{state | "refused" => Map.put(state["refused"], hash, why)}

  @doc "The stack last started, and how often in a row without lasting: `{hash, n}`, or nil."
  def started(store) do
    with {:ok, text} <- read_plain(Path.join(store, "starts")),
         [hash, n] <- String.split(text),
         true <- Keel.hash?(hash),
         {n, ""} when n > 0 <- Integer.parse(n) do
      {hash, n}
    else
      _ -> nil
    end
  end

  @doc "Keep that, or with nil forget it. Not kept, nothing is counted: never a reason not to run."
  def started(store, {hash, n}) do
    write_private!(Path.join(store, "starts"), "#{hash} #{n}")
    :ok
  rescue
    _ -> :ok
  end

  def started(store, nil) do
    File.rm(Path.join(store, "starts"))
    :ok
  end

  @doc "The folder a bundle is unpacked in."
  def dir(store, hash), do: Path.join([store, "bundles", hash])

  @doc "Where a bundle is fetched to."
  def download(store, hash), do: Path.join([store, "downloads", hash])

  @doc """
  Unpack the bundle in `file`, whose SHA-256 must be `hash`:
  `{:ok, manifest_hash}`, or `{:error, :hash_mismatch | :bad_bundle,
  text}`. Nothing is left in `bundles/` unless the whole matched its hash
  and every file its manifest. Unpacked to a folder of its own and renamed
  into place, so two at once (a kernel and a one-shot command, both
  taking the bundle they were shipped with) never meet half-way.
  """
  def install(store, hash, file) do
    with :ok <- same(sha_file(file), hash),
         {:ok, files} <- extract(file),
         {:ok, mbin} <- Map.fetch(files, "manifest.json") |> or_bad("it has no manifest"),
         {:ok, manifest} <- manifest(mbin),
         :ok <- check_files(manifest, &Map.fetch(files, &1)),
         [] <- Map.keys(files) -- ["manifest.json" | Map.keys(manifest["files"])] do
      mkdir_private!(Path.join(store, "bundles"))
      part = dir(store, hash) <> ".part-#{System.unique_integer([:positive])}"
      mkdir_private!(part)

      for {name, bin} <- files do
        path = Path.join(part, name)
        mkdir_private!(Path.dirname(path))
        {:ok, io} = File.open(path, [:write, :exclusive, :binary, :raw])
        :ok = File.chmod(path, 0o600)
        :ok = IO.binwrite(io, bin)
        :ok = File.close(io)
      end

      mhash = sha(mbin)

      with {:error, _} <- File.rename(part, dir(store, hash)) do
        # One is there already: another start put the same one there
        # first (kept), or one from before that no longer checks (replaced).
        case verify(store, hash, mhash) do
          {:ok, _} ->
            File.rm_rf!(part)

          _ ->
            File.rm_rf!(dir(store, hash))
            File.rename!(part, dir(store, hash))
        end
      end

      {:ok, mhash}
    else
      [_ | _] = extra ->
        {:error, :bad_bundle, "files not in its manifest: #{inspect(Enum.take(extra, 3))}"}

      {:error, _, _} = error ->
        error

      _ ->
        {:error, :bad_bundle, "it could not be read"}
    end
  end

  @doc """
  Take a layer the program was shipped with (`file`, part of the program,
  so trusted as the boot layer is) into the store, once:
  `{:ok, hash, manifest_hash}` or `{:error, text}`. Already there and
  whole, it is not unpacked again.
  """
  def seed(store, file) do
    with hash when is_binary(hash) <- sha_file(file) || {:error, "it is not there"},
         {:ok, mhash} <- seeded(store, hash, file) do
      {:ok, hash, mhash}
    else
      {:error, _kind, text} -> {:error, text}
      {:error, text} -> {:error, text}
    end
  end

  defp seeded(store, hash, file) do
    with {:ok, mbin} <- read_plain(Path.join(dir(store, hash), "manifest.json")),
         mhash = sha(mbin),
         {:ok, _} <- verify(store, hash, mhash) do
      {:ok, mhash}
    else
      _ -> install(store, hash, file)
    end
  end

  # Plain files only, named as a bundle names them, bounded in number and
  # in size unpacked. The sizes are read from the headers first, without
  # holding anything, so a small file that unpacks to a huge one is
  # turned away before it is unpacked.
  defp extract(file) do
    with {:ok, table} <- :erl_tar.table(String.to_charlist(file), [:compressed, :verbose]),
         :ok <- bounded(table),
         {:ok, entries} <- :erl_tar.extract(String.to_charlist(file), [:memory, :compressed]),
         files = Map.new(entries, fn {name, bin} -> {List.to_string(name), bin} end),
         true <- map_size(files) == length(entries) || {:dup, :dup},
         [] <- Enum.reject(Map.keys(files), &safe?/1) do
      {:ok, files}
    else
      {:error, :bad_bundle, _} = error -> error
      {:dup, _} -> {:error, :bad_bundle, "it names a file twice"}
      [_ | _] = bad -> {:error, :bad_bundle, "unsafe paths: #{inspect(Enum.take(bad, 3))}"}
      _ -> {:error, :bad_bundle, "it is not a bundle"}
    end
  end

  defp bounded(table) do
    cond do
      length(table) > @max_files ->
        {:error, :bad_bundle, "it holds more than #{@max_files} files"}

      Enum.any?(table, fn entry -> elem(entry, 1) != :regular end) ->
        {:error, :bad_bundle, "it holds something other than plain files"}

      Enum.sum(Enum.map(table, &elem(&1, 2))) > @max_unpacked ->
        {:error, :bad_bundle, "it unpacks to more than #{div(@max_unpacked, 1_048_576)} MB"}

      true ->
        :ok
    end
  end

  @doc false
  def safe?(name) do
    String.valid?(name) and byte_size(name) <= 512 and Path.type(name) == :relative and
      ".." not in Path.split(name) and "." not in Path.split(name) and
      not String.contains?(name, ["\\", <<0>>, "//"]) and
      (name == "manifest.json" or
         Regex.match?(~r"\Alib/[a-z][a-z0-9_]{0,63}/(ebin|priv)/[^/]", name) or
         Regex.match?(~r"\Aconsolidated/[A-Za-z0-9_.]{1,200}\.beam\z", name))
  end

  @doc """
  A manifest, read and checked: `{:ok, manifest}` or `{:error,
  :bad_bundle, text}`.
  """
  def manifest(mbin) when byte_size(mbin) <= @max_manifest do
    with {:ok, %{"files" => files, "apps" => apps} = m} when is_map(files) and is_list(apps) <-
           JSON.decode(mbin),
         true <- map_size(files) <= @max_files,
         true <- Enum.all?(files, fn {name, sha} -> safe?(name) and Keel.hash?(sha) end),
         true <- length(apps) in 1..64 and Enum.all?(apps, &app_name?/1),
         start = m["start"] || [],
         true <- is_list(start) and Enum.all?(start, &(&1 in apps)),
         true <- is_nil(m["enter"]) or entry?(m["enter"]),
         true <- Enum.all?(Map.keys(files), &in_apps?(&1, apps)),
         runtime = m["runtime"] || [],
         true <- is_list(runtime) and length(runtime) <= 64 and Enum.all?(runtime, &app_name?/1),
         true <- is_nil(m["state"]) or Keel.State.declared?(m["state"]) do
      {:ok, m}
    else
      _ -> {:error, :bad_bundle, "its manifest is not one a bundle has"}
    end
  end

  def manifest(_), do: {:error, :bad_bundle, "its manifest is too large"}

  defp app_name?(name), do: is_binary(name) and name =~ ~r/\A[a-z][a-z0-9_]{0,63}\z/
  defp entry?(name), do: is_binary(name) and name =~ ~r/\AElixir\.[A-Z][A-Za-z0-9_.]{0,127}\z/

  defp in_apps?("lib/" <> rest, apps), do: hd(String.split(rest, "/")) in apps
  defp in_apps?(_name, _apps), do: true

  @doc """
  Check a bundle on disk before it runs: `{:ok, manifest}` or
  `{:error, text}`.
  """
  def verify(store, hash, manifest_hash) do
    dir = dir(store, hash)

    with {:ok, mbin} <- read_plain(Path.join(dir, "manifest.json")) |> or_text("it is gone"),
         :ok <- same(sha(mbin), manifest_hash) |> or_text("its manifest changed"),
         {:ok, manifest} <- manifest(mbin) |> or_text(),
         :ok <- check_files(manifest, &read_plain(Path.join(dir, &1))) |> or_text() do
      {:ok, manifest}
    end
  end

  # A file under a bundle's folder only when it is a plain file: never
  # read through a link put there since.
  defp read_plain(path) do
    case File.lstat(path) do
      {:ok, %File.Stat{type: :regular}} -> File.read(path)
      _ -> {:error, :not_plain}
    end
  end

  @doc """
  Remove every layer on disk but these, and every download but these and
  `fetching`. The caller says what may not go (`Keel.Stack`: what runs,
  what it would go back to, what waits). Half-unpacked folders go only
  when they are an hour old: another start may be unpacking one now.
  """
  def prune(store, layers, fetching \\ []) do
    for path <- Path.wildcard(Path.join([store, "bundles", "*"])),
        name = Path.basename(path),
        name not in layers,
        Keel.hash?(name) or old?(path),
        do: File.rm_rf!(path)

    for path <- Path.wildcard(Path.join([store, "downloads", "*"])),
        Path.basename(path) not in fetching,
        do: File.rm(path)

    :ok
  end

  defp old?(path) do
    case File.lstat(path, time: :posix) do
      {:ok, %File.Stat{mtime: at}} -> System.os_time(:second) - at > 3_600
      _ -> false
    end
  end

  @doc "Whether layer `hash` is here, unpacked and as its ledger entry says."
  def have?(store, hash, manifest_hash),
    do: is_binary(manifest_hash) and match?({:ok, _}, verify(store, hash, manifest_hash))

  defp check_files(%{"files" => files}, read) when is_map(files) do
    Enum.find_value(files, :ok, fn {name, want} ->
      case read.(name) do
        {:ok, bin} ->
          if sha(bin) != want, do: {:error, :bad_bundle, "#{name} does not match"}

        _ ->
          {:error, :bad_bundle, "#{name} is missing"}
      end
    end)
  end

  defp check_files(_, _), do: {:error, :bad_bundle, "its manifest lists no files"}

  defp same(a, a) when is_binary(a), do: :ok
  defp same(_, _), do: {:error, :hash_mismatch, "it does not match its hash"}

  defp or_bad({:ok, v}, _), do: {:ok, v}
  defp or_bad(_, text), do: {:error, :bad_bundle, text}

  defp or_text(result, text \\ nil)
  defp or_text({:ok, v}, _), do: {:ok, v}
  defp or_text(:ok, _), do: :ok
  defp or_text({:error, _, text}, nil), do: {:error, text}
  defp or_text(_, text), do: {:error, text}

  @doc """
  Write `bin` to `path`, owner-only from the first byte: beside it, then
  renamed into place, so the file is always whole. Its folder is made
  owner-only too.
  """
  def write_private!(path, bin) do
    mkdir_private!(Path.dirname(path))
    part = path <> ".part-#{System.unique_integer([:positive])}"
    {:ok, io} = File.open(part, [:write, :exclusive, :binary, :raw])
    :ok = File.chmod(part, 0o600)
    :ok = IO.binwrite(io, bin)
    :ok = File.close(io)
    File.rename!(part, path)
  end

  @doc """
  `write_private!/2` for a file that must never be replaced, such as a
  key: whole and owner-only, or `{:error, :eexist}` when one is there
  already (another process made it first; read that one).
  """
  def create_private(path, bin) do
    mkdir_private!(Path.dirname(path))
    part = path <> ".part-#{System.unique_integer([:positive])}"
    {:ok, io} = File.open(part, [:write, :exclusive, :binary, :raw])
    :ok = File.chmod(part, 0o600)
    :ok = IO.binwrite(io, bin)
    :ok = File.close(io)

    try do
      case :file.make_link(String.to_charlist(part), String.to_charlist(path)) do
        :ok -> :ok
        {:error, :eexist} -> {:error, :eexist}
      end
    after
      File.rm(part)
    end
  end

  @doc "Make `dir` (and what leads to it), and leave it the owner's alone."
  def mkdir_private!(dir) do
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
  end

  @doc "SHA-256 in lowercase hex."
  def sha(bin), do: :crypto.hash(:sha256, bin) |> Base.encode16(case: :lower)

  @doc "SHA-256 of a file in lowercase hex, read a part at a time; nil if it cannot be read."
  def sha_file(file) do
    file
    |> File.stream!(262_144)
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  rescue
    _ -> nil
  end

  defp file(store), do: Path.join(store, "state.json")
end
