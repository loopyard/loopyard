defmodule LoopyardRunner.Pack.Receiver do
  @moduledoc """
  A pack written into a folder (`LoopyardRunner.Pack.Format`).

  The list of what the folder is to hold comes first. The folder is made
  to agree with it: what is not on the list goes, and so does a file whose
  bytes are not the listed ones, whatever happened to it since it was
  written; folders and links are made. What is left is what this machine
  has, which is answered, and the rest is what comes.

  Nothing is remembered between one try and the next but the folder itself,
  and every file in it is read again and hashed before it is counted as
  had. A runner that was killed, a disk that lost its last writes and
  a file someone changed all come to the same: that file is sent again. The
  beginning of a file of 8 MB or more is kept as well, if it is still
  how that file begins; smaller ones come again whole.

  When all of it is here, each thing on the list is looked at where it lies
  and there may be nothing else. What the folder then is, in one hash
  (`seal/2`), is looked at once more before it is put in place.
  """

  alias LoopyardRunner.Pack.{Away, Format}

  @chunk 262_144
  @part 8_388_608
  @tick_ms 300

  @doc """
  Read the pack `input` gives (`{:ok, bytes}`, `:eof` or `{:error, _}`)
  into the folder `temp`, telling `say` where it has got to. Answers
  `%{files:, bytes:, sha:, left:, seal:}` once `temp` is what was listed.
  Throws `{:stop, text}`, `{:full, text}` when the disk is, or
  `{:cut, why}` when the stream ended early. `seeds` are folders here that
  may hold the same files already (`LoopyardRunner.Pack.Source.seeds/1`).
  """
  def take(driver, temp, input, say, max, seeds \\ []) do
    z = :zlib.open()
    # Bytes after the compressed stream's end are an error, not a second stream.
    :ok = :zlib.inflateInit(z, 15, :error)

    s = %{
      driver: driver,
      temp: temp,
      input: input,
      z: z,
      more?: false,
      buf: "",
      used: "",
      say: say,
      seeds: seeds,
      files: 0,
      bytes: 0,
      at: now()
    }

    try do
      {list, sum, s} = s |> magic() |> list(max)
      {lacking, s} = agree(s, list)

      s = Enum.reduce(lacking, s, &file/2)

      case next(s) do
        {:finish, s} -> ended(s)
        _ -> unreadable()
      end

      say.(%{"at" => "checking", "files" => s.files, "bytes" => s.bytes})
      Map.put(sum, :seal, whole!(driver, temp, list))
    after
      :zlib.close(z)
    end
  end

  # --- reading ---

  defp next(s) do
    case Format.next(s.buf) do
      :more -> s |> more() |> next()
      :bad -> unreadable()
      {{:stop, text}, _rest} -> throw({:stop, text})
      {entry, rest} -> {entry, %{s | buf: rest, used: used(s.buf, rest)}}
    end
  end

  # What the entry itself was, for the list's hash.
  defp used(buf, rest), do: binary_part(buf, 0, byte_size(buf) - byte_size(rest))

  defp more(%{more?: true} = s), do: inflated(s, [])

  defp more(s) do
    case s.input.() do
      {:ok, bytes} -> inflated(s, bytes)
      :eof -> throw({:cut, :eof})
      {:error, why} -> throw({:cut, why})
    end
  end

  # zlib says what is no deflate stream by raising.
  defp inflated(s, bytes) do
    {how, out} =
      try do
        :zlib.safeInflate(s.z, bytes)
      rescue
        ErlangError -> unreadable()
      end

    %{s | more?: how == :continue, buf: s.buf <> IO.iodata_to_binary(out)}
  end

  defp unreadable,
    do: throw({:stop, "What arrived is not what was sent: it could not be read."})

  # Its end is the compressed stream's own end, and nothing short of it.
  defp ended(%{buf: <<_, _::binary>>}), do: unreadable()
  defp ended(%{more?: true} = s), do: s |> more() |> ended()

  defp ended(s) do
    case s.input.() do
      {:ok, bytes} ->
        s |> inflated(bytes) |> ended()

      :eof ->
        try do
          :zlib.inflateEnd(s.z)
        rescue
          ErlangError -> throw({:cut, :eof})
        end

      {:error, why} ->
        throw({:cut, why})
    end
  end

  # --- the list ---

  # The first bytes say it is a pack.
  defp magic(s) do
    magic = Format.magic()
    n = byte_size(magic)

    case s.buf do
      <<^magic::binary-size(^n), rest::binary>> -> %{s | buf: rest}
      buf when byte_size(buf) < n -> s |> more() |> magic()
      _ -> throw({:stop, "What arrived is not a pack."})
    end
  end

  # All of the list, checked: the entries as they are to be on this disk,
  # and what they add up to.
  defp list(s, max) do
    ctx = :crypto.hash_update(:crypto.hash_init(:sha256), Format.magic())
    list(s, ctx, %{list: [], left: [], files: 0, bytes: 0}, max)
  end

  defp list(s, ctx, l, max) do
    {entry, s} = next(s)

    case entry do
      {:listed, files, bytes, _sha} when files != l.files or bytes != l.bytes ->
        throw({:stop, "What arrived is not what was sent: the counts differ."})

      {:listed, files, bytes, sha} ->
        if sha != :crypto.hash_final(ctx), do: differs()
        left = Enum.reverse(l.left)
        {under(Enum.reverse(l.list)), %{files: files, bytes: bytes, sha: sha, left: left}, s}

      _ ->
        l = listed(entry, l)
        if max && l.bytes > max, do: throw({:stop, "More arrived than was said would."})
        list(s, :crypto.hash_update(ctx, s.used), l, max)
    end
  end

  defp listed({:dir, _, _, _} = dir, l), do: %{l | list: [dir | l.list]}

  defp listed({:file, _, _, _, size, _} = file, l),
    do: %{l | list: [file | l.list], files: l.files + 1, bytes: l.bytes + size}

  # Counted, as its sender counted it; one that points outside is not made.
  defp listed({:link, name, target, _} = link, l) do
    l = %{l | files: l.files + 1}

    if Format.inside?(name, target),
      do: %{l | list: [link | l.list]},
      else: %{l | left: [name <> " (a link to outside the folder)" | l.left]}
  end

  defp listed(_other, _l), do: unreadable()

  defp differs, do: throw({:stop, "What arrived is not what was sent: the hash differs."})

  # Every name stays inside and is there once, and what is above one is a
  # folder: never a link, which could lead outside. A folder its sender did
  # not name (a file packed by itself) is put on the list.
  defp under(list) do
    kinds =
      Enum.reduce(list, %{}, fn entry, kinds ->
        name = elem(entry, 1)
        if not Format.name?(name) or is_map_key(kinds, name), do: refused(name)
        Map.put(kinds, name, elem(entry, 0))
      end)

    {_, extra} =
      Enum.reduce(list, {kinds, []}, fn entry, {kinds, extra} ->
        name = elem(entry, 1)

        Enum.reduce(above(name), {kinds, extra}, fn dir, {kinds, extra} ->
          case kinds do
            %{^dir => :dir} -> {kinds, extra}
            %{^dir => _} -> refused(name)
            _ -> {Map.put(kinds, dir, :dir), [{:dir, dir, nil, nil} | extra]}
          end
        end)
      end)

    # A folder is made before what is in it.
    Enum.sort_by(extra, &elem(&1, 1)) ++ list
  end

  defp refused(name),
    do: throw({:stop, "The pack holds a name that may not be written: #{inspect(name)}."})

  # The folders above a name: `a`, `a/b` for `a/b/c`.
  defp above(name),
    do: name |> String.split("/") |> Enum.drop(-1) |> Enum.scan(&(&2 <> "/" <> &1))

  # --- what is here already ---

  # Makes the folder agree with the list and says what of it is here:
  # `{the files that are to come, s}`, each `{place, entry, begun}`.
  defp agree(s, list) do
    prune(s, "", Map.new(list, &{elem(&1, 1), &1}))

    for {:dir, name, _, _} <- list do
      path = Path.join(s.temp, name)
      with {:error, why} when why != :eexist <- File.mkdir(path), do: failed(why)
    end

    for {:link, name, target, _} <- list,
        path = Path.join(s.temp, name),
        s.driver.lstat(path) == {:error, :enoent},
        {:error, why} <- [s.driver.make_link(target, path)],
        do: failed(why)

    links = Enum.count(list, &(elem(&1, 0) == :link))

    {lacking, have, s} =
      for({:file, _, _, _, _, _} = file <- list, do: file)
      |> Enum.with_index()
      |> Enum.reduce({[], [], %{s | files: links}}, fn {file, n}, {lacking, have, s} ->
        {:file, _, _, _, size, _} = file

        case had(s, file) do
          :whole ->
            s = tick(%{s | files: s.files + 1, bytes: s.bytes + size}, "looking")
            {lacking, more_of(have, n), s}

          begun ->
            {[{n, file, begun} | lacking], have, tick(s, "looking")}
        end
      end)

    lacking = Enum.reverse(lacking)

    parts =
      for {n, _, {size, ctx}} <- lacking,
          do: [n, size, Base.encode16(:crypto.hash_final(ctx), case: :lower)]

    s.say.(%{"at" => "looking", "files" => s.files, "bytes" => s.bytes})
    s.say.(%{"have" => Enum.reverse(have), "parts" => parts})
    {lacking, s}
  end

  # The places had, as ranges: `[[0, 41], [50, 50]]`, the last first here.
  defp more_of([[from, to] | rest], n) when to + 1 == n, do: [[from, n] | rest]
  defp more_of(have, n), do: [[n, n] | have]

  # What is in the folder and not on the list, or is something else there.
  defp prune(s, rel, wanted) do
    dir = Path.join(s.temp, rel)

    for name <- File.ls!(dir) do
      name = if rel == "", do: name, else: rel <> "/" <> name
      path = Path.join(s.temp, name)

      case {s.driver.lstat(path), wanted[name]} do
        {{:ok, %{type: :dir}}, {:dir, _, _, _}} ->
          # Finished before, it may have been made one nobody writes to.
          File.chmod(path, 0o700)
          prune(s, name, wanted)

        {{:ok, %{type: :file}}, {:file, _, _, _, _, _}} ->
          :ok

        {{:ok, %{type: :link}}, {:link, _, target, _}} ->
          if s.driver.read_link(path) != {:ok, target}, do: File.rm(path)

        _ ->
          Away.remove_all(path)
      end
    end
  end

  # A file as it lies here: `:whole`, `{size, hashed}` of the beginning that
  # is here, or nil when there is nothing to go on from.
  defp had(s, {:file, name, mode, mtime, size, sha}) do
    path = Path.join(s.temp, name)

    # From an earlier try, and one file with the one it came from
    # (`seeded/4`): writing to it here would change that one. Whatever this
    # try is put together from: that one may have been for another place.
    if match?({:ok, %{links: n}} when n > 1, File.lstat(path)),
      do: File.rm(path)

    case s.driver.lstat(path) do
      {:error, _} when size == 0 ->
        with {:error, why} <- File.write(path, "", [:exclusive]), do: failed(why)
        set(s, path, mode, mtime)
        :whole

      {:error, _} ->
        seeded(s, path, name, {mode, mtime, size, sha})

      {:ok, %{size: ^size} = stat} ->
        if :crypto.hash_final(hashed(s, path, stat)) == sha do
          if {stat.mode, stat.mtime} != {mode, mtime}, do: set(s, path, mode, mtime)
          :whole
        else
          File.rm(path)
          nil
        end

      {:ok, %{size: less} = stat} when less < size and less >= @part ->
        {less, hashed(s, path, stat)}

      {:ok, _} ->
        File.rm(path)
        nil
    end
  end

  # The same file in the folder this one takes the place of: read and hashed
  # there, then linked, or copied where the two are not to be one file.
  defp seeded(s, path, name, {mode, mtime, size, sha}) do
    Enum.find_value(s.seeds, fn {under, dir, how} ->
      with rel when is_binary(rel) <- below(name, under),
           from = Path.join(dir, rel),
           {:ok, %{type: :file, size: ^size} = stat} <- s.driver.lstat(from),
           true <- Bitwise.band(stat.mode, 0o400) != 0,
           true <- :crypto.hash_final(hashed(s, from, stat)) == sha do
        same? = {stat.mode, stat.mtime} == {mode, mtime}

        if how == :link and same? and File.ln(from, path) == :ok do
          :whole
        else
          File.rm(path)

          case File.cp(from, path) do
            :ok ->
              set(s, path, mode, mtime)
              :whole

            {:error, why} ->
              File.rm(path)
              failed(why)
          end
        end
      else
        _ -> nil
      end
    end)
  end

  defp below(name, ""), do: name

  defp below(name, under),
    do: if(String.starts_with?(name, under <> "/"), do: Path.relative_to(name, under))

  @doc "The SHA-256 of a file, or nil when it cannot be read."
  def hash(path) do
    path
    |> File.stream!(@chunk)
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
  rescue
    File.Error -> nil
  end

  # One that was finished may be one nobody reads.
  defp hashed(s, path, stat) do
    if Bitwise.band(stat.mode, 0o400) == 0, do: File.chmod(path, 0o600)
    ctx = :crypto.hash_init(:sha256)

    case File.open(path, [:read, :raw, :binary]) do
      {:ok, io} ->
        ctx = hash_all(s, io, ctx)
        File.close(io)
        ctx

      {:error, _} ->
        ctx
    end
  end

  # A large file takes a while to read, and is not silence.
  defp hash_all(s, io, ctx) do
    case :file.read(io, @chunk) do
      {:ok, bytes} -> hash_all(tick(s, "looking"), io, :crypto.hash_update(ctx, bytes))
      _ -> ctx
    end
  end

  # --- the files that come ---

  defp file({n, {:file, name, mode, mtime, size, sha}, begun}, s) do
    path = Path.join(s.temp, name)
    {entry, s} = next(s)

    {io, ctx} =
      case {entry, begun} do
        {{:start, ^n, 0}, nil} ->
          {open(path, [:exclusive]), :crypto.hash_init(:sha256)}

        # It does not begin like that where it comes from.
        {{:start, ^n, 0}, _} ->
          File.rm(path)
          {open(path, [:exclusive]), :crypto.hash_init(:sha256)}

        {{:start, ^n, from}, {from, ctx}} ->
          io = open(path, [:read])
          {:ok, ^from} = :file.position(io, from)
          {io, ctx}

        _ ->
          unreadable()
      end

    from = elem(entry, 2)
    {ctx, s} = some(%{s | bytes: s.bytes + from}, io, size - from, ctx)
    with {:error, why} <- File.close(io), do: failed(why)

    if :crypto.hash_final(ctx) != sha do
      File.rm(path)
      differs()
    end

    set(s, path, mode, mtime)
    tick(%{s | files: s.files + 1}, "unpacking")
  end

  defp open(path, how) do
    case File.open(path, [:write, :raw, :binary | how]) do
      {:ok, io} -> io
      {:error, why} -> failed(why)
    end
  end

  defp some(s, _io, 0, ctx), do: {ctx, s}

  defp some(s, io, left, ctx) do
    case next(s) do
      {{:some, bytes}, s} when byte_size(bytes) <= left ->
        with {:error, why} <- s.driver.write(io, bytes), do: failed(why)
        n = byte_size(bytes)
        s = tick(%{s | bytes: s.bytes + n}, "unpacking")
        some(s, io, left - n, :crypto.hash_update(ctx, bytes))

      _ ->
        unreadable()
    end
  end

  # Modes no user may give (a group that is not theirs) leave the rest.
  defp set(s, path, mode, mtime) do
    with {:error, _} <- s.driver.set(path, mode, mtime),
         do: s.driver.set(path, Bitwise.band(mode, 0o777), mtime)
  end

  defp failed(:enospc), do: throw({:full, "The disk filled up while the pack was being written."})
  defp failed(why), do: throw({:stop, "A file could not be written (#{why})."})

  defp tick(s, at) do
    if now() - s.at >= @tick_ms do
      s.say.(%{"at" => at, "files" => s.files, "bytes" => s.bytes})
      %{s | at: now()}
    else
      s
    end
  end

  defp now, do: System.monotonic_time(:millisecond)

  # --- all of it ---

  # What was written is looked at where it lies: each thing on the list, of
  # the size and mode listed, and nothing else. Something may have changed
  # the folder while it arrived. (Its bytes were hashed as they were
  # written, or read again here.)
  defp whole!(driver, temp, list) do
    # Folders get their modes and times last, deepest first, so one that
    # may not be written to could still be filled.
    for {:dir, name, mode, mtime} when mode != nil <- Enum.reverse(list),
        do: set(%{driver: driver}, Path.join(temp, name), mode, mtime)

    there? =
      Enum.all?(list, fn entry ->
        case {driver.lstat(Path.join(temp, elem(entry, 1))), entry} do
          {{:ok, %{type: :dir}}, {:dir, _, nil, _}} ->
            true

          {{:ok, %{type: :dir} = stat}, {:dir, _, mode, _}} ->
            same_mode?(stat, mode)

          {{:ok, %{type: :link}}, {:link, _, _, _}} ->
            true

          {{:ok, %{type: :file, size: size} = stat}, {:file, _, mode, _, size, _}} ->
            same_mode?(stat, mode)

          _ ->
            false
        end
      end)

    case there? && seal(driver, temp) do
      {count, seal} when count == length(list) ->
        seal

      _ ->
        throw(
          {:stop,
           "What was written is not all there: something changed the folder while it arrived."}
        )
    end
  end

  defp same_mode?(stat, mode), do: Bitwise.band(stat.mode, 0o777) == Bitwise.band(mode, 0o777)

  @doc """
  What is under `dir` as the disk has it (names, kinds, modes, sizes,
  times), as `{how many, one hash}`: another hash later means something
  changed it meanwhile.
  """
  def seal(driver, dir) do
    {count, ctx} = seal(driver, dir, "", {0, :crypto.hash_init(:sha256)})
    {count, Base.encode16(:crypto.hash_final(ctx), case: :lower)}
  end

  defp seal(driver, dir, rel, acc) do
    case File.ls(Path.join(dir, rel)) do
      {:ok, names} ->
        Enum.reduce(Enum.sort(names), acc, fn name, {count, ctx} ->
          name = if rel == "", do: name, else: rel <> "/" <> name

          case driver.lstat(Path.join(dir, name)) do
            {:ok, s} ->
              is = inspect({name, s.type, s.mode, s.size, s.mtime}, limit: :infinity)
              acc = {count + 1, :crypto.hash_update(ctx, is)}
              if s.type == :dir, do: seal(driver, dir, name, acc), else: acc

            {:error, _} ->
              {count + 1, ctx}
          end
        end)

      _ ->
        acc
    end
  end
end
