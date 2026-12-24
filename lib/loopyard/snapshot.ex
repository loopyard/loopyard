defmodule Loopyard.Snapshot do
  @moduledoc """
  A copy of the home's files a deploy's migrate steps touch, taken before
  they run and restored when the new code does not prove itself
  (`Loopyard.Format`).

  One at a time, in `<home>/snapshot`:

      snapshot.json    its state, the formats, the build that made it,
                       the patterns and the files
      files/…          the files as they were
      after/…          what the newer code had in their place, when it was
                       restored: kept, never thrown away with the restore

  Its state is `migrating` (the steps are running), `trying` (they ran; the
  new code has not proven itself), `good`, or `restored`. It is written
  last, once every copy is whole, so a crash leaves either no snapshot or a
  usable one; restoring can be done again from the start.

  Symlinks are not followed, and a snapshot is at most 2 GB.
  """

  @most 2_000_000_000

  def dir(home), do: Path.join(home, "snapshot")
  defp file(home), do: Path.join(dir(home), "snapshot.json")

  @doc "What the home's snapshot says of itself, or nil."
  def read(home) do
    with {:ok, text} <- File.read(file(home)),
         {:ok, %{"state" => _, "files" => _} = map} <- Jason.decode(text),
         do: map,
         else: (_ -> nil)
  end

  @doc "How many bytes the files matching `patterns` are."
  def size(home, patterns) do
    home |> files(patterns) |> Enum.map(&File.lstat!(Path.join(home, &1)).size) |> Enum.sum()
  end

  @doc """
  Copy the files matching `patterns` (relative to the home; a folder stands
  for all in it) and record `facts`. `:ok` or `{:error, text}`.
  """
  def take(home, patterns, facts, most \\ @most) do
    files = files(home, patterns)
    size = size(home, patterns)
    part = dir(home) <> ".part"

    if size > most do
      {:error, "the files it changes are #{div(size, 1_000_000)} MB, too many to keep a copy of."}
    else
      File.rm_rf!(part)
      File.mkdir_p!(part)
      File.chmod!(part, 0o700)
      for f <- files, do: copy!(Path.join(home, f), Path.join([part, "files", f]))

      write!(
        Path.join(part, "snapshot.json"),
        Map.merge(facts, %{
          "state" => "migrating",
          "at" => System.os_time(:second),
          "patterns" => patterns,
          "files" => files
        })
      )

      File.rm_rf!(dir(home))
      File.rename!(part, dir(home))
      :ok
    end
  rescue
    error in [File.Error, File.CopyError, File.RenameError] ->
      {:error, "a copy of the files it changes could not be kept: #{Exception.message(error)}"}
  end

  @doc "Say what became of it."
  def mark(home, state) do
    with %{} = map <- read(home),
         do:
           write!(
             file(home),
             Map.merge(map, %{"state" => state, "marked" => System.os_time(:second)})
           )

    :ok
  end

  @doc """
  Put the files back as they were. What is in their place by now, and
  files that were not there before, are moved to `after/`.
  """
  def restore(home) do
    case read(home) do
      nil ->
        {:error, "there is no snapshot to restore."}

      %{"patterns" => patterns, "files" => files} ->
        for f <- Enum.uniq(files(home, patterns) ++ files) do
          now = Path.join(home, f)
          was = Path.join([dir(home), "files", f])

          unless same?(now, was) do
            aside = Path.join([dir(home), "after", f])
            if File.regular?(now) and not File.exists?(aside), do: copy!(now, aside)
            if f in files, do: put!(was, now), else: File.rm(now)
          end
        end

        mark(home, "restored")
    end
  rescue
    error in [File.Error, File.CopyError, File.RenameError] ->
      {:error, "the snapshot could not be restored: #{Exception.message(error)}"}
  end

  # --- files ---

  defp files(home, patterns) do
    patterns
    |> Enum.flat_map(&Path.wildcard(Path.join(home, &1), match_dot: true))
    |> Enum.flat_map(&regular/1)
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.map(&Path.relative_to(&1, home))
  end

  defp regular(path) do
    case File.lstat(path) do
      {:ok, %{type: :regular}} ->
        [path]

      {:ok, %{type: :directory}} ->
        path |> File.ls!() |> Enum.flat_map(&regular(Path.join(path, &1)))

      _ ->
        []
    end
  end

  defp copy!(from, to) do
    File.mkdir_p!(Path.dirname(to))
    File.cp!(from, to)
  end

  # Beside it and moved over it, with the mode it had.
  defp put!(from, to) do
    temp = to <> ".restoring"
    copy!(from, temp)
    File.rename!(temp, to)
  end

  defp same?(a, b) do
    with {:ok, %{size: size, type: :regular}} <- File.lstat(a),
         {:ok, %{size: ^size}} <- File.lstat(b) do
      Keel.Transfer.sha_file(a) == Keel.Transfer.sha_file(b)
    else
      _ -> false
    end
  end

  defp write!(path, map) do
    temp = path <> ".new"
    File.write!(temp, Jason.encode_to_iodata!(map, pretty: true))
    File.chmod!(temp, 0o600)
    File.rename!(temp, path)
  end
end
