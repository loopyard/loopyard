defmodule LyKernel.Store do
  @moduledoc """
  Bundles on disk, and the kernel's one state file.

      home/bundles/<hash>/manifest.json    what is in it, a SHA-256 per file
      home/bundles/<hash>/lib/<app>/ebin   the beams
      home/bundles/<hash>/consolidated     protocols consolidated for it
      home/state.etf                       %{good, previous, trial, refused, manifests}

  `<hash>` is the SHA-256 of the bundle as the server sent it, checked
  before anything is unpacked. The manifest's own SHA-256 is kept in the
  state file, so at every boot the files are checked against the manifest
  and the manifest against the state before a byte of it runs.
  """

  @empty %{good: nil, previous: nil, trial: nil, refused: %{}, manifests: %{}}

  def dir(hash), do: Path.join([LyKernel.home(), "bundles", hash])

  def state do
    case File.read(file()) do
      {:ok, bin} -> Map.merge(@empty, :erlang.binary_to_term(bin, [:safe]))
      _ -> @empty
    end
  end

  def put_state(state) do
    File.mkdir_p!(LyKernel.home())
    File.write!(file() <> ".part", :erlang.term_to_binary(state))
    File.rename!(file() <> ".part", file())
    state
  end

  @doc """
  Unpack a bundle the server sent: `{:ok, manifest_hash}` or `{:error, text}`.
  Nothing is left in `bundles/` unless every file matched.
  """
  def install(hash, tar) do
    with :ok <- same(sha(tar), hash, "the bundle"),
         {:ok, files} <- :erl_tar.extract({:binary, tar}, [:memory, :compressed]),
         files = Map.new(files, fn {name, bin} -> {List.to_string(name), bin} end),
         {:ok, mbin} <- Map.fetch(files, "manifest.json") |> or_error("no manifest"),
         {:ok, manifest} <- JSON.decode(mbin),
         :ok <- check_files(manifest, &Map.fetch(files, &1)),
         [] <- Map.keys(files) -- ["manifest.json" | Map.keys(manifest["files"])] do
      part = dir(hash) <> ".part"
      File.rm_rf!(part)

      for {name, bin} <- files do
        if String.contains?(name, ".."), do: raise("unsafe path #{name}")
        path = Path.join(part, name)
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, bin)
      end

      File.rm_rf!(dir(hash))
      File.rename!(part, dir(hash))
      {:ok, sha(mbin)}
    else
      [_ | _] = extra -> {:error, "files not in the manifest: #{inspect(extra)}"}
      error -> error
    end
  end

  @doc "Check a bundle on disk before it runs: `{:ok, manifest}` or `{:error, text}`."
  def verify(hash, manifest_hash) do
    with {:ok, mbin} <- File.read(Path.join(dir(hash), "manifest.json")) |> or_error("gone"),
         :ok <- same(sha(mbin), manifest_hash, "the manifest"),
         {:ok, manifest} <- JSON.decode(mbin),
         :ok <- check_files(manifest, &File.read(Path.join(dir(hash), &1))) do
      {:ok, manifest}
    end
  end

  @doc "Keep only `hashes` on disk (N = 2: good and previous)."
  def keep(hashes) do
    for path <- Path.wildcard(Path.join([LyKernel.home(), "bundles", "*"])),
        Path.basename(path) not in hashes,
        do: File.rm_rf!(path)

    :ok
  end

  defp check_files(manifest, read) do
    Enum.find_value(manifest["files"], :ok, fn {name, want} ->
      case read.(name) do
        {:ok, bin} -> if sha(bin) != want, do: {:error, "#{name} does not match its manifest"}
        _ -> {:error, "#{name} is missing"}
      end
    end)
  end

  defp same(a, a, _what), do: :ok
  defp same(_, _, what), do: {:error, "#{what} does not match its hash"}
  defp or_error({:ok, v}, _), do: {:ok, v}
  defp or_error(_, text), do: {:error, text}

  def sha(bin), do: :crypto.hash(:sha256, bin) |> Base.encode16(case: :lower)
  defp file, do: Path.join(LyKernel.home(), "state.etf")
end
