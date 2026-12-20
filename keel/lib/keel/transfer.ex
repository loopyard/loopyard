defmodule Keel.Transfer do
  @moduledoc """
  Moving a file a part at a time over a link, and the hash that checks it:
  one implementation for whoever takes a large file this way (a bundle by
  `Keel.Node`, or a host's own program).

  The taker asks for the next part only when it has the last, so it never
  holds more than one in flight, and appends each to a file kept only for
  this. A take cut off by a dropped link goes on from the last whole part
  the next time, when the caller says the file there is for the same
  bytes (`resume: true`).

  The file is written only by this process, and never through a link: a
  part file is taken up again only when it is a plain file whose owner is
  its folder's, no one else may read or write, a whole number of parts
  long, and the very file that was looked at once it is open. Anything
  else is removed and made anew, exclusively, owner-only from the first
  byte.

      iex> dir = Path.join(System.tmp_dir!(), "keel-doc-#{System.unique_integer([:positive])}")
      iex> File.mkdir_p!(dir)
      iex> source = Path.join(dir, "source")
      iex> File.write!(source, :binary.copy("x", 300_000))
      iex> ask = fn n -> Keel.Transfer.part(source, 300_000, n) end
      iex> Keel.Transfer.take(ask, 300_000, Path.join(dir, "taken"))
      :ok
      iex> Keel.Transfer.sha_file(Path.join(dir, "taken")) == Keel.Transfer.sha_file(source)
      true
  """

  import Bitwise

  @part 262_144

  @doc "The size of one part: 256 KB."
  def part_bytes, do: @part

  @doc "How many parts `size` bytes are."
  def parts(size), do: div(size + @part - 1, @part)

  @doc """
  Part `n` of the `size` bytes of `path`, read from the file at its place:
  `{:ok, bytes}`, or `{:error, :no_such_part}`.
  """
  def part(path, size, n) when is_integer(n) and n >= 0 and is_integer(size) do
    with true <- n * @part < size,
         {:ok, io} <- File.open(path, [:read, :binary, :raw]) do
      try do
        case :file.pread(io, n * @part, @part) do
          {:ok, bytes} -> {:ok, bytes}
          _ -> {:error, :no_such_part}
        end
      after
        File.close(io)
      end
    else
      _ -> {:error, :no_such_part}
    end
  end

  def part(_path, _size, _n), do: {:error, :no_such_part}

  @doc """
  Take `size` bytes into `file` with `ask` (`n -> {:ok, bytes} | {:error,
  :gone} | {:error, reason}`), one part at a time. Options: `resume:`
  (default false) whether a part file already at `file` is for these same
  bytes and may be gone on from; `told:` called with `{have, of}` parts
  once at the start and after each part.

  `:ok` with every part on disk (the caller checks the hash), or
  `{:error, :cut, text}` (the link went: whole parts are kept),
  `{:error, :gone, text}` (the other end no longer has it) or
  `{:error, :bad, text}` (what came is not what was asked for).
  """
  def take(ask, size, file, opts \\ []) do
    told = Keyword.get(opts, :told, fn _ -> :ok end)
    of = parts(size)

    with {:ok, io, at} <- open(file, size, Keyword.get(opts, :resume, false)) do
      try do
        have = div(at, @part)
        told.({have, of})
        pull(io, ask, have, of, size, told)
      after
        File.close(io)
      end
    end
  end

  defp pull(_io, _ask, of, of, _size, _told), do: :ok

  defp pull(io, ask, n, of, size, told) do
    want = if n == of - 1, do: size - n * @part, else: @part

    case ask.(n) do
      {:ok, bytes} when is_binary(bytes) and byte_size(bytes) == want ->
        case :file.write(io, bytes) do
          :ok ->
            told.({n + 1, of})
            pull(io, ask, n + 1, of, size, told)

          {:error, reason} ->
            {:error, :cut, "could not write part #{n + 1} of #{of} (#{inspect(reason)})"}
        end

      {:ok, _other} ->
        {:error, :bad, "part #{n + 1} of #{of} was not the size it should be"}

      {:error, :gone} ->
        {:error, :gone, "the other end no longer has it"}

      {:error, reason} ->
        {:error, :cut, "part #{n + 1} of #{of} did not come (#{inspect(reason, limit: 4)})"}
    end
  end

  # The part file to write to, and where it is up to.
  defp open(file, size, resume?) do
    case resume? && resumable(file, size) do
      {:ok, %File.Stat{inode: inode, size: at}} ->
        with {:ok, io} <- File.open(file, [:append, :binary, :raw]) do
          case :file.read_file_info(io) do
            {:ok, info} ->
              case File.Stat.from_record(info) do
                %File.Stat{type: :regular, inode: ^inode, size: ^at} ->
                  {:ok, io, at}

                _ ->
                  File.close(io)
                  fresh(file)
              end

            _ ->
              File.close(io)
              fresh(file)
          end
        else
          _ -> fresh(file)
        end

      _ ->
        fresh(file)
    end
  end

  defp resumable(file, size) do
    with {:ok, %File.Stat{type: :regular, size: at, mode: mode, uid: uid} = stat} <-
           File.lstat(file),
         {:ok, %File.Stat{type: :directory, uid: ^uid}} <- File.lstat(Path.dirname(file)),
         0 <- mode &&& 0o077,
         0 <- rem(at, @part),
         true <- at < size do
      {:ok, stat}
    else
      _ -> :fresh
    end
  end

  defp fresh(file) do
    File.rm(file)

    with {:ok, io} <- File.open(file, [:write, :exclusive, :binary, :raw]),
         :ok <- File.chmod(file, 0o600) do
      {:ok, io, 0}
    else
      {:error, reason} -> {:error, :cut, "could not write #{file} (#{inspect(reason)})"}
    end
  end

  @doc "SHA-256 in lowercase hex."
  def sha(bin), do: :crypto.hash(:sha256, bin) |> Base.encode16(case: :lower)

  @doc "SHA-256 of a file in lowercase hex, read a part at a time; nil if it cannot be read."
  def sha_file(file) do
    file
    |> File.stream!(@part)
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
    |> Base.encode16(case: :lower)
  rescue
    _ -> nil
  end
end
