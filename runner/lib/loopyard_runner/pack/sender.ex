defmodule LoopyardRunner.Pack.Sender do
  @moduledoc """
  A folder packed into a stream (`LoopyardRunner.Pack.Format`).

  Everything in it is listed first, each file with its size and hash, and
  the other machine answers with what it has of that already: nothing, the
  first time, and what arrived before the link dropped when a move goes on.
  Only the rest is sent. So a move that goes on is the same thing done
  again, and nothing has to be remembered here of how far it had got.

  A file is read twice, once to list it and once to send it, for what the
  list gives: the other machine checks each file as it is written, knows
  what it has already (a try before this one, or the folder the agent left
  there), and there is one way of doing it, first time or not. Reading is
  not what a move waits for: several files are hashed at once, and that is
  far faster than any link. One that is not then what was listed stops the
  pack, saying which: the copy would be of nothing that ever was.

  Bytes that do not get smaller (pictures, archives, git's own packs) are
  not deflated: that is slower than most links. What the last quarter of a
  megabyte came to decides for the next eight, or until the next file of
  more than one (`put/2`, `tried/0`). It is the same one
  stream either way, and whoever reads it need not know.
  """

  alias LoopyardRunner.Pack
  alias LoopyardRunner.Pack.Format

  @chunk 262_144
  @send 65_536
  @tick_ms 300
  # Of what comes: how much is tried, and how much goes as it is after one
  # that did not get smaller.
  @try 262_144
  @as_is 8_388_608
  # A file this large is tried again whatever the one before it was.
  @large 1_048_576
  @out {__MODULE__, :out}
  @told {__MODULE__, :told}
  @level {__MODULE__, :level}

  @doc """
  Pack `sources`, handing the bytes to `out` (`:ok`, or `{:error, _}` to
  stop) and reading the answer from `input` (`{:ok, bytes}`, `:eof` or
  `{:error, _}`). `note` hears how far it has got. `{:ok, %{files:, bytes:,
  left:, sha:}}`, or `{:error, text}` after saying so in the pack itself,
  so the other end knows why it is not whole. `note` may throw `{:out, why}`:
  nobody is there to send to any more. `keep` is handed the list, and what
  was left out of it, once all of it was sent.
  """
  def pack(driver, sources, out, input, note, keep) do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z, 1)
    # Held by the process, so a pack that stops part-way still sends what
    # came before the stop, in order.
    Process.put(@out, {z, out, [], 0})
    Process.put(@level, {1, 0, 0})
    Process.put(@told, {note, now(), %{"listed" => 0}})

    try do
      # First, so that a stop is read as one however early it comes.
      put(Format.magic())
      {list, left} = list(driver, sources)
      {files, bytes, sha} = say(list)
      {have, parts} = answer(input, "")
      send_files(driver, for({:file, _, _, _, _} = f <- list, do: f), have, parts)
      # Before the end is said: whoever hears that it is whole may ask at once.
      keep.(list, left)
      put(Format.finish(), :finish)

      note.(%{
        "progress" => %{"files" => files, "bytes" => bytes, "listed" => nil, "done" => true}
      })

      {:ok, %{files: files, bytes: bytes, left: left, sha: sha}}
    catch
      {:stop, text} ->
        try do
          put(Format.stop(text), :finish)
        catch
          {:out, _} -> :ok
        end

        {:error, text}

      {:out, _why} ->
        {:error, "The link ended while it was being sent."}
    after
      for key <- [@out, @told, @level], do: Process.delete(key)
      :zlib.close(z)
    end
  end

  @doc "A pack that says only why there is none."
  def none(out, text) do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z, 1)
    out.(IO.iodata_to_binary(:zlib.deflate(z, [Format.magic(), Format.stop(text)], :finish)))
    :zlib.close(z)
    {:error, text}
  end

  # --- the list ---

  defp list(driver, sources) do
    {list, left, _n} =
      Pack.walk(driver, sources, {[], [], 0}, fn
        {:file, _, _, _} = file, {list, left, n} ->
          tell(&Map.put(&1, "listed", n + 1))
          {[file | list], left, n + 1}

        {:left, name}, {list, left, n} ->
          {list, [name | left], n}

        entry, {list, left, n} ->
          {[entry | list], left, n}
      end)

    {list |> Enum.reverse() |> hash_all(driver), Enum.reverse(left)}
  end

  # Several at once, in a process beside this one, which says meanwhile how
  # much was read and stops it when nobody is there to hear that.
  defp hash_all(list, driver) do
    read = :counters.new(1, [:write_concurrency])

    hash = fn
      {:file, name, stat, from} ->
        try do
          {:file, name, stat, from, hashed(driver, name, stat, from, read)}
        catch
          {:stop, _} = stop -> stop
        end

      entry ->
        entry
    end

    # More than four gained nothing, and someone may be at work there.
    opts = [max_concurrency: 4, ordered: true, timeout: :infinity]

    task =
      Task.async(fn ->
        list
        |> Stream.chunk_every(16)
        |> Task.async_stream(&Enum.map(&1, hash), opts)
        |> Enum.flat_map(fn {:ok, some} -> some end)
      end)

    try do
      list = hashing(task, read)
      with {:stop, _} = stop <- Enum.find(list, &match?({:stop, _}, &1)), do: throw(stop)
      list
    after
      Task.shutdown(task, :brutal_kill)
    end
  end

  defp hashing(task, read) do
    case Task.yield(task, @tick_ms) do
      {:ok, list} ->
        list

      {:exit, why} ->
        exit(why)

      nil ->
        tell(&Map.put(&1, "read", :counters.get(read, 1)))
        hashing(task, read)
    end
  end

  defp hashed(_driver, _name, _stat, {:bytes, bytes}, _), do: :crypto.hash(:sha256, bytes)

  defp hashed(driver, name, stat, path, read) do
    heard = &:counters.add(read, 1, byte_size(&1))

    reading(path, name, fn io ->
      sha = read(io, name, stat.size, :crypto.hash_init(:sha256), heard)
      as_it_was!(driver, name, stat, path)
      :crypto.hash_final(sha)
    end)
  end

  @doc """
  What `sources` would be sent as, now: `{list, left, sha}`, the same as
  `pack/6` says of what it sent. Throws `{:stop, text}` for what cannot be
  read.
  """
  def listed(driver, sources) do
    Process.put(@told, {fn _ -> :ok end, now(), %{}})
    {list, left} = list(driver, sources)
    {_files, _bytes, sha} = summed(list, fn _ -> :ok end)
    {list, left, sha}
  after
    Process.delete(@told)
  end

  defp say(list) do
    {files, bytes, sha} = summed(list, &put/1)
    # All of it out, for the other end to answer.
    put(Format.listed(files, bytes, sha), :sync)
    {files, bytes, sha}
  end

  defp summed(list, out) do
    ctx = :crypto.hash_update(:crypto.hash_init(:sha256), Format.magic())

    {ctx, files, bytes} =
      Enum.reduce(list, {ctx, 0, 0}, fn entry, {ctx, files, bytes} ->
        {data, n, size} =
          case entry do
            {:dir, name, s} ->
              {Format.dir(name, s.mode, s.mtime), 0, 0}

            {:link, name, target, s} ->
              {Format.link(name, target, s.mtime), 1, 0}

            {:file, name, s, _, sha} ->
              {Format.file(name, s.mode, s.mtime, s.size, sha), 1, s.size}
          end

        out.(data)
        {:crypto.hash_update(ctx, data), files + n, bytes + size}
      end)

    {files, bytes, :crypto.hash_final(ctx)}
  end

  # What the other end has: the files, as ranges of their places in the
  # list, and the beginnings of files (`place => {size, hash}`).
  defp answer(input, had) do
    case String.split(had, "\n", parts: 2) do
      [line, _] ->
        with {:ok, %{"have" => have, "parts" => parts}} <- JSON.decode(line) do
          {have,
           Map.new(parts, fn [n, size, sha] -> {n, {size, Base.decode16!(sha, case: :lower)}} end)}
        else
          _ -> throw({:stop, "What it has already was not understood."})
        end

      [_] ->
        case input.() do
          {:ok, bytes} -> answer(input, had <> bytes)
          ended -> throw({:out, ended})
        end
    end
  end

  # --- the files ---

  defp send_files(driver, files, have, parts) do
    tell(fn _listed -> %{"files" => 0, "bytes" => 0, "listed" => nil} end)

    files
    |> Enum.with_index()
    |> Enum.reduce({have, 0, 0}, fn {{:file, name, stat, from, sha}, n}, {have, files, bytes} ->
      {there?, have} = has(have, n)
      if not there? and stat.size > 0, do: body(driver, n, name, stat, from, sha, parts[n])
      {files, bytes} = {files + 1, bytes + stat.size}
      tell(&%{&1 | "files" => files, "bytes" => bytes})
      {have, files, bytes}
    end)
  end

  defp has([[_, to] | rest], n) when to < n, do: has(rest, n)
  defp has([[from, _] | _] = have, n), do: {from <= n, have}
  defp has([], _n), do: {false, []}

  defp body(_driver, n, _name, _stat, {:bytes, bytes}, _sha, _part) do
    put(Format.start(n, 0))
    put(Format.some(bytes))
  end

  defp body(driver, n, name, stat, path, sha, part) do
    reading(path, name, fn io ->
      {from, ctx} = begun(io, name, stat, part)
      if stat.size >= @large, do: tried()
      put(Format.start(n, from))
      ctx = read(io, name, stat.size - from, ctx, &some/1)
      if :crypto.hash_final(ctx) != sha, do: changed(name)
      as_it_was!(driver, name, stat, path)
    end)
  end

  defp some(bytes) do
    put(Format.some(bytes))
    tell(&Map.update!(&1, "bytes", fn had -> had + byte_size(bytes) end))
  end

  # Where to go on in a file the other end has the beginning of: after it,
  # if that is how this one begins.
  defp begun(io, name, stat, {size, sha}) when size <= stat.size do
    ctx = read(io, name, size, :crypto.hash_init(:sha256), &heard/1)

    if :crypto.hash_final(ctx) == sha do
      {size, ctx}
    else
      {:ok, 0} = :file.position(io, 0)
      begun(io, name, stat, nil)
    end
  end

  defp begun(_io, _name, _stat, _none), do: {0, :crypto.hash_init(:sha256)}

  defp reading(path, name, fun) do
    case File.open(path, [:read, :raw, :binary]) do
      {:ok, io} ->
        try do
          fun.(io)
        after
          File.close(io)
        end

      {:error, why} ->
        throw({:stop, "#{name} could not be read (#{why})."})
    end
  end

  defp read(_io, _name, 0, ctx, _fun), do: ctx

  defp read(io, name, left, ctx, fun) do
    case :file.read(io, min(left, @chunk)) do
      {:ok, bytes} ->
        fun.(bytes)
        read(io, name, left - byte_size(bytes), :crypto.hash_update(ctx, bytes), fun)

      _ ->
        changed(name)
    end
  end

  defp as_it_was!(driver, name, stat, path) do
    case driver.lstat(path) do
      {:ok, %{size: size, mtime: mtime}} when size == stat.size and mtime == stat.mtime -> :ok
      _ -> changed(name)
    end
  end

  defp changed(name), do: throw({:stop, "#{name} changed while it was being packed."})

  # --- the stream ---

  defp put(data, how \\ :none) do
    {z, out, held, size} = Process.get(@out)
    packed = :zlib.deflate(z, data, how)
    held = [held, packed]
    came = IO.iodata_length(packed)
    size = size + came
    Process.put(@level, level(z, Process.get(@level), IO.iodata_length(data), came))

    if size >= @send or (how != :none and size > 0) do
      Process.put(@out, {z, out, [], 0})

      with {:error, why} <- out.(IO.iodata_to_binary(held)), do: throw({:out, why})
    else
      Process.put(@out, {z, out, held, size})
    end

    :ok
  end

  # `{level, what went in since it was set, what came out of that}`.
  defp level(z, {1, into, came}, more, out) when into + more >= @try do
    if came + out > (into + more) * 0.9, do: set(z, 0), else: {1, 0, 0}
  end

  defp level(z, {0, into, _came}, more, _out) when into + more >= @as_is, do: set(z, 1)
  defp level(_z, {level, into, came}, more, out), do: {level, into + more, came + out}

  defp tried do
    if match?({0, _, _}, Process.get(@level)),
      do: Process.put(@level, set(elem(Process.get(@out), 0), 1))
  end

  # What it holds of the level before is given with the next piece.
  defp set(z, level) do
    :ok = :zlib.deflateParams(z, level, :default)
    {level, 0, 0}
  end

  # A large file takes a while to read, and is not silence.
  defp heard(_bytes), do: tell(& &1)

  defp tell(fun) do
    {note, at, progress} = Process.get(@told)
    progress = fun.(progress)
    due? = now() - at >= @tick_ms
    if due?, do: note.(%{"progress" => progress})
    Process.put(@told, {note, if(due?, do: now(), else: at), progress})
    :ok
  end

  defp now, do: System.monotonic_time(:millisecond)
end
