defmodule LoopyardRunner.Pack do
  @moduledoc """
  Folders packed into a compressed stream, and a stream unpacked into a
  folder: how an agent's work is carried to another machine. The
  mothership opens a stream here for each (`{:service, "pack", id,
  params}`, `LoopyardRunner.Abilities`), reads a pack from one machine
  and writes it to another; nothing is dialled and nothing is kept on the
  way.

  What is packed is named, never a path the runner would not open itself
  (`"unit"`):

    * `"folder"`: a folder under the folders agents may start in, whole,
      as it is: hidden files, what git ignores, the `.git` folder. Links
      are packed as links and never followed. A folder that is a git
      worktree (its `.git` is a file that points into another
      repository) is packed with that repository's history in a `.git`
      folder of its own, so it arrives as a repository that needs nothing
      else on the machine;
    * `"loose"`: only the files directly in such a folder;
    * `"session"`: the record a coding agent keeps of one session
      (`session/1`), found by this runner from its kind and id;
    * `"files"`: the files a person attached for one owner
      (`LoopyardRunner.Files`).

  Unpacking is all or nothing. A pack is written into a new folder beside
  where it is to go, on the same disk; only when the whole of it came,
  with the count, size and hash its sender put at its end
  (`LoopyardRunner.Pack.Format`), is that folder renamed into place, in
  one step. Anything else (a cut stream, a wrong byte, a full disk) takes
  what was written out of the way at once, says so, and then removes it
  (`LoopyardRunner.Pack.Away`), leaving the machine as it was. It never unpacks over
  a folder that holds something. What a move put in place is written down
  (`note/3`), so a move that fails later takes it away again
  (`discard/1`).

  A pack is refused an entry that is absolute or has `..` in it. A link
  that points outside the folder is not made; it is named in the answer.

  A file that changes while it is being packed stops the pack, saying
  which: the copy would be of nothing that ever was.

  ## Whose process it is

  Tether stops a stream's handler: at once when its connection ends, and
  five seconds after a reset. It is killed, so it can clear up nothing. So neither packing nor unpacking is done in it. Each runs in a
  process of this runner's (`apart/2`), which hears of the stream's end from
  its next read or write and clears up in its own time; the handler only
  waits to be told how it ended.
  """

  alias LoopyardRunner.{Files, Roots}
  alias LoopyardRunner.Pack.{Away, Format}

  require Logger

  @chunk 262_144
  @send 65_536
  @tick_ms 300
  @held {__MODULE__, :held}

  @doc "The driver this system packs with, or nil (`LoopyardRunner.Systems`)."
  def driver do
    case LoopyardRunner.Systems.current().abilities()["pack"] do
      {:pack, driver} -> if driver.available?(), do: driver
      _ -> nil
    end
  end

  # --- the stream a mothership opens ---

  @doc """
  A stream for packing or unpacking, in the process that carries it: what
  Tether is to answer. `link` is told how far a pack has got
  (`{:packed, id, %{"progress" => ...}}`).
  """
  def accept(id, %{"do" => "pack", "unit" => unit}, link) when is_map(unit) do
    with {:ok, driver} <- driver?(), {:ok, sources} <- sources(unit) do
      {:accept,
       fn stream ->
         note = fn progress -> GenServer.cast(link, {:push, {:packed, id, progress}}) end
         out = fn bytes -> Tether.Stream.send(stream, bytes, :infinity) end

         apart(stream, fn _handler ->
           carrying(%{what: :pack, id: id})

           try do
             pack(driver, sources, out, note)
           after
             __MODULE__.Git.clean(sources)
           end
         end)
       end}
    else
      {:error, why} -> {:refuse, why}
    end
  end

  def accept(id, %{"do" => "unpack", "unit" => unit} = params, link) when is_map(unit) do
    with {:ok, driver} <- driver?(), {:ok, place} <- place(unit) do
      {:accept,
       fn stream ->
         # Asked for again (a move made again at once): nobody writes to
         # the one before any more.
         stop(&(&1.id == id))
         input = fn -> Tether.Stream.recv(stream, :infinity) end

         apart(stream, fn handler ->
           hold = params["hold"] == true
           carrying(%{what: :unpack, id: id, move: params["move"], hold: hold, temp: nil})

           # How it ended is said twice: down the stream, and as a note
           # beside it, since a stream both ends have finished with can be
           # gone before its last line is read (seen with two real runners).
           say = fn line ->
             if is_boolean(line["ok"]),
               do: GenServer.cast(link, {:push, {:packed, id, %{"verdict" => line}}})

             said = Tether.Stream.send(stream, [JSON.encode!(line), "\n"], 30_000)
             if is_boolean(line["ok"]), do: send(handler, {:verdict, self(), line["ok"]})
             said
           end

           opts = [id: id, move: params["move"], max: params["max"], hold: hold]
           unpack(driver, place, input, say, opts)
         end)
       end}
    else
      {:error, why} -> {:refuse, why}
    end
  end

  def accept(_id, _params, _link), do: {:refuse, :not_understood}

  # `fun`, in a process that Tether does not stop, for the handler of
  # `stream`, which waits here for it: until it is over, or has said how it
  # ended. What it does after that (removing what it wrote) keeps neither
  # the stream nor its place.
  defp apart(stream, fun) do
    handler = self()

    {:ok, pid} =
      Task.Supervisor.start_child(LoopyardRunner.Kept, fn ->
        # The runner stopping waits a little for it, as for any of its own.
        Process.flag(:trap_exit, true)
        fun.(handler)
      end)

    ref = Process.monitor(pid)

    receive do
      # What is still coming is read to its end, so the sender is not left
      # waiting on a reader that went; it resets the stream once it has
      # read the verdict.
      {:verdict, ^pid, false} ->
        drain(fn -> Tether.Stream.recv(stream, :infinity) end)
        Tether.Stream.close(stream)

      {:verdict, ^pid, true} ->
        Tether.Stream.close(stream)

      {:DOWN, ^ref, _, _, :normal} ->
        Tether.Stream.close(stream)

      {:DOWN, ^ref, _, _, _} ->
        Tether.Stream.reset(stream, :stopped)
    end
  end

  # Seen by `under_way/0` for as long as this process carries it, and by
  # `stop/1` as what it carries.
  defp carrying(what) do
    {:ok, _} = Registry.register(LoopyardRunner.Registry, {:pack, self()}, what)
    :ok
  end

  # Where this process writes, for `stop/1` to take away; nothing for one
  # that no stream carries.
  defp writing(temp, made) do
    Registry.update_value(LoopyardRunner.Registry, {:pack, self()}, &%{&1 | temp: {temp, made}})
    :ok
  end

  # Ends every unpacking `which?` says yes to, and takes away what it had
  # written. Neither is there any more when this returns.
  defp stop(which?) do
    LoopyardRunner.Registry
    |> Registry.select([{{{:pack, :"$1"}, :_, :"$2"}, [], [{{:"$1", :"$2"}}]}])
    |> Enum.filter(fn {_pid, what} -> what.what == :unpack and which?.(what) end)
    |> Enum.map(fn {pid, what} ->
      ref = Process.monitor(pid)
      # One that puts what came in place itself is let finish: stopped
      # part-way, that would be neither here nor there. (A mothership from
      # before `hold` asks for that.) Its stream has ended, so it soon has.
      if what.hold, do: Process.exit(pid, :kill)
      {pid, ref, what}
    end)
    |> Enum.each(fn {_pid, ref, what} ->
      receive do
        {:DOWN, ^ref, _, _, _} -> :ok
      after
        60_000 -> :ok
      end

      with {temp, made} when what.hold <- what.temp, do: clear(temp, made)
    end)
  end

  @doc "How many packs this runner sends or takes now: each would be cut if it stopped."
  def under_way do
    LoopyardRunner.Registry
    |> Registry.select([{{{:pack, :_}, :_, :_}, [], [true]}])
    |> length()
  end

  defp driver? do
    case driver() do
      nil -> {:error, :unsupported}
      driver -> {:ok, driver}
    end
  end

  # --- what is packed ---

  @doc """
  What a unit is on this machine, as things to walk: `{:ok, sources}`, or
  `{:error, reason}` for one this runner will not open (`:outside` the
  folders agents may start in, `:missing`, `:not_understood`).
  """
  # A worktree that joins its repository on the other machine: the folder,
  # and what that repository lacks (`LoopyardRunner.Pack.Git`).
  def sources(%{"kind" => "folder", "path" => path, "attach" => %{} = attach})
      when is_binary(path) do
    with :ok <- inside(path),
         :ok <- folder(path),
         {:ok, riding} <- __MODULE__.Git.riding(path, attach["have"]) do
      {:ok, [{:tree, "", [{path, [".git"]}], %{}} | riding]}
    end
  end

  def sources(%{"kind" => "folder", "path" => path}) when is_binary(path) do
    with :ok <- inside(path), :ok <- folder(path), do: {:ok, tree(path)}
  end

  def sources(%{"kind" => "loose", "path" => path}) when is_binary(path) do
    with :ok <- inside(path), :ok <- folder(path), do: {:ok, [{:loose, path}]}
  end

  def sources(%{"kind" => "session"} = unit) do
    case session(unit) do
      {:ok, _dir, found} -> {:ok, for({rel, abs} <- found, do: {:one, rel, abs})}
      :error -> {:error, :not_understood}
    end
  end

  def sources(%{"kind" => "files", "owner" => owner}) when is_binary(owner) do
    if owner?(owner) do
      dir = Path.join(Files.dir(), owner)
      {:ok, if(File.dir?(dir), do: [{:tree, "", [{dir, []}], %{}}], else: [])}
    else
      {:error, :not_understood}
    end
  end

  def sources(_unit), do: {:error, :not_understood}

  @doc "A worktree's folder with the git folder that is its alone, and nothing of the repository's."
  def own(path) do
    case worktree(path) do
      {own, _common} ->
        [
          {:tree, "", [{path, [".git"]}], %{}},
          {:tree, ".git", [{own, ~w(gitdir commondir locked)}], %{}}
        ]

      nil ->
        tree(path)
    end
  end

  defp inside(path) do
    case Roots.check(LoopyardRunner.roots(), path) do
      :ok -> :ok
      {:error, _} -> {:error, :outside}
    end
  end

  defp folder(path), do: if(File.dir?(path), do: :ok, else: {:error, :missing})
  defp owner?(owner), do: Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_-]{0,63}\z/, owner)

  # A folder as it is; one that is a worktree of a repository elsewhere,
  # with a `.git` folder made of that repository's and the worktree's own.
  defp tree(path) do
    case worktree(path) do
      {own, common} ->
        layers = [{own, ~w(gitdir commondir locked)}, {common, ~w(worktrees)}]
        [{:tree, "", [{path, [".git"]}], %{}}, {:tree, ".git", layers, not_bare(common)}]

      nil ->
        [{:tree, "", [{path, []}], %{}}]
    end
  end

  @doc """
  For a folder that is a git worktree of a repository elsewhere: `{own,
  common}`, the folder git keeps for this worktree alone and the
  repository's own; nil for any other folder.
  """
  def worktree(path) do
    with {:ok, %File.Stat{type: :regular, size: size}} when size < 4_096 <-
           File.lstat(Path.join(path, ".git")),
         {:ok, "gitdir: " <> own} <- File.read(Path.join(path, ".git")),
         own = Path.expand(String.trim(own), path),
         {:ok, common} <- File.read(Path.join(own, "commondir")),
         common = Path.expand(String.trim(common), own),
         true <- File.dir?(common) do
      {own, common}
    else
      _ -> nil
    end
  end

  # A worktree of a bare repository would arrive saying it has no files.
  defp not_bare(common) do
    with {:ok, config} <- File.read(Path.join(common, "config")),
         fixed = Regex.replace(~r/^(\s*bare\s*=\s*)true\s*$/m, config, "\\1false"),
         true <- fixed != config do
      %{".git/config" => fixed}
    else
      _ -> %{}
    end
  end

  @doc """
  Where a coding agent keeps the record of one session on this machine:
  `{:ok, dir, [{name, path}]}`, the folder its names are relative to and
  what is there now, or `:error` for a kind or id this runner does not
  know.

  Claude Code keeps `<its folder>/projects/<the working folder's full
  path, every character that is not a letter or a digit made a
  dash>/<session id>.jsonl`, with a folder of the same name beside it for
  what its sub-agents said. Codex keeps
  `<the account's Codex home>/sessions/<year>/<month>/<day>/rollout-<time>-<session id>.jsonl`.
  """
  def session(%{"kind" => "session", "harness" => "claude", "session" => id, "cwd" => cwd})
      when is_binary(id) and is_binary(cwd) do
    if id?(id) and Path.type(cwd) == :absolute do
      dir = Path.join([claude_dir(), "projects", claude_name(Roots.real(cwd))])

      found =
        for name <- [id <> ".jsonl", id], File.exists?(Path.join(dir, name)) do
          {name, Path.join(dir, name)}
        end

      {:ok, dir, found}
    else
      :error
    end
  end

  def session(%{"kind" => "session", "harness" => "codex", "session" => id, "account" => account})
      when is_binary(id) and is_binary(account) do
    if id?(id) and id?(account) do
      dir = Path.join([LoopyardRunner.state_dir(), "codex", account])

      found =
        for path <- Path.wildcard(Path.join(dir, "sessions/**/*#{id}*")), File.regular?(path) do
          {Path.relative_to(path, dir), path}
        end

      {:ok, dir, found}
    else
      :error
    end
  end

  def session(_unit), do: :error

  defp id?(id), do: Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_-]{0,127}\z/, id)

  @doc "Claude Code's own folder on this machine: what a process started here uses."
  def claude_dir,
    do:
      Application.get_env(:loopyard_runner, :claude_dir) ||
        Path.join(System.user_home() || "/", ".claude")

  @doc "The name Claude Code gives a working folder under `projects`."
  def claude_name(cwd), do: String.replace(cwd, ~r/[^A-Za-z0-9]/, "-")

  # --- walking ---

  @doc """
  Everything in `sources`, in order, handed to `fun` with `acc`:
  `{:dir, name, stat}`, `{:file, name, stat, path | {:bytes, binary}}`,
  `{:link, name, target, stat}`, or `{:left, name}` for what is neither.
  Throws `{:stop, text}` for what cannot be read.
  """
  def walk(driver, sources, acc, fun), do: Enum.reduce(sources, acc, &source(driver, &1, &2, fun))

  defp source(driver, {:tree, rel, layers, over}, acc, fun) do
    acc =
      if rel == "" do
        acc
      else
        {abs, _} = hd(layers)
        fun.({:dir, rel, stat!(driver, abs, rel)}, acc)
      end

    children(driver, rel, layers, over, acc, fun)
  end

  defp source(driver, {:loose, path}, acc, fun) do
    Enum.reduce(ls!(path, ""), acc, fn name, acc ->
      abs = Path.join(path, name)

      case stat!(driver, abs, name) do
        %{type: :dir} -> acc
        stat -> entry(driver, name, abs, stat, [], %{}, acc, fun)
      end
    end)
  end

  defp source(driver, {:one, rel, abs}, acc, fun),
    do: entry(driver, rel, abs, stat!(driver, abs, rel), [{abs, []}], %{}, acc, fun)

  # The names in every layer, each taken from the first layer that has it;
  # a folder in more than one is all of them together.
  defp children(driver, rel, layers, over, acc, fun) do
    listed = for {abs, skip} <- layers, do: {abs, ls!(abs, rel) -- skip}

    listed
    |> Enum.flat_map(&elem(&1, 1))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.reduce(acc, fn name, acc ->
      having = for {abs, names} <- listed, name in names, do: Path.join(abs, name)
      child = if rel == "", do: name, else: rel <> "/" <> name
      stat = stat!(driver, hd(having), child)

      deeper =
        for abs <- having, match?({:ok, %{type: :dir}}, driver.lstat(abs)), do: {abs, []}

      entry(driver, child, hd(having), stat, deeper, over, acc, fun)
    end)
  end

  defp entry(driver, rel, abs, stat, layers, over, acc, fun) do
    unless Format.name?(rel), do: throw({:stop, "#{inspect(rel)} is not a name a pack can hold."})

    case stat.type do
      :dir ->
        children(driver, rel, layers, over, fun.({:dir, rel, stat}, acc), fun)

      :file ->
        case over[rel] do
          nil -> fun.({:file, rel, stat, abs}, acc)
          bytes -> fun.({:file, rel, %{stat | size: byte_size(bytes)}, {:bytes, bytes}}, acc)
        end

      :link ->
        case driver.read_link(abs) do
          {:ok, target} -> fun.({:link, rel, target, stat}, acc)
          {:error, why} -> throw({:stop, "#{rel} could not be read (#{why})."})
        end

      :other ->
        fun.({:left, rel}, acc)
    end
  end

  defp stat!(driver, abs, rel) do
    case driver.lstat(abs) do
      {:ok, stat} -> stat
      {:error, why} -> throw({:stop, "#{rel} could not be read (#{why})."})
    end
  end

  defp ls!(abs, rel) do
    case File.ls(abs) do
      {:ok, names} ->
        names

      {:error, why} ->
        throw({:stop, "#{if rel == "", do: abs, else: rel} could not be read (#{why})."})
    end
  end

  @doc """
  How much `sources` hold: `{:ok, %{"files", "bytes", "left"}}` (files and
  links; the bytes of the files; what would be left out), or `{:error,
  text}`. Stops at `deadline` (monotonic ms) with `{:error, :slow}`.
  """
  def size(driver, sources, deadline \\ nil) do
    counted =
      walk(driver, sources, {0, 0, []}, fn
        {:file, _, stat, _}, {files, bytes, left} ->
          if deadline && rem(files, 512) == 0 && now() > deadline, do: throw(:slow)
          {files + 1, bytes + stat.size, left}

        {:link, _, _, _}, {files, bytes, left} ->
          {files + 1, bytes, left}

        {:left, name}, {files, bytes, left} ->
          {files, bytes, [name | left]}

        _, acc ->
          acc
      end)

    {files, bytes, left} = counted

    {:ok,
     %{"files" => files, "bytes" => bytes, "left" => left |> Enum.reverse() |> Enum.take(20)}}
  catch
    {:stop, text} -> {:error, text}
    :slow -> {:error, :slow}
  end

  defp now, do: System.monotonic_time(:millisecond)

  # --- packing ---

  @doc """
  Pack `sources` and hand the bytes to `out` (`:ok`, or `{:error, _}` to
  stop). `note` hears how far it has got. `{:ok, %{files:, bytes:,
  left:}}`, or `{:error, text}` after saying so in the pack itself, so the
  other end knows it is no whole pack.
  """
  def pack(driver, sources, out, note \\ fn _ -> :ok end) do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z, 1)
    Process.put(@held, {[], 0})

    s = %{
      z: z,
      out: out,
      sha: :crypto.hash_init(:sha256),
      note: note,
      at: now()
    }

    s = emit(s, Format.magic())

    try do
      {s, files, bytes, left} =
        walk(driver, sources, {s, 0, 0, []}, fn
          {:dir, name, stat}, {s, files, bytes, left} ->
            {emit(s, Format.dir(name, stat.mode, stat.mtime)), files, bytes, left}

          {:file, name, stat, from}, {s, files, bytes, left} ->
            s = emit(s, Format.file(name, stat.mode, stat.mtime, stat.size))
            s = body(driver, s, name, stat, from)
            {tell(s, files + 1, bytes + stat.size), files + 1, bytes + stat.size, left}

          {:link, name, target, stat}, {s, files, bytes, left} ->
            {emit(s, Format.link(name, target, stat.mtime)), files + 1, bytes, left}

          {:left, name}, {s, files, bytes, left} ->
            {s, files, bytes, [name | left]}
        end)

      sha = :crypto.hash_final(s.sha)

      hold(s, :zlib.deflate(z, Format.finish(files, bytes, sha), :finish))
      flush(s)
      left = Enum.reverse(left)
      note.(%{"progress" => %{"files" => files, "bytes" => bytes, "done" => true}})
      {:ok, %{files: files, bytes: bytes, left: left, sha: sha}}
    catch
      {:stop, text} ->
        # Said in the pack, so its reader knows why it is not whole.
        try do
          hold(s, :zlib.deflate(z, Format.stop(text), :finish))
          flush(s)
        catch
          _ -> :ok
        end

        {:error, text}

      {:out, _why} ->
        {:error, "The link ended while it was being sent."}
    after
      :zlib.close(z)
    end
  end

  defp body(_driver, s, _name, _stat, {:bytes, bytes}), do: emit(s, bytes)

  defp body(driver, s, name, stat, path) do
    case File.open(path, [:read, :raw, :binary]) do
      {:ok, io} ->
        try do
          s = copy(s, io, stat.size, name)

          # The same file as when its size was written ahead of it.
          case driver.lstat(path) do
            {:ok, %{size: size, mtime: mtime}} when size == stat.size and mtime == stat.mtime -> s
            _ -> throw({:stop, "#{name} changed while it was being packed."})
          end
        after
          File.close(io)
        end

      {:error, why} ->
        throw({:stop, "#{name} could not be read (#{why})."})
    end
  end

  defp copy(s, _io, 0, _name), do: s

  defp copy(s, io, left, name) do
    case :file.read(io, min(left, @chunk)) do
      {:ok, bytes} -> copy(emit(s, bytes), io, left - byte_size(bytes), name)
      _ -> throw({:stop, "#{name} changed while it was being packed."})
    end
  end

  # What is compressed and not yet sent is held by the process, not in
  # `s`: a pack that stops part-way still sends what came before, in order.
  defp emit(s, data) do
    sha = :crypto.hash_update(s.sha, data)
    hold(s, :zlib.deflate(s.z, data))
    %{s | sha: sha}
  end

  defp hold(s, packed) do
    {held, size} = Process.get(@held, {[], 0})
    size = size + IO.iodata_length(packed)
    Process.put(@held, {[held, packed], size})
    if size >= @send, do: flush(s)
    s
  end

  defp flush(s) do
    {held, _size} = Process.get(@held, {[], 0})
    Process.put(@held, {[], 0})

    case IO.iodata_to_binary(held) do
      "" ->
        s

      bytes ->
        case s.out.(bytes) do
          :ok -> s
          {:error, why} -> throw({:out, why})
        end
    end
  end

  defp tell(s, files, bytes) do
    if now() - s.at >= @tick_ms do
      s.note.(%{"progress" => %{"files" => files, "bytes" => bytes}})
      %{s | at: now()}
    else
      s
    end
  end

  # --- where a pack goes ---

  @doc """
  Where a unit is unpacked on this machine: `{:ok, %{dir:, how:}}`, or
  `{:error, reason}`. `how` is `:new` (the folder itself is made, and must
  not hold anything yet), `:replace` (its entries are put in the folder,
  in place of ones of the same name: the runner's own files) or `:beside`
  (loose files: one that is there already and differs is kept, and the
  one that came is put beside it).
  """
  def place(%{"kind" => "folder", "path" => path} = unit) when is_binary(path) do
    attach =
      case unit["attach"] do
        %{"repo" => repo, "head" => head} = attach when is_binary(repo) and is_binary(head) ->
          Map.take(attach, ~w(repo head branch))

        _ ->
          nil
      end

    with :ok <- inside(path) do
      if taken?(path),
        do: {:error, :exists},
        else: {:ok, %{dir: path, how: :new, attach: attach}}
    end
  end

  def place(%{"kind" => "loose", "path" => path}) when is_binary(path) do
    with :ok <- inside(path), do: {:ok, %{dir: path, how: :beside}}
  end

  def place(%{"kind" => "session"} = unit) do
    case session(unit) do
      {:ok, dir, _found} -> {:ok, %{dir: dir, how: :replace, cwd: {unit["was"], unit["cwd"]}}}
      :error -> {:error, :not_understood}
    end
  end

  def place(%{"kind" => "files", "owner" => owner}) when is_binary(owner) do
    if owner?(owner),
      do: {:ok, %{dir: Path.join(Files.dir(), owner), how: :replace}},
      else: {:error, :not_understood}
  end

  def place(_unit), do: {:error, :not_understood}

  @doc "Whether something is at `path` that a folder may not be unpacked over."
  def taken?(path) do
    case File.ls(path) do
      {:ok, []} -> false
      {:ok, _} -> true
      {:error, :enoent} -> false
      {:error, _} -> true
    end
  end

  # --- unpacking ---

  @doc """
  Unpack what `input` gives (`{:ok, bytes}`, `:eof` or `{:error, _}`) at
  `place`, telling `say` where it has got to (`%{"at" => ...}`) and at the
  end `%{"ok" => true, ...}` or `%{"ok" => false, "why" => text}`. Answers
  the same last map. Nothing is in place unless it answers ok; what was
  written is out of the way before it says so, and removed after.
  """
  def unpack(driver, place, input, say, opts \\ []) do
    id = opts[:id] || Integer.to_string(System.unique_integer([:positive]))
    parent = Path.dirname(place.dir)
    made = missing(parent)
    # A name no other try has, of this part or any.
    temp = Path.join(parent, ".loopyard-arriving-" <> safe(id) <> "-" <> unique())

    result =
      try do
        # Said before it is made: whoever stops this takes it away.
        writing(temp, made)
        if opts[:move], do: noted(opts[:move], %{"temps" => [temp], "parents" => made})

        with :ok <- File.mkdir_p(parent), :ok <- File.mkdir(temp) do
          File.chmod(temp, 0o700)
          got = take(driver, temp, input, say, opts[:max])
          sha = Base.encode16(got.sha, case: :lower)

          if opts[:hold] && opts[:move] do
            # One part of several: it waits where it was written, checked,
            # until all of them are here (`commit/2`).
            waiting(opts[:move], %{
              "id" => id,
              "temp" => temp,
              "dir" => place.dir,
              "how" => Atom.to_string(place.how),
              "cwd" => place[:cwd] && Tuple.to_list(place[:cwd]),
              "attach" => place[:attach],
              "files" => got.files,
              "bytes" => got.bytes,
              "sha" => sha,
              "left" => Enum.reverse(got.left)
            })

            %{
              "ok" => true,
              "held" => true,
              "files" => got.files,
              "bytes" => got.bytes,
              "sha" => sha,
              "left" => Enum.reverse(got.left)
            }
          else
            say.(%{"at" => "placing"})
            placed = put(driver, place, temp, got)

            if opts[:move] do
              noted(opts[:move], %{
                "placed" => placed.placed,
                "refs" => placed[:refs] || [],
                "parents" => placed.parents
              })
            end

            %{
              "ok" => true,
              "files" => got.files,
              "bytes" => got.bytes,
              "sha" => sha,
              "left" => Enum.reverse(got.left),
              "beside" => placed.beside
            }
          end
        else
          {:error, why} -> throw({:stop, "A folder could not be made in #{parent} (#{why})."})
        end
      catch
        {:stop, text} ->
          clear(temp, made)
          %{"ok" => false, "why" => text}

        {:cut, why} ->
          clear(temp, made)
          cut(why)

        # The link's own process went (its machine was removed, the runner
        # is stopping): reading from it exits. Nothing is left here either.
        :exit, why ->
          clear(temp, made)
          cut(why)

        # Anything unforeseen ends the same way: nothing left, and said.
        :error, error ->
          clear(temp, made)

          Logger.error(
            "pack: unpacking failed: " <> Exception.format(:error, error, __STACKTRACE__)
          )

          why = Exception.message(Exception.normalize(:error, error))
          %{"ok" => false, "why" => "It could not be written (#{why})."}
      end

    say.(result)
    result
  end

  defp cut(why),
    do: %{"ok" => false, "why" => "The pack stopped arriving part-way.", "cut" => inspect(why)}

  defp unique, do: Base.encode32(:crypto.strong_rand_bytes(5), case: :lower, padding: false)
  defp safe(id), do: String.replace(id, ~r/[^A-Za-z0-9_-]/, "")

  # The files and links under `dir` and the files' bytes, as the disk has them.
  defp on_disk(driver, dir, acc \\ {0, 0}) do
    case File.ls(dir) do
      {:ok, names} ->
        Enum.reduce(names, acc, fn name, {files, bytes} = acc ->
          path = Path.join(dir, name)

          case driver.lstat(path) do
            {:ok, %{type: :dir}} -> on_disk(driver, path, acc)
            {:ok, %{type: :file, size: size}} -> {files + 1, bytes + size}
            {:ok, %{type: :link}} -> {files + 1, bytes}
            _ -> acc
          end
        end)

      _ ->
        acc
    end
  end

  defp drain(input) do
    case input.() do
      {:ok, _} -> drain(input)
      _ -> :ok
    end
  end

  # The folders above `path` that are not there yet, deepest first.
  defp missing(path) do
    if File.exists?(path) or path in ["/", "."],
      do: [],
      else: [path | missing(Path.dirname(path))]
  end

  # What was written, out of the way at once and removed after.
  defp clear(temp, made) do
    Away.take(temp, made)
    Enum.each(made, &File.rmdir/1)
  end

  # Reads the pack to its end into `temp`; throws unless all of it came
  # and it is what its sender said it was.
  defp take(driver, temp, input, say, max) do
    z = :zlib.open()
    # Bytes after the compressed stream's end are an error, not a second stream.
    :ok = :zlib.inflateInit(z, 15, :error)

    s = %{
      driver: driver,
      temp: temp,
      z: z,
      buf: {:magic, byte_size(Format.magic()), ""},
      sha: :crypto.hash_init(:sha256),
      files: 0,
      bytes: 0,
      left: [],
      links: MapSet.new(),
      dirs: [],
      body: nil,
      done: nil,
      max: max,
      say: say,
      at: now()
    }

    try do
      s = read(s, input)

      case s.done do
        {files, bytes, sha} ->
          say.(%{"at" => "checking", "files" => s.files, "bytes" => s.bytes})
          mine = :crypto.hash_final(s.sha)

          cond do
            files != s.files or bytes != s.bytes ->
              throw({:stop, "What arrived is not what was sent: the counts differ."})

            sha != mine ->
              throw({:stop, "What arrived is not what was sent: the hash differs."})

            # What was written is looked at where it lies: every file and
            # link there, of the sizes sent. Something else may have
            # changed the folder while it arrived.
            on_disk(driver, temp) != {files - length(s.left), bytes} ->
              throw(
                {:stop,
                 "What was written is not all there: something changed the folder while it arrived."}
              )

            true ->
              # Folders get their modes and times last, deepest first, so
              # one that may not be written to could still be filled.
              for {path, mode, mtime} <- s.dirs, do: driver.set(path, mode, mtime)
              %{files: files, bytes: bytes, sha: sha, left: s.left}
          end

        nil ->
          throw({:cut, :eof})
      end
    after
      :zlib.close(z)
    end
  end

  defp read(s, input) do
    case input.() do
      {:ok, bytes} ->
        read(inflated(s, bytes), input)

      :eof ->
        s = close_body(s)
        # Its end is the compressed stream's own end, and nothing short of it.
        try do
          :zlib.inflateEnd(s.z)
          s
        rescue
          ErlangError -> throw({:cut, :eof})
        end

      {:error, why} ->
        close_body(s)
        throw({:cut, why})
    end
  end

  defp inflated(s, bytes), do: inflate(s, inflate_more(s, bytes))

  # zlib says what is no deflate stream by raising. Only zlib's own call
  # is guarded: a failure while writing is not a pack that cannot be read.
  defp inflate_more(s, bytes) do
    :zlib.safeInflate(s.z, bytes)
  rescue
    ErlangError ->
      close_body(s)
      throw({:stop, "What arrived is not what was sent: it could not be read."})
  end

  defp close_body(%{body: {io, _, _, _, _}} = s) do
    File.close(io)
    %{s | body: nil}
  end

  defp close_body(s), do: s

  defp inflate(s, {:continue, out}) do
    s = feed(s, IO.iodata_to_binary(out))
    inflate(s, inflate_more(s, []))
  end

  defp inflate(s, {:finished, out}), do: feed(s, IO.iodata_to_binary(out))

  defp feed(%{done: done} = s, bytes) when done != nil,
    do: if(bytes == "", do: s, else: throw({:stop, "What arrived is not what was sent."}))

  defp feed(s, ""), do: s

  # The first bytes say it is a pack.
  defp feed(%{buf: {:magic, n, had}} = s, bytes) do
    all = had <> bytes
    magic = Format.magic()

    case all do
      <<^magic::binary-size(^n), rest::binary>> ->
        feed(%{s | buf: "", sha: :crypto.hash_update(s.sha, magic)}, rest)

      _ when byte_size(all) < n ->
        %{s | buf: {:magic, n, all}}

      _ ->
        throw({:stop, "What arrived is not a pack."})
    end
  end

  # In a file: its bytes go straight to it.
  defp feed(%{body: {io, left, path, mode, mtime}} = s, bytes) do
    take = min(left, byte_size(bytes))
    <<mine::binary-size(^take), rest::binary>> = bytes

    case s.driver.write(io, mine) do
      :ok -> :ok
      {:error, why} -> throw({:stop, full(why)})
    end

    s = %{s | sha: :crypto.hash_update(s.sha, mine), bytes: s.bytes + take}
    if s.max && s.bytes > s.max, do: throw({:stop, "More arrived than was said would."})

    if left == take do
      File.close(io)
      s.driver.set(path, mode, mtime)
      feed(tick(%{s | body: nil, files: s.files + 1}), rest)
    else
      %{s | body: {io, left - take, path, mode, mtime}}
    end
  end

  defp feed(s, bytes) do
    buf = s.buf <> bytes

    case Format.next(buf) do
      :more ->
        %{s | buf: buf}

      :bad ->
        throw({:stop, "What arrived is not what was sent: it could not be read."})

      {{:finish, files, bytes, sha}, rest} ->
        feed(%{s | buf: "", done: {files, bytes, sha}}, rest)

      {entry, rest} ->
        used = binary_part(buf, 0, byte_size(buf) - byte_size(rest))
        s = %{s | buf: "", sha: :crypto.hash_update(s.sha, used)}
        feed(entry(s, entry), rest)
    end
  end

  defp full(:enospc), do: "The disk filled up while the pack was being written."
  defp full(why), do: "A file could not be written (#{why})."

  defp tick(s) do
    if now() - s.at >= @tick_ms do
      s.say.(%{"at" => "unpacking", "files" => s.files, "bytes" => s.bytes})
      %{s | at: now()}
    else
      s
    end
  end

  defp entry(_s, {:stop, text}), do: throw({:stop, text})

  defp entry(s, {:dir, name, mode, mtime}) do
    path = path!(s, name)

    case File.mkdir(path) do
      :ok -> :ok
      {:error, why} -> throw({:stop, full(why)})
    end

    File.chmod(path, 0o700)
    %{s | dirs: [{path, mode, mtime} | s.dirs]}
  end

  defp entry(s, {:file, name, mode, mtime, size}) do
    path = path!(s, name)

    case File.open(path, [:write, :raw, :binary, :exclusive]) do
      {:ok, io} when size == 0 ->
        File.close(io)
        s.driver.set(path, mode, mtime)
        %{s | files: s.files + 1}

      {:ok, io} ->
        %{s | body: {io, size, path, mode, mtime}}

      {:error, why} ->
        throw({:stop, full(why)})
    end
  end

  defp entry(s, {:link, name, target, _mtime}) do
    path = path!(s, name)

    if Format.inside?(name, target) do
      case s.driver.make_link(target, path) do
        :ok -> %{s | files: s.files + 1, links: MapSet.put(s.links, name)}
        {:error, why} -> throw({:stop, full(why)})
      end
    else
      # Counted, as its sender counted it; not made.
      %{s | files: s.files + 1, left: [name <> " (a link to outside the folder)" | s.left]}
    end
  end

  # Where an entry is written: a name that stays inside, under no link.
  defp path!(s, name) do
    parts = String.split(name, "/")

    under_link? =
      parts
      |> Enum.scan(&(&2 <> "/" <> &1))
      |> Enum.drop(-1)
      |> Enum.any?(&MapSet.member?(s.links, &1))

    if Format.name?(name) and not under_link? do
      path = Path.join(s.temp, name)
      # A folder its sender did not name first (a file packed by itself).
      File.mkdir_p(Path.dirname(path))
      path
    else
      throw({:stop, "The pack holds a name that may not be written: #{inspect(name)}."})
    end
  end

  # --- putting what arrived in place ---

  # The whole folder, in one rename.
  defp put(_driver, %{how: :new, dir: dir} = place, temp, _got) do
    if taken?(dir), do: throw({:stop, "#{dir} is there already and holds something."})

    # A worktree joining its repository here is registered there first:
    # git is never run in the folder itself.
    joined =
      if place[:attach],
        do: __MODULE__.Git.attach(temp, dir, place[:attach]),
        else: %{placed: [], refs: []}

    case File.rename(temp, dir) do
      :ok ->
        %{placed: [dir | joined.placed], refs: joined.refs, parents: [], beside: []}

      {:error, why} ->
        __MODULE__.Git.undo(joined)
        throw({:stop, "It could not be put at #{dir} (#{why})."})
    end
  end

  defp put(_driver, %{how: :replace, dir: dir} = place, temp, _got) do
    rewrite(place[:cwd], temp)
    made = missing(dir)
    File.mkdir_p(dir)

    placed =
      for name <- File.ls!(temp) do
        to = Path.join(dir, name)
        old = to <> ".loopyard-before"
        had? = match?({:ok, _}, File.lstat(to))
        if had?, do: File.rename(to, old)

        case File.rename(Path.join(temp, name), to) do
          :ok ->
            File.rm_rf(old)
            to

          {:error, why} ->
            if had?, do: File.rename(old, to)
            throw({:stop, "It could not be put at #{to} (#{why})."})
        end
      end

    File.rm_rf(temp)
    %{placed: placed, parents: made, beside: []}
  end

  # Loose files never take the place of one that differs.
  defp put(_driver, %{how: :beside, dir: dir}, temp, _got) do
    made = missing(dir)
    File.mkdir_p(dir)

    {placed, beside} =
      Enum.reduce(File.ls!(temp), {[], []}, fn name, {placed, beside} ->
        from = Path.join(temp, name)
        to = Path.join(dir, name)

        cond do
          not match?({:ok, _}, File.lstat(to)) ->
            File.rename(from, to)
            {[to | placed], beside}

          same?(from, to) ->
            {placed, beside}

          true ->
            other = free_name(dir, name)
            File.rename(from, Path.join(dir, other))
            {[Path.join(dir, other) | placed], [%{"kept" => name, "arrived" => other} | beside]}
        end
      end)

    File.rm_rf(temp)
    %{placed: placed, parents: made, beside: Enum.reverse(beside)}
  end

  defp same?(a, b) do
    with {:ok, %File.Stat{type: :regular, size: size}} <- File.lstat(a),
         {:ok, %File.Stat{type: :regular, size: ^size}} <- File.lstat(b) do
      hash(a) == hash(b)
    else
      _ -> false
    end
  end

  defp hash(path),
    do:
      path
      |> File.stream!(@chunk)
      |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
      |> :crypto.hash_final()

  # `notes.md` beside a differing `notes.md` is `notes.arrived.md`.
  defp free_name(dir, name, n \\ 1) do
    ext = Path.extname(name)
    tag = if n == 1, do: ".arrived", else: ".arrived-#{n}"
    other = if ext == name, do: name <> tag, else: Path.rootname(name) <> tag <> ext

    if match?({:ok, _}, File.lstat(Path.join(dir, other))),
      do: free_name(dir, name, n + 1),
      else: other
  end

  # A Claude Code session says the folder it worked in on every line: one
  # that arrives for another path is made to say that path.
  defp rewrite({was, cwd}, temp) when is_binary(was) and is_binary(cwd) and was != cwd do
    from = String.trim_trailing(JSON.encode!(was), "\"")
    to = String.trim_trailing(JSON.encode!(cwd), "\"")

    for path <- Path.wildcard(Path.join(temp, "**/*.jsonl"), match_dot: true) do
      text = File.read!(path)

      fixed =
        text
        |> String.replace(~s|"cwd":#{from}"|, ~s|"cwd":#{to}"|)
        |> String.replace(~s|"cwd":#{from}/|, ~s|"cwd":#{to}/|)

      if fixed != text, do: File.write!(path, fixed)
    end

    :ok
  end

  defp rewrite(_same, _temp), do: :ok

  # --- what a move put in place ---

  defp ledger(move), do: Path.join([LoopyardRunner.state_dir(), "moves", safe(move) <> ".json"])

  @doc """
  Write down for move `move` what it has here: `"temps"` (folders a pack
  is being written into), `"held"` (parts written and checked that wait for the rest,
  a map each), `"placed"` (what it put in place) and
  `"parents"` (folders it made above those on the way).
  """
  def note(move, key, paths), do: noted(move, %{key => paths})

  defp noted(move, more) when is_binary(move) do
    locked(move, fn -> put_down(move, more) end)
  end

  defp put_down(move, more),
    do: write(move, Map.merge(listed(move), more, fn _key, had, new -> Enum.uniq(had ++ new) end))

  # A part that waits. Sent again, it takes the place of the one before.
  defp waiting(move, part) do
    locked(move, fn ->
      write(
        move,
        Map.update!(listed(move), "held", fn held ->
          Enum.reject(held, &(&1["id"] == part["id"])) ++ [part]
        end)
      )
    end)
  end

  defp write(move, listed) do
    File.mkdir_p!(Path.dirname(ledger(move)))
    File.write!(ledger(move), JSON.encode!(listed))
  end

  # One at a time for each move: a part that has just come, the parts put in
  # place, and all of it taken away again can each be asked for while
  # another is at it.
  defp locked(move, fun), do: :global.trans({{__MODULE__, move}, self()}, fun, [node()])

  defp listed(move) do
    empty = %{"temps" => [], "held" => [], "placed" => [], "refs" => [], "parents" => []}

    with {:ok, text} <- File.read(ledger(move)), {:ok, %{} = map} <- JSON.decode(text) do
      Map.new(empty, fn {key, _} ->
        right? = if key in ["held", "refs"], do: &is_map/1, else: &is_binary/1
        {key, map |> Map.get(key, []) |> List.wrap() |> Enum.filter(right?)}
      end)
    else
      _ -> empty
    end
  end

  @doc """
  As the runner starts: a pack that was being written when it last
  stopped can never be finished, so what it had written goes. It is out of
  the way when this returns, and removed after; with `wait: ms`, waited for
  that long at most (the machine was taken away, and the runner is about to
  stop for good).
  """
  def sweep(opts \\ []) do
    stop(fn _any -> true end)
    Away.sweep()

    for file <- Path.wildcard(Path.join([LoopyardRunner.state_dir(), "moves", "*.json"])) do
      move = Path.basename(file, ".json")
      listed = listed(move)
      Enum.each(listed["temps"], &Away.take(&1, listed["parents"]))
      # Nothing of it is in place: the folders made for it go if they are
      # empty, and there is nothing more to remember.
      if listed["placed"] == [] do
        rmdirs(listed["parents"])
        File.rm(file)
      end
    end

    __MODULE__.Git.sweep()
    if wait = opts[:wait], do: Away.wait(wait), else: :ok
  end

  # Deepest first, and only those with nothing in them.
  defp rmdirs(parents),
    do: for(path <- Enum.sort_by(parents, &(-byte_size(&1))), do: File.rmdir(path))

  @doc """
  Take away again what move `move` put in place here, and nothing else:
  the move did not finish. A folder it made above what it placed goes
  only if nothing else is in it by then. A part still being written is
  stopped first. All of it is gone from where it was when this answers;
  a large folder is then still being removed (`LoopyardRunner.Pack.Away`).
  """
  def discard(move) when is_binary(move) do
    stop(&(&1.move == move))
    locked(move, fn -> discarded(move) end)
  end

  defp discarded(move) do
    %{"placed" => placed, "parents" => parents, "temps" => temps, "refs" => refs} = listed(move)
    Enum.each(temps ++ placed, &Away.take(&1, parents))
    # A worktree it joined to a repository here: the branch as it was.
    __MODULE__.Git.undo(%{placed: [], refs: refs})
    rmdirs(parents)
    File.rm(ledger(move))
    %{"ok" => true, "removed" => length(placed)}
  end

  @doc """
  Put in place, together, every part of move `move` that waits here
  (`unpack/5` with `hold`). `units` is what the mothership saw arrive: for
  each part its id and the files, bytes and hash it was told. Every part
  must be here, be the one that was sent, and still lie on the disk as it
  was written; only then is any of them moved to where it goes. If one
  cannot be, all of it is taken away again: a move is here whole or not
  at all.
  """
  def commit(move, units) when is_binary(move) and is_list(units) do
    locked(move, fn -> committed(move, units, listed(move)["held"]) end)
  end

  defp committed(move, units, held) do
    driver = driver()

    try do
      parts =
        for unit <- units do
          part =
            Enum.find(held, &(&1["id"] == unit["id"])) ||
              throw({:stop, "A part of it is not here (#{what(unit)})."})

          if Map.take(part, ~w(files bytes sha)) != Map.take(unit, ~w(files bytes sha)),
            do: throw({:stop, "A part of it is not what was sent (#{what(unit)})."})

          if on_disk(driver, part["temp"]) !=
               {part["files"] - length(part["left"]), part["bytes"]},
             do:
               throw(
                 {:stop,
                  "What was written is not all there: something changed it before it was put in place (#{what(unit)})."}
               )

          part
        end

      if length(held) != length(units),
        do: throw({:stop, "More arrived here than was sent."})

      for %{"how" => "new", "dir" => dir} <- parts,
          taken?(dir),
          do: throw({:stop, "#{dir} is there already and holds something."})

      beside =
        Enum.flat_map(parts, fn part ->
          place = %{
            dir: part["dir"],
            how: String.to_existing_atom(part["how"]),
            cwd: part["cwd"] && List.to_tuple(part["cwd"]),
            attach: part["attach"]
          }

          placed = put(driver, place, part["temp"], nil)

          put_down(move, %{
            "placed" => placed.placed,
            "refs" => placed[:refs] || [],
            "parents" => placed.parents
          })

          placed.beside
        end)

      write(move, Map.put(listed(move), "held", []))
      %{"ok" => true, "parts" => length(parts), "beside" => beside}
    catch
      {:stop, text} ->
        discarded(move)
        %{"ok" => false, "why" => text}

      :error, error ->
        Logger.error("pack: placing failed: " <> Exception.format(:error, error, __STACKTRACE__))
        discarded(move)
        %{"ok" => false, "why" => "It could not be put in place."}
    end
  end

  defp what(%{"what" => what}) when is_binary(what), do: what
  defp what(unit), do: to_string(unit["id"])

  @doc "The move finished: forget what it placed."
  def settle(move) when is_binary(move) do
    File.rm(ledger(move))
    %{"ok" => true}
  end

  # --- what the mothership asks before a move ---

  @doc """
  Answer a question about packing (`{:pack, ref, op, params}`): a plain
  map, `"ok"` true or false.
  """
  def ask("measure", params), do: LoopyardRunner.Pack.Survey.measure(params)
  def ask("room", params), do: LoopyardRunner.Pack.Survey.room(params)
  def ask("discard", %{"move" => move}) when is_binary(move), do: discard(move)
  def ask("settle", %{"move" => move}) when is_binary(move), do: settle(move)

  def ask("repo", params), do: __MODULE__.Git.find(params)
  def ask("lacking", params), do: __MODULE__.Git.lacking(params)

  def ask("place", %{"move" => move, "units" => units}) when is_binary(move) and is_list(units),
    do: commit(move, units)

  def ask(_op, _params), do: %{"ok" => false, "why" => "not understood"}
end
