defmodule LoopyardKernel.Store do
  @moduledoc """
  The bundles on disk, and the kernel's one state file, under
  `LoopyardKernel.path/1`:

      kernel/state.json                  good, previous, trial, refused, manifests
      kernel/bundles/<hash>/manifest.json   what is in it, a SHA-256 per file
      kernel/bundles/<hash>/lib/<app>/ebin  the beams
      kernel/bundles/<hash>/consolidated    the protocols consolidated for it
      kernel/downloads/<hash>               a bundle being fetched

  `<hash>` is the SHA-256 of the bundle as the server sent it, checked
  before anything is unpacked. The manifest's own SHA-256 is kept in the
  state file, so at every start the files are checked against the
  manifest, and the manifest against the state, before a byte of it runs.

  Everything is written beside its place and renamed into it, so a file
  is always whole, and the folders are the owner's alone (0700, files
  0600). The state is JSON, not ETF: what it names is read with no atoms.

  ## The state

    * `good`: the bundle that last reached the server, run at start
    * `previous`: the one before it, run if `good` cannot be
    * `trial`: `%{"hash", "from"}` while a bundle is on trial. Found at
      start, the VM died in the trial: the bundle is refused and the
      machine goes back to `from` (`boot/0`)
    * `refused`: hash to the reason it failed here. Never fetched or run
      again until the server says `retry`
    * `manifests`: hash to the SHA-256 of its manifest
  """

  @empty %{
    "good" => nil,
    "previous" => nil,
    "trial" => nil,
    "refused" => %{},
    "manifests" => %{}
  }

  # At most this many refusals are remembered.
  @refusals 32

  @doc "The state as kept, or an empty one."
  def state do
    with {:ok, text} <- File.read(file()),
         {:ok, %{} = kept} <- JSON.decode(text) do
      Map.merge(@empty, Map.take(kept, Map.keys(@empty)))
    else
      _ -> @empty
    end
  end

  @doc "Keep `state`, whole or not at all. Returns it."
  def put_state(state) do
    refused = state["refused"] |> Enum.take(-@refusals) |> Map.new()
    state = %{state | "refused" => refused}
    write_private!(file(), JSON.encode!(state))
    state
  end

  @doc """
  The state at start: a trial left over means the VM stopped during it,
  so that bundle is refused and the machine goes back to the one it came
  from. `{state, report}`, the report nil or `{:rolled_back, from, why}`.
  """
  def boot do
    case state() do
      %{"trial" => %{"hash" => hash}} = st ->
        why = "the machine stopped while it was on trial"
        st = %{st | "trial" => nil} |> refuse(hash, why) |> put_state()
        {st, {:rolled_back, hash, why}}

      st ->
        {st, nil}
    end
  end

  @doc "Remember that `hash` failed here, and why."
  def refuse(state, hash, why), do: %{state | "refused" => Map.put(state["refused"], hash, why)}

  @doc "The folder a bundle is unpacked in."
  def dir(hash), do: LoopyardKernel.path(["bundles", hash])

  @doc "Where a bundle is fetched to."
  def download(hash), do: LoopyardKernel.path(["downloads", hash])

  @doc """
  Unpack the bundle fetched to `file`: `{:ok, manifest_hash}`, or
  `{:error, :hash_mismatch | :bad_bundle, text}`. Nothing is left in
  `bundles/` unless the whole matched its hash and every file its manifest.
  """
  def install(hash, file) do
    with :ok <- same(sha_file(file), hash),
         {:ok, files} <- extract(file),
         {:ok, mbin} <- Map.fetch(files, "manifest.json") |> or_bad("it has no manifest"),
         {:ok, %{"files" => listed} = manifest} when is_map(listed) <-
           JSON.decode(mbin) |> or_bad("its manifest is not JSON"),
         :ok <- check_files(manifest, &Map.fetch(files, &1)),
         [] <- Map.keys(files) -- ["manifest.json" | Map.keys(listed)] do
      part = dir(hash) <> ".part"
      File.rm_rf!(part)
      mkdir_private!(part)

      for {name, bin} <- files do
        path = Path.join(part, name)
        mkdir_private!(Path.dirname(path))
        File.write!(path, bin)
        File.chmod!(path, 0o600)
      end

      File.rm_rf!(dir(hash))
      File.rename!(part, dir(hash))
      {:ok, sha(mbin)}
    else
      [_ | _] = extra ->
        {:error, :bad_bundle, "files not in its manifest: #{inspect(Enum.take(extra, 3))}"}

      {:error, _, _} = error ->
        error

      _ ->
        {:error, :bad_bundle, "it could not be read"}
    end
  end

  # Only plain files under the bundle's folder: no absolute path, no `..`,
  # no links.
  defp extract(file) do
    with {:ok, entries} <- :erl_tar.extract(String.to_charlist(file), [:memory, :compressed]),
         files = Map.new(entries, fn {name, bin} -> {List.to_string(name), bin} end),
         [] <- Enum.reject(Map.keys(files), &safe?/1) do
      {:ok, files}
    else
      [_ | _] = bad -> {:error, :bad_bundle, "unsafe paths: #{inspect(Enum.take(bad, 3))}"}
      _ -> {:error, :bad_bundle, "it is not a bundle"}
    end
  end

  defp safe?(name) do
    String.valid?(name) and Path.type(name) == :relative and
      ".." not in Path.split(name) and
      (name == "manifest.json" or String.starts_with?(name, ["lib/", "consolidated/"]))
  end

  @doc "Check a bundle on disk before it runs: `{:ok, manifest}` or `{:error, text}`."
  def verify(hash, manifest_hash) do
    with {:ok, mbin} <- File.read(Path.join(dir(hash), "manifest.json")) |> or_text("it is gone"),
         :ok <- same(sha(mbin), manifest_hash) |> or_text("its manifest changed on disk"),
         {:ok, manifest} <- JSON.decode(mbin) |> or_text("its manifest is not JSON"),
         :ok <- check_files(manifest, &File.read(Path.join(dir(hash), &1))) |> or_text() do
      {:ok, manifest}
    end
  end

  @doc "Keep only these bundles on disk (good and previous), and no stale download."
  def keep(hashes) do
    for path <- Path.wildcard(LoopyardKernel.path(["bundles", "*"])),
        Path.basename(path) not in hashes,
        do: File.rm_rf!(path)

    :ok
  end

  defp check_files(%{"files" => files}, read) when is_map(files) do
    Enum.find_value(files, :ok, fn {name, want} ->
      case read.(name) do
        {:ok, bin} -> if sha(bin) != want, do: {:error, :bad_bundle, "#{name} does not match"}
        _ -> {:error, :bad_bundle, "#{name} is missing"}
      end
    end)
  end

  defp check_files(_, _), do: {:error, :bad_bundle, "its manifest lists no files"}

  defp same(a, a), do: :ok
  defp same(_, _), do: {:error, :hash_mismatch, "it does not match its hash"}

  defp or_bad({:ok, v}, _), do: {:ok, v}
  defp or_bad(_, text), do: {:error, :bad_bundle, text}

  defp or_text(result, text \\ nil)
  defp or_text({:ok, v}, _), do: {:ok, v}
  defp or_text(:ok, _), do: :ok
  defp or_text({:error, _, text}, nil), do: {:error, text}
  defp or_text(_, text), do: {:error, text}

  @doc "SHA-256 in lowercase hex."
  def sha(bin), do: :crypto.hash(:sha256, bin) |> Base.encode16(case: :lower)

  @doc "SHA-256 of a file, read in pieces."
  def sha_file(file) do
    file
    |> File.stream!(65_536)
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  rescue
    _ -> nil
  end

  @doc """
  Write `bin` to `path`, owner-only from the first byte: beside it, then
  renamed into place, so the file is always whole. Its folder is made
  owner-only too.
  """
  def write_private!(path, bin) do
    mkdir_private!(Path.dirname(path))
    part = path <> ".part"
    File.write!(part, "")
    File.chmod!(part, 0o600)
    File.write!(part, bin)
    File.rename!(part, path)
  end

  @doc "Make `dir` (and what leads to it), and leave it the owner's alone."
  def mkdir_private!(dir) do
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
  end

  defp file, do: LoopyardKernel.path("state.json")
end
