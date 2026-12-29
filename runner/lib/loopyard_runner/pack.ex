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

  A move is all or nothing. A pack is written into a new folder beside
  where it is to go, on the same disk (`.loopyard-arriving-<part>`), and
  waits there, checked against the list its sender made
  (`LoopyardRunner.Pack.Receiver`), until every part of the move is here;
  only then are the folders renamed into place, together (`commit/2`). It
  never unpacks over a folder that holds something.

  A link that drops, or a runner that stops, ends the stream and not the
  move: what arrived stays where it was written, and the same part asked
  for again gets only the rest (`LoopyardRunner.Pack.Sender`). A move that is
  not going on is taken away, by the mothership (`discard/1`), when the disk
  is full, or a day after anything of it last came (`sweep/1`). What a
  move has here is written down for that (`note/3`).

  A pack is refused a name that is absolute or has `..` in it. A link
  that points outside the folder is not made; it is named in the answer.

  A file that changes while it is being packed stops the pack, saying
  which: the copy would be of nothing that ever was.

  ## Whose process it is

  Tether stops a stream's handler: at once when its connection ends, and
  five seconds after a reset. It is killed, so it can clear up nothing. So
  neither packing nor unpacking is done in it. Each runs in a
  process of this runner's (`apart/2`), which hears of the stream's end from
  its next read or write and clears up in its own time; the handler only
  waits to be told how it ended.
  """

  alias LoopyardRunner.{Files, Roots}
  alias LoopyardRunner.Pack.{Away, Format, Receiver, Sender, Source}

  require Logger

  @chunk 262_144
  # How long what arrived is kept for a move that is not going on.
  @keep_s 86_400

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
  def accept(id, %{"do" => "pack", "unit" => unit} = params, link) when is_map(unit) do
    with {:ok, driver} <- driver?(), :ok <- may_pack(unit) do
      {:accept,
       fn stream ->
         out = fn bytes -> Tether.Stream.send(stream, bytes, :infinity) end
         input = fn -> Tether.Stream.recv(stream, :infinity) end
         began = System.os_time(:second)
         keep = fn list, left -> Source.sent(params["part"], unit, list, left, began) end

         apart(stream, fn handler ->
           carrying(%{what: :pack, id: id})
           watch = Process.monitor(handler)

           # Listing a large folder says nothing down the stream for a long
           # while, so a move given up meanwhile is heard of here.
           note = fn progress ->
             receive do
               {:DOWN, ^watch, _, _, _} -> throw({:out, :given_up})
             after
               0 -> GenServer.cast(link, {:push, {:packed, id, progress}})
             end
           end

           packing(driver, unit, out, input, note, keep)
         end)
       end, window: Loopyard.Wire.Shapes.move_window_bytes()}
    else
      {:error, why} -> {:refuse, why}
    end
  end

  def accept(
        id,
        %{"do" => "unpack", "unit" => unit, "move" => move, "part" => part} = params,
        link
      )
      when is_map(unit) and is_binary(move) and is_binary(part) do
    # All of it was in place, and the mothership never came to hear or to keep
    # that: it is not where it goes until it is told to be.
    locked(move, fn -> if listed(move)["answer"], do: put_back(move) end)

    with {:ok, driver} <- driver?(), {:ok, place} <- place(unit) do
      {:accept,
       fn stream ->
         # Asked for again: nobody writes to the one before any more.
         stop(&(&1.part == part))
         input = fn -> Tether.Stream.recv(stream, :infinity) end

         apart(stream, fn handler ->
           carrying(%{what: :unpack, id: id, move: move, part: part})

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

           unpack(driver, place, input, say, move: move, part: part, max: params["max"])
         end)
       end, window: Loopyard.Wire.Shapes.move_window_bytes()}
    else
      {:error, why} -> {:refuse, why}
    end
  end

  def accept(_id, _params, _link), do: {:refuse, :not_understood}

  # What git has to put together first (the commits the other repository
  # lacks) can take minutes, so it is not done before the stream is accepted.
  defp may_pack(%{"kind" => "folder", "path" => path, "attach" => %{}}) when is_binary(path),
    do: with(:ok <- inside(path), do: folder(path))

  defp may_pack(unit), do: with({:ok, _sources} <- sources(unit), do: :ok)

  defp packing(driver, unit, out, input, note, keep) do
    case gathered(Task.async(fn -> sources(unit) end), note) do
      {:ok, sources} ->
        try do
          pack(driver, sources, out, input, note, keep)
        after
          __MODULE__.Git.clean(sources)
        end

      {:error, :git} ->
        Sender.none(out, "The commits of #{unit["path"]} could not be gathered with git.")

      {:error, _why} ->
        Sender.none(out, "#{unit["path"]} is not there any more.")
    end
  catch
    {:out, why} -> {:error, why}
  end

  defp gathered(task, note) do
    case Task.yield(task, 1_000) do
      {:ok, sources} ->
        sources

      {:exit, _why} ->
        {:error, :git}

      nil ->
        try do
          note.(%{"progress" => %{"listed" => 0}})
        catch
          # What it still makes is removed once it is made.
          {:out, why} ->
            with {:ok, {:ok, sources}} <- Task.yield(task, :infinity),
                 do: __MODULE__.Git.clean(sources)

            throw({:out, why})
        end

        gathered(task, note)
    end
  end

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

  # Ends every unpacking `which?` says yes to. None writes any more when
  # this returns; what they had written stays.
  defp stop(which?) do
    LoopyardRunner.Registry
    |> Registry.select([{{{:pack, :"$1"}, :_, :"$2"}, [], [{{:"$1", :"$2"}}]}])
    |> Enum.filter(fn {_pid, what} -> what.what == :unpack and which?.(what) end)
    |> Enum.map(fn {pid, _what} ->
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)
      ref
    end)
    |> Enum.each(fn ref ->
      receive do
        {:DOWN, ^ref, _, _, _} -> :ok
      after
        60_000 -> :ok
      end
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
  Antigravity (Gemini) keeps files and folders named by the session's id
  under the account's folder, and each of its sub-agents' the same way.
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

  def session(%{
        "kind" => "session",
        "harness" => "gemini",
        "session" => id,
        "account" => account
      })
      when is_binary(id) and is_binary(account) do
    if id?(id) and id?(account) do
      dir = Path.join([LoopyardRunner.state_dir(), "antigravity", account])

      found =
        for id <- antigravity_family(dir, [id], []),
            path <-
              Path.wildcard(
                Path.join(
                  dir,
                  "antigravity-cli/{conversations,brain,implicit,annotations}/#{id}*"
                )
              ),
            do: {Path.relative_to(path, dir), path}

      {:ok, dir, found}
    else
      :error
    end
  end

  def session(_unit), do: :error

  # A conversation and the sub-agents it started, and theirs.
  defp antigravity_family(_dir, [], seen), do: Enum.reverse(seen)

  defp antigravity_family(dir, [id | rest], seen) do
    if id in seen do
      antigravity_family(dir, rest, seen)
    else
      under = Path.join(dir, "antigravity-cli/brain/#{id}/.system_generated/subagents")

      started =
        with {:ok, names} <- File.ls(under) do
          for name <- names, id = Path.rootname(name), id?(id), do: id
        else
          _ -> []
        end

      antigravity_family(dir, rest ++ started, [id | seen])
    end
  end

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

  @doc "Pack `sources` (`LoopyardRunner.Pack.Sender.pack/6`)."
  defdelegate pack(
                driver,
                sources,
                out,
                input,
                note \\ fn _ -> :ok end,
                keep \\ fn _list, _left -> :ok end
              ),
              to: Sender

  # --- where a pack goes ---

  @doc """
  Where a unit is unpacked on this machine: `{:ok, %{dir:, how:}}`, or
  `{:error, reason}`. `how` is `:new` (the folder itself is made, and must
  not hold anything yet), `:replace` (its entries are put in the folder,
  in place of ones of the same name: the runner's own files) or `:beside`
  (loose files: one that is there already and differs is kept, and the
  one that came is put beside it).

  With `"over"` in the unit, the folder there may be the one the agent left
  when it moved away (`LoopyardRunner.Pack.Source`): what comes is put
  together from it, and takes its place. Only if it is as it was sent.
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
      place = %{dir: path, how: :new, attach: attach, mode: mode(unit["mode"])}

      cond do
        not taken?(path) -> {:ok, place}
        is_binary(unit["over"]) -> {:ok, Map.merge(place, over(unit))}
        true -> {:error, :exists}
      end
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

  # As it was where it came from, or, from a runner that does not say, as a
  # folder is made.
  defp mode(mode) when is_integer(mode) and mode in 0..0o7777, do: mode
  defp mode(_), do: 0o755

  # `"others"`: where other agents here work, as `Source.stays/3` has it.
  defp over(unit), do: %{over: unit["over"], others: List.wrap(unit["others"])}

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
  Unpack what `input` gives (`{:ok, bytes}`, `:eof` or `{:error, _}`) as
  part `:part` of move `:move`, to go to `place` once every part is here
  (`commit/2`). `say` hears where it has got to (`%{"at" => ...}`), once
  what this machine has of it already (`%{"have" => ...}`), and at the end
  `%{"ok" => true, ...}` or `%{"ok" => false, "why" => text}`, which is
  also what this answers. What was written stays for the next try, unless
  the disk is full or someone took the folder away: then nothing of the
  move does (`"cleared"`).
  """
  def unpack(driver, place, input, say, opts) do
    {move, part} = {opts[:move], opts[:part]}
    parent = Path.dirname(place.dir)
    temp = Path.join(parent, ".loopyard-arriving-" <> safe(part))

    result =
      try do
        as_left!(place)
        arriving(move, temp, missing(parent))

        with :ok <- File.mkdir_p(parent),
             made when made in [:ok, {:error, :eexist}] <- File.mkdir(temp) do
          File.chmod(temp, 0o700)
          seeds = if place[:over], do: Source.seeds(place.dir), else: []
          got = Receiver.take(driver, temp, input, say, opts[:max], seeds)

          said = %{
            "files" => got.files,
            "bytes" => got.bytes,
            "sha" => Base.encode16(got.sha, case: :lower),
            "left" => got.left
          }

          waiting(
            move,
            Map.merge(said, %{
              "id" => part,
              "temp" => temp,
              "dir" => place.dir,
              "how" => Atom.to_string(place.how),
              "cwd" => place[:cwd] && Tuple.to_list(place[:cwd]),
              "attach" => place[:attach],
              "mode" => place[:mode],
              "over" => place[:over],
              "seal" => got.seal
            })
          )

          Map.merge(said, %{"ok" => true, "held" => true})
        else
          {:error, :enospc} ->
            throw({:full, "The disk is full."})

          {:error, why} ->
            throw({:stop, "A folder could not be made in #{parent} (#{why})."})
        end
      catch
        {:stop, text} ->
          if File.dir?(temp), do: %{"ok" => false, "why" => text}, else: cleared(move, text)

        {:full, text} ->
          cleared(move, text)

        {:cut, why} ->
          cut(why)

        # The link's own process went (its machine was removed, the runner
        # is stopping): reading from it exits.
        :exit, why ->
          cut(why)

        # Anything unforeseen is said, and logged.
        :error, error ->
          Logger.error(
            "pack: unpacking failed: " <> Exception.format(:error, error, __STACKTRACE__)
          )

          why = Exception.message(Exception.normalize(:error, error))
          %{"ok" => false, "why" => "It could not be written (#{why})."}
      end

    say.(result)
    result
  end

  defp cleared(move, text) do
    locked(move, fn -> discarded(move) end)
    %{"ok" => false, "why" => text, "cleared" => true}
  end

  defp cut(why),
    do: %{"ok" => false, "why" => "The pack stopped arriving part-way.", "cut" => inspect(why)}

  defp safe(id), do: String.replace(id, ~r/[^A-Za-z0-9_-]/, "")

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

  # --- putting what arrived in place ---

  # The whole folder, in one rename. `note` writes down what is about to
  # be registered for a worktree, before it is.
  defp put(%{how: :new, dir: dir} = place, temp, note) do
    if place[:over] && taken?(dir) do
      as_left!(place)
      own = with {own, _common} <- worktree(dir), do: own
      [[aside, ^dir] | _] = aside(place.move, Enum.reject([dir, own], &is_nil/1))
      # Once more where nobody comes by it: what was changed as it went.
      if own == nil, do: as_left!(place, Source.changed(place.over, dir, at: aside))
    end

    if taken?(dir), do: throw({:stop, "#{dir} is there already and holds something."})

    # A worktree joining its repository here is registered there first:
    # git is never run in the folder itself.
    joined =
      if place[:attach],
        do: __MODULE__.Git.attach(temp, dir, place[:attach], note),
        else: %{placed: [], refs: []}

    # Only this user could look in while it was written.
    File.chmod(temp, place[:mode] || 0o755)

    case File.rename(temp, dir) do
      :ok ->
        %{placed: [dir | joined.placed], refs: joined.refs, parents: [], beside: []}

      {:error, why} ->
        __MODULE__.Git.undo(joined)
        throw({:stop, "It could not be put at #{dir} (#{why})."})
    end
  end

  # Each file takes the place of one of the same name, and nothing else in
  # the folder is touched. The ones that were there are put aside until the
  # move is settled (`aside/2`).
  defp put(%{how: :replace, dir: dir} = place, temp, note) do
    rewrite(place[:cwd], temp)
    made = missing(dir)
    File.mkdir_p(dir)
    moving = merging(temp, dir, "")

    note.(%{placed: [], parents: made})
    aside(place.move, for({_from, to} <- moving, match?({:ok, _}, File.lstat(to)), do: to))
    note.(%{placed: Enum.map(moving, &elem(&1, 1)), parents: made})

    for {from, to} <- moving,
        {:error, why} <- [File.rename(from, to)],
        do: throw({:stop, "It could not be put at #{to} (#{why})."})

    File.rm_rf(temp)
    %{placed: Enum.map(moving, &elem(&1, 1)), parents: made, beside: []}
  end

  # Loose files never take the place of one that differs.
  defp put(%{how: :beside, dir: dir}, temp, note) do
    made = missing(dir)
    File.mkdir_p(dir)

    moving =
      Enum.flat_map(File.ls!(temp), fn name ->
        {from, to} = {Path.join(temp, name), Path.join(dir, name)}

        cond do
          not match?({:ok, _}, File.lstat(to)) -> [{from, to, nil}]
          same?(from, to) -> []
          true -> [{from, Path.join(dir, free_name(dir, name)), name}]
        end
      end)

    placed = %{placed: Enum.map(moving, &elem(&1, 1)), parents: made}
    note.(placed)
    for {from, to, _name} <- moving, do: File.rename(from, to)
    File.rm_rf(temp)

    beside =
      for {_, to, name} <- moving, name, do: %{"kept" => name, "arrived" => Path.basename(to)}

    Map.put(placed, :beside, beside)
  end

  # What is renamed: whole, unless a folder of that name is there already;
  # then what is in it.
  defp merging(temp, dir, rel) do
    Enum.flat_map(File.ls!(Path.join(temp, rel)), fn name ->
      rel = Path.join(rel, name)
      {from, to} = {Path.join(temp, rel), Path.join(dir, rel)}

      if real_folder?(from) and real_folder?(to),
        do: merging(temp, dir, rel),
        else: [{from, to}]
    end)
  end

  defp real_folder?(path), do: match?({:ok, %File.Stat{type: :directory}}, File.lstat(path))

  # Out of the way, beside where each was, until the move is settled; back if
  # it is not. Written down before it is done.
  defp aside(_move, []), do: :ok

  defp aside(move, paths) do
    pairs = for path <- paths, do: [before_name(path), path]
    put_down(move, %{"before" => pairs})

    for [aside, path] <- pairs,
        {:error, why} <- [File.rename(path, aside)],
        do: throw({:stop, "#{path} could not be put aside (#{why})."})

    pairs
  end

  # In a repository's `.git/worktrees`, git would take it for a worktree.
  defp before_name(path) do
    dir = Path.dirname(path)
    dir = if Path.basename(dir) == "worktrees", do: Path.dirname(dir), else: dir
    tag = Base.encode32(:crypto.strong_rand_bytes(5), case: :lower, padding: false)
    Path.join(dir, ".loopyard-before-#{tag}")
  end

  # What was there before the move, back where it was.
  defp restored(before) do
    for [aside, path] <- before, match?({:ok, _}, File.lstat(aside)) do
      # Someone put something there since: that stays, and this beside it.
      if match?({:ok, _}, File.lstat(path)),
        do:
          File.rename(
            aside,
            Path.join(Path.dirname(path), free_name(Path.dirname(path), Path.basename(path)))
          ),
        else: File.rename(aside, path)
    end

    :ok
  end

  # The folder the agent left here is only ever replaced as it was left, and
  # only if nothing else keeps it there (`Source.stays/3`).
  defp as_left!(%{over: over, dir: dir} = place) do
    case Source.stays(%{"path" => dir, "part" => over}, place[:others] || []) do
      [] -> :ok
      # It was removed since: its place is free.
      [%{"why" => "gone"}] -> :ok
      [stays] -> in_use!(dir, stays)
    end
  end

  defp as_left!(_place), do: :ok

  defp as_left!(_place, []), do: :ok

  defp as_left!(%{dir: dir}, names),
    do: in_use!(dir, %{"why" => "changed", "names" => names || ["it"]})

  defp in_use!(dir, %{"why" => why, "names" => names}) do
    named = Enum.join(names, ", ")

    throw(
      {:stop,
       case why do
         "changed" -> "#{dir} changed there since the agent left it (#{hd(names)})."
         "agents" -> "#{dir} is not only this agent's there: #{named} also works in it."
         "worktrees" -> "Other worktrees there belong to the repository in #{dir} (#{named})."
         "left" -> "#{dir} there holds what could not be carried (#{named})."
         "locked" -> "Git was told to keep the worktree at #{dir}."
         "root" -> "#{dir} is a folder agents start in there, or holds one."
         _ -> "#{dir} is there already and holds something."
       end}
    )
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
  is written into), `"held"` (parts that are whole and wait for the rest, a
  map each), `"putting"` (the folders about to be renamed, `[from, to]`),
  `"placed"` (what it put in place), `"refs"` (branches it changed),
  `"parents"` (folders it made above those on the way), `"before"` (what was
  in their place, `[put aside at, was at]`), `"overs"` (the parts sent from
  here before whose folders these take the place of) and `"answer"` (what `commit/2`
  said once everything was in place).
  """
  def note(move, key, paths), do: noted(move, %{key => paths})

  defp noted(move, more) when is_binary(move) do
    locked(move, fn -> put_down(move, more) end)
  end

  defp put_down(move, more),
    do: write(move, Map.merge(listed(move), more, fn _key, had, new -> Enum.uniq(had ++ new) end))

  # A part begins to arrive in `temp`, or goes on doing so.
  defp arriving(move, temp, made) do
    locked(move, fn ->
      listed = listed(move)

      # Asked for again somewhere else on this machine: not from there.
      {elsewhere, temps} =
        Enum.split_with(
          listed["temps"],
          &(&1 != temp and Path.basename(&1) == Path.basename(temp))
        )

      Enum.each(elsewhere, &Away.take(&1, listed["parents"]))

      write(
        move,
        Map.merge(listed, %{
          "temps" => Enum.uniq(temps ++ [temp]),
          "parents" => Enum.uniq(listed["parents"] ++ made),
          "answer" => nil
        })
      )
    end)
  end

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

  # In one step: a runner that stops meanwhile has the one before.
  defp write(move, listed) do
    file = ledger(move)
    File.mkdir_p!(Path.dirname(file))
    File.write!(file <> ".part", JSON.encode!(listed))
    File.rename!(file <> ".part", file)
  end

  # One at a time for each move: a part that has just come, the parts put in
  # place, and all of it taken away again can each be asked for while
  # another is at it.
  defp locked(move, fun), do: :global.trans({{__MODULE__, move}, self()}, fun, [node()])

  @doc """
  Run `fun` while no other move puts folders in their places here or takes
  them out again, and no folder that was left is taken away
  (`LoopyardRunner.Pack.Source.remove/1`). For renames, not for anything
  that takes long. Never asked for by who has it.
  """
  def placing(fun), do: :global.trans({{__MODULE__, :placing}, self()}, fun, [node()])

  @doc "Where moves that are not settled have put something here, or are about to."
  def placed do
    for file <- Path.wildcard(Path.join([LoopyardRunner.state_dir(), "moves", "*.json"])),
        listed = listed(Path.basename(file, ".json")),
        path <- listed["placed"] ++ Enum.map(listed["putting"], &List.last/1),
        do: path
  end

  @lists ~w(temps held putting placed refs parents before overs)

  defp listed(move) do
    map =
      with {:ok, text} <- File.read(ledger(move)), {:ok, %{} = map} <- JSON.decode(text) do
        map
      else
        _ -> %{}
      end

    @lists |> Map.new(&{&1, List.wrap(map[&1])}) |> Map.put("answer", map["answer"])
  end

  @doc """
  What moves have here that are not going on. As the runner starts, and now
  and then after: what arrived for a move stays for a day after any of it
  last came, for the move to go on, and then goes. One that was being put in
  place when the runner stopped is taken out of its place again, and waits
  as it did.

  With `wait: ms` (the machine was taken away, and the runner is about to
  stop for good) all of it goes, however new, waited for that long at most.
  """
  def sweep(opts \\ []) do
    all? = opts[:wait] != nil
    if all?, do: stop(fn _any -> true end)
    placing(&Source.put_all_back/0)
    Away.sweep()

    busy =
      Registry.select(LoopyardRunner.Registry, [{{{:pack, :_}, :_, :"$1"}, [], [:"$1"]}])
      |> Enum.map(& &1[:move])

    for file <- Path.wildcard(Path.join([LoopyardRunner.state_dir(), "moves", "*.json"])),
        move = Path.basename(file, ".json"),
        move not in busy,
        do: locked(move, fn -> swept(move, all? or old?(file)) end)

    __MODULE__.Git.sweep()
    if all?, do: Away.wait(opts[:wait]), else: :ok
  end

  defp swept(move, over?) do
    listed = listed(move)

    cond do
      # In place, all of it: only the mothership may say otherwise.
      listed["answer"] != nil -> :ok
      # It was being put in place, and what was there is still aside.
      listed["before"] != [] and not over? -> put_back(move)
      # So is this one, from a runner before `"answer"`.
      listed["placed"] != [] and listed["putting"] == [] -> :ok
      over? -> discarded(move)
      listed["putting"] != [] -> put_back(move)
      true -> :ok
    end
  end

  defp old?(file) do
    case File.stat(file, time: :posix) do
      {:ok, %{mtime: at}} -> System.os_time(:second) - at > @keep_s
      _ -> false
    end
  end

  # Deepest first, and only those with nothing in them.
  defp rmdirs(parents),
    do: for(path <- Enum.sort_by(parents, &(-byte_size(&1))), do: File.rmdir(path))

  @doc """
  Take away again everything move `move` has here, in place or not, and
  nothing else: it is not going on. A folder it made above goes only if
  nothing else is in it by then. A part still being written is stopped
  first. All of it is gone from where it was when this answers;
  a large folder is then still being removed (`LoopyardRunner.Pack.Away`).
  """
  def discard(move) when is_binary(move) do
    stop(&(&1.move == move))
    locked(move, fn -> discarded(move) end)
  end

  defp discarded(move), do: placing(fn -> taken_away(move) end)

  defp taken_away(move) do
    %{"placed" => placed, "parents" => parents, "temps" => temps, "refs" => refs} =
      listed = listed(move)

    placed = Enum.uniq(placed ++ for([_temp, dir] <- renamed(listed), do: dir))
    Enum.each(temps ++ placed, &Away.take(&1, parents))
    # A worktree it joined to a repository here: the branch as it was.
    __MODULE__.Git.undo(%{placed: [], refs: refs})
    restored(listed["before"])
    rmdirs(parents)
    File.rm(ledger(move))
    %{"ok" => true, "removed" => length(placed)}
  end

  # The folders of `"putting"` that did get their place: one is only ever
  # renamed, so it is there when it is no longer where it waited.
  defp renamed(listed) do
    for [temp, dir] <- listed["putting"],
        not match?({:ok, _}, File.lstat(temp)),
        match?({:ok, _}, File.lstat(dir)),
        do: [temp, dir]
  end

  # Not all of it could be put in place, so none of it is: each folder is
  # where it waited again. (The next try sends what joining a repository or
  # a new path changed in it.)
  defp put_back(move), do: placing(fn -> taken_out(move) end)

  defp taken_out(move) do
    listed = listed(move)
    renamed = renamed(listed)
    for [temp, dir] <- renamed, do: File.rename(dir, temp)
    placed = listed["placed"] -- for([_temp, dir] <- renamed, do: dir)
    Enum.each(placed, &Away.take(&1, listed["parents"]))
    __MODULE__.Git.undo(%{placed: [], refs: listed["refs"]})
    restored(listed["before"])

    gone = %{
      "putting" => [],
      "placed" => [],
      "refs" => [],
      "before" => [],
      "overs" => [],
      "answer" => nil
    }

    write(move, Map.merge(listed, gone))
  end

  @doc """
  Put in place, together, every part of move `move` that waits here
  (`unpack/5`). `units` is what the mothership saw arrive: for each part its
  id and the files, bytes and hash it was told. Every part must be here, be
  the one that was sent, and still lie on the disk as it was written; only
  then is any of them moved to where it goes. If one cannot be, none is: a
  move is here whole or not at all. Asked again once it is done, it says
  the same again.

  `others` is where other agents here work by now: a folder the agent left is
  not replaced under one of them. `"again"` in the answer says that sending
  what is missing would help.
  """
  def commit(move, units, others \\ []) when is_binary(move) and is_list(units) do
    locked(move, fn ->
      listed = listed(move)
      listed["answer"] || committed(move, units, listed["held"], others)
    end)
  end

  defp committed(move, units, held, others) do
    parts =
      for unit <- units do
        part = ready!(unit, Enum.find(held, &(&1["id"] == unit["id"])))
        Map.put(part, "others", others)
      end

    placing(fn -> all_put(move, parts) end)
  catch
    {:again, text} ->
      %{"ok" => false, "why" => text, "again" => true}

    {:stop, text} ->
      put_back(move)
      %{"ok" => false, "why" => text}

    :error, error ->
      Logger.error("pack: placing failed: " <> Exception.format(:error, error, __STACKTRACE__))
      put_back(move)
      %{"ok" => false, "why" => "It could not be put in place."}
  end

  defp all_put(move, parts) do
    for %{"how" => "new", "dir" => dir} = part <- parts,
        part["over"] == nil and taken?(dir),
        do: throw({:stop, "#{dir} is there already and holds something."})

    put_down(move, %{
      "overs" => for(%{"over" => over} <- parts, is_binary(over), do: over),
      "putting" => for(%{"how" => "new"} = part <- parts, do: [part["temp"], part["dir"]])
    })

    beside = Enum.flat_map(parts, &put_one(move, &1))
    answer = %{"ok" => true, "parts" => length(parts), "beside" => beside}
    write(move, Map.merge(listed(move), %{"held" => [], "answer" => answer}))
    answer
  end

  defp ready!(unit, part) do
    cond do
      part == nil ->
        throw({:again, "A part of it is not here (#{what(unit)})."})

      Map.take(part, ~w(files bytes sha)) != Map.take(unit, ~w(files bytes sha)) ->
        throw({:again, "A part of it is not what was sent (#{what(unit)})."})

      elem(Receiver.seal(driver(), part["temp"]), 1) != part["seal"] ->
        throw(
          {:again,
           "What was written is not all there: something changed it before it was put in place (#{what(unit)})."}
        )

      true ->
        part
    end
  end

  defp put_one(move, part) do
    place = %{
      move: move,
      over: part["over"],
      others: part["others"],
      dir: part["dir"],
      how: String.to_existing_atom(part["how"]),
      cwd: part["cwd"] && List.to_tuple(part["cwd"]),
      attach: part["attach"],
      mode: part["mode"]
    }

    note = fn placed ->
      put_down(move, %{
        "placed" => placed.placed,
        "refs" => placed[:refs] || [],
        "parents" => placed[:parents] || []
      })
    end

    placed = put(place, part["temp"], note)
    note.(placed)
    placed.beside
  end

  defp what(%{"what" => what}) when is_binary(what), do: what
  defp what(unit), do: to_string(unit["id"])

  @doc """
  The move finished: forget what it placed, and nothing it wrote on the way,
  nor what it put aside, stays.
  """
  def settle(move) when is_binary(move) do
    locked(move, fn ->
      listed = listed(move)
      Enum.each(listed["temps"], &Away.take(&1, listed["parents"]))
      for [aside, _was] <- listed["before"], do: Away.take(aside)
      # What was left there is not what is there now, however alike.
      Source.forget(%{"parts" => listed["overs"]})
      File.rm(ledger(move))
    end)

    %{"ok" => true}
  end

  @doc "How many bytes of move `move` are here already, whole or not."
  def arrived(move) when is_binary(move) do
    Enum.sum(
      for temp <- listed(move)["temps"], File.dir?(temp) do
        case size(driver(), [{:tree, "", [{temp, []}], %{}}]) do
          {:ok, %{"bytes" => bytes}} -> bytes
          _ -> 0
        end
      end
    )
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

  # The folder a move left here (`LoopyardRunner.Pack.Source`).
  def ask("source", params), do: Source.look(params)
  def ask("source_remove", params), do: Source.remove(params)
  def ask("source_there", params), do: Source.there(params)
  def ask("source_forget", params), do: Source.forget(params)

  def ask("repo", params), do: __MODULE__.Git.find(params)
  def ask("lacking", params), do: __MODULE__.Git.lacking(params)

  def ask("place", %{"move" => move, "units" => units} = params)
      when is_binary(move) and is_list(units),
      do: commit(move, units, List.wrap(params["others"]))

  def ask(_op, _params), do: %{"ok" => false, "why" => "not understood"}
end
