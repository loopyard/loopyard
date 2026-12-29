defmodule LoopyardRunner.Pack.Source do
  @moduledoc """
  The folder a move left where it came from: kept, looked at again, and
  removed only when nothing says it should stay.

  As a folder is packed, the list its sender made of it is written down
  (`sent/4`, `moves/sent/<part>` in the runner's folder). That list is what
  says later whether the folder is still what was sent. `look/1` answers,
  for each folder, why it stays:

    * `"changed"`: something in it is not as it was sent, by name;
    * `"left"`: what the pack could not carry (a pipe, a socket);
    * `"agents"`: another agent works in it, by its record or because a
      process of its runs there;
    * `"worktrees"`: worktrees elsewhere on this machine hang off a
      repository in it;
    * `"locked"`: a worktree git was told to keep;
    * `"root"`: it is, or holds, a folder agents may start in, or the home
      folder;
    * `"unknown"`: there is no list of what was sent;
    * `"moving"`: a move has just put something there (only `remove/1`);
    * `"fixed"`: it could not be moved out of the way (only `remove/1`);
    * `"gone"`: it is not there any more.

  `look/1` goes by names, kinds, modes, sizes and times, and reads each file
  touched in any way since it was sent (the system says when, whatever time
  the file itself was given). With `"read"` it reads every file.

  `remove/1` is quick, so that what it goes by still holds when it is done:
  whoever asks has had every file read first. It puts the folder out of the
  way under another name, looks at it there, where nobody comes by it any
  more, and only then takes it away (`LoopyardRunner.Pack.Away`); if
  anything says it should stay it is put back. Nothing a move puts in place
  comes in between (`LoopyardRunner.Pack.placing/1`). A worktree's own
  folder in its repository goes with it, as `git worktree remove` does it;
  its branch stays.

  When the agent comes back, the same folder is what it is put together
  from (`seeds/1`), so that only what differs is sent, and its place is
  taken under the same rules as `look/1` says (`stays/3`).
  """

  alias LoopyardRunner.{Pack, Roots}

  require Logger
  alias LoopyardRunner.Pack.{Away, Receiver, Sender}

  @named 5

  # --- what was sent ---

  @doc """
  Write down what was packed of `unit`, as part `part`, listed from `at` on
  (seconds). Only folders are ever removed. All of it has been sent by now:
  a list that cannot be written (a full disk) is no reason for the move to
  fail, and a folder without one stays.
  """
  def sent(part, unit, list, left, at \\ System.os_time(:second))

  def sent(part, %{"kind" => "folder", "path" => path}, list, left, at) when is_binary(part) do
    write(part, path, list, left, at)
  rescue
    error ->
      Logger.warning("pack: what was sent was not written down: #{Exception.message(error)}")
      # One from an earlier try says something else.
      File.rm(file(part))
      File.rm(file(part) <> ".part")
      :ok
  end

  def sent(_part, _unit, _list, _left, _at), do: :ok

  defp write(part, path, list, left, at) do
    file = file(part)
    File.mkdir_p!(Path.dirname(file))
    own = with {own, _common} <- Pack.worktree(path), do: own

    kept = %{
      path: path,
      at: at,
      left: left,
      entries: for(entry <- list, kept = entry(entry, own), into: %{}, do: kept)
    }

    File.write!(file <> ".part", :erlang.term_to_binary(kept, compressed: 1))
    File.rename!(file <> ".part", file)
    :ok
  end

  # Of a worktree, what is its own: the repository it is of stays, and goes
  # on changing.
  defp entry({:file, ".git/" <> _ = name, stat, from, sha}, own) when is_binary(own) do
    if is_binary(from) and String.starts_with?(from, own <> "/"),
      do: {name, {:file, stat.mode, stat.mtime, stat.size, sha}}
  end

  defp entry({:dir, ".git", _stat}, own) when is_binary(own), do: nil
  defp entry({:dir, ".git/" <> _, _stat}, own) when is_binary(own), do: nil
  defp entry({:link, ".git/" <> _, _target, _stat}, own) when is_binary(own), do: nil

  defp entry({:file, name, stat, _from, sha}, _own),
    do: {name, {:file, stat.mode, stat.mtime, stat.size, sha}}

  defp entry({:dir, name, stat}, _own), do: {name, {:dir, stat.mode}}
  defp entry({:link, name, target, _stat}, _own), do: {name, {:link, target}}

  defp kept(part) do
    with {:ok, bytes} <- File.read(file(part)),
         do: :erlang.binary_to_term(bytes),
         else: (_ -> nil)
  end

  @doc "Forget what was sent for a move (`\"move\"`) or for parts of one (`\"parts\"`)."
  def forget(%{"move" => move}) when is_binary(move) do
    for file <- Path.wildcard(Path.join(dir(), safe(move) <> "-*")), do: File.rm(file)
    %{"ok" => true}
  end

  def forget(%{"parts" => parts}) when is_list(parts) do
    for part <- parts, is_binary(part), do: File.rm(file(part))
    %{"ok" => true}
  end

  # Sent by a runner from before the lists, or it could not be written down:
  # what was sent is known all the same by the hash the server was told of
  # all of it (`"sha"`). If that is what the folder would be sent as now, it
  # is what was sent, and is written down after all.
  defp made_up(%{"path" => path, "part" => part, "sha" => sha}) when is_binary(sha) do
    at = System.os_time(:second)

    with {:ok, sources} <- Pack.sources(%{"kind" => "folder", "path" => path}),
         {list, left, now} <- Sender.listed(Pack.driver(), sources),
         true <- Base.encode16(now, case: :lower) == sha do
      sent(part, %{"kind" => "folder", "path" => path}, list, left, at)
      kept(part)
    else
      _ -> nil
    end
  catch
    {:stop, _text} -> nil
  end

  defp made_up(_folder), do: nil

  # --- is it still what was sent? ---

  @doc """
  What is not as it was sent in the folder at `path`: `[]`, or some of the
  names, or nil when there is no list to go by. `read: true`: every file is
  read. `at`: where that folder is for the moment.
  """
  def changed(part, path, opts \\ []) do
    at = opts[:at] || path

    with %{path: ^path, entries: was} = kept <- kept(part) do
      read? = &(opts[:read] == true or touched?(&1, kept[:at]))

      {now, differing} =
        Pack.walk(Pack.driver(), Pack.own(at), {0, []}, fn entry, {n, differing} ->
          name = elem(entry, 1)

          cond do
            noise?(name) or passed_over?(entry, at) -> {n, differing}
            same?(was[name], entry, read?) -> {n + 1, differing}
            true -> {n + if(was[name], do: 1, else: 0), [name | differing]}
          end
        end)

      count = Enum.count(was, fn {name, _} -> not noise?(name) end)
      gone = if now < count, do: missing(was, at), else: []
      Enum.reverse(differing) ++ gone
    else
      _ -> nil
    end
  catch
    {:stop, text} -> [text]
  end

  # Finder writes these as a person looks at a folder.
  defp noise?(name), do: Path.basename(name) == ".DS_Store"

  # Nobody sets this time: it is when the system last saw the file change.
  # In the same second is not known to be before.
  defp touched?(_file, nil), do: false

  defp touched?(file, since) do
    case File.lstat(file, time: :posix) do
      {:ok, %{ctime: at}} -> at >= since
      _ -> true
    end
  end

  # A worktree's git folder is put together: its folders and links are nobody's.
  defp passed_over?({:file, _, _, _}, _path), do: false
  defp passed_over?({:left, _}, _path), do: false

  defp passed_over?(entry, path) do
    name = elem(entry, 1)

    (name == ".git" or String.starts_with?(name, ".git/")) and
      not File.dir?(Path.join(path, ".git"))
  end

  defp same?({:file, mode, mtime, size, sha}, {:file, _, stat, from}, read?) do
    {stat.mode, stat.mtime, stat.size} == {mode, mtime, size} and
      (not read?.(from) or Receiver.hash(from) == sha)
  end

  defp same?({:dir, mode}, {:dir, _, stat}, _read?), do: stat.mode == mode
  defp same?({:link, target}, {:link, _, target, _}, _read?), do: true
  defp same?(_was, _is, _read?), do: false

  defp missing(was, path) do
    own = with {own, _} <- Pack.worktree(path), do: own

    for {name, _} <- Enum.sort(was),
        not noise?(name),
        at = where(name, path, own),
        not match?({:ok, _}, File.lstat(at)),
        do: name
  end

  defp where(".git/" <> rest, _path, own) when is_binary(own), do: Path.join(own, rest)
  defp where(name, path, _own), do: Path.join(path, name)

  @doc """
  Which of the folders `"paths"` are here and hold something: what a move
  brought, as its other machine wants to know before it lets go of its own.
  """
  def there(%{"paths" => paths}) when is_list(paths),
    do: %{"ok" => true, "there" => Enum.filter(paths, &(is_binary(&1) and holds?(&1)))}

  def there(_params), do: %{"ok" => false, "why" => "not understood"}

  defp holds?(path), do: match?({:ok, [_ | _]}, File.ls(path))

  # --- why it stays ---

  @doc """
  Why each folder of `"folders"` (`%{"path", "part"}`) stays: `%{"ok" =>
  true, "stays" => [%{"path", "why", "names"}]}`. `"others"` are the places
  other agents on this machine work in (`[name, path]`). `"read"`: every
  file is read.
  """
  def look(%{"folders" => folders} = params) when is_list(folders) do
    others = List.wrap(params["others"])
    %{"ok" => true, "stays" => Enum.flat_map(folders, &stays(&1, others, read: params["read"]))}
  end

  def look(_params), do: %{"ok" => false, "why" => "not understood"}

  @doc """
  Take the folders away, all of them or none: `%{"ok" => true, "removed" =>
  n}`, or the same as `look/1` when something says one of them stays.
  """
  def remove(%{"folders" => folders} = params) when is_list(folders),
    do: Pack.placing(fn -> removed(folders, List.wrap(params["others"])) end)

  def remove(_params), do: %{"ok" => false, "why" => "not understood"}

  defp removed(folders, others) do
    placed = Pack.placed()

    held =
      Enum.flat_map(folders, fn folder ->
        if Enum.any?(placed, &same_folder?(&1, folder["path"])),
          do: said(folder["path"], "moving", []),
          else: held(folder, others)
      end)

    case Enum.reject(held, &(&1["why"] == "gone")) do
      [] -> folders |> Enum.filter(&File.dir?(&1["path"])) |> taken(folders)
      stays -> %{"ok" => true, "stays" => stays}
    end
  end

  # Each out of the way first, so that what is looked at is what goes.
  defp taken(there, folders) do
    asides = for %{"path" => path} = folder <- there, do: {folder, put_aside(path)}

    stays =
      Enum.flat_map(asides, fn
        {%{"path" => path}, nil} ->
          said(path, "fixed", [])

        {%{"path" => path, "part" => part}, aside} ->
          case changed(part, path, at: aside) do
            [] -> path |> running() |> working(path)
            names -> with_changes(names, path)
          end
      end)

    if stays == [] do
      for {_folder, aside} <- asides do
        own = with {own, _common} <- Pack.worktree(aside), do: own
        Away.take(aside)
        if is_binary(own), do: File.rm_rf(own)
        File.rm(note(aside))
      end

      forget(%{"parts" => Enum.map(folders, & &1["part"])})
      %{"ok" => true, "removed" => length(there)}
    else
      for {%{"path" => path}, aside} <- asides, aside, do: put_back(aside, path)
      %{"ok" => true, "stays" => stays}
    end
  end

  @doc "Why the folder at `path`, sent as `part`, stays: `[]`, or `[%{\"path\", \"why\", \"names\"}]`."
  def stays(folder, others, opts \\ [])

  def stays(%{"path" => path, "part" => part} = folder, others, opts) do
    with [] <- held(folder, others), do: with_changes(changed(part, path, opts), path)
  end

  def stays(_folder, _others, _opts), do: said(nil, "unknown", [])

  # All that keeps it but what is in it.
  defp held(%{"path" => path, "part" => part} = folder, others)
       when is_binary(path) and is_binary(part) do
    own = with {own, _common} <- Pack.worktree(path), do: own
    named = for [name, at] <- others, is_binary(at), in?(at, path), uniq: true, do: name
    named = if named == [], do: running(path), else: named
    kept = kept(part) || made_up(folder)

    cond do
      not match?({:ok, %{type: :directory}}, File.lstat(path)) -> said(path, "gone", [])
      root?(path) -> said(path, "root", [])
      named != [] -> working(named, path)
      is_binary(own) and File.exists?(Path.join(own, "locked")) -> said(path, "locked", [])
      kept == nil or kept.path != path -> said(path, "unknown", [])
      (trees = hanging(path, kept)) != [] -> said(path, "worktrees", trees)
      kept.left != [] -> said(path, "left", kept.left)
      true -> []
    end
  end

  defp held(_folder, _others), do: said(nil, "unknown", [])

  # What runs here in the folder now, whatever the server knew when it asked.
  defp running(path) do
    if Enum.any?(LoopyardRunner.Procs.folders(), &(in?(&1, path) or written_in?(&1, path))),
      do: ["An agent that runs there"],
      else: []
  end

  defp working([], _path), do: []
  defp working(names, path), do: said(path, "agents", names)

  defp said(path, why, names), do: [%{"path" => path, "why" => why, "names" => some(names)}]

  defp with_changes([], _path), do: []
  defp with_changes(nil, path), do: said(path, "unknown", [])
  defp with_changes(names, path), do: said(path, "changed", names)

  defp some(names), do: names |> Enum.take(@named) |> Enum.map(&String.slice(&1, 0, 300))

  # Removing it would take away where agents start, or everything a person has.
  defp root?(path) do
    kept = [System.user_home() | LoopyardRunner.roots() || []]
    Enum.any?(kept, &(is_binary(&1) and in?(&1, path)))
  end

  # Whether `at` is the folder at `path` or in it. By the folders themselves:
  # a path can be written in more than one way (a link, other letters where
  # the disk takes them for the same).
  defp in?(at, path) do
    at = Roots.real(at)
    Roots.within?(at, path) or at |> above() |> Enum.any?(&same_folder?(&1, path))
  end

  defp above("/"), do: []
  defp above("."), do: []
  defp above(path), do: [path | above(Path.dirname(path))]

  defp same_folder?(a, b), do: a == b or (id(a) != nil and id(a) == id(b))

  defp id(path) do
    case File.stat(path) do
      {:ok, %{inode: inode, major_device: disk}} when inode > 0 -> {disk, inode}
      _ -> nil
    end
  end

  # For a folder that is out of the way, whose path is all there is.
  defp written_in?(at, path), do: Roots.within?(String.downcase(at), String.downcase(path))

  # The worktrees elsewhere of every repository in the folder: git writes
  # where each is into the repository's `worktrees/<name>/gitdir`, in full or
  # from there (`worktree.useRelativePaths`).
  defp hanging(path, kept) do
    if Pack.worktree(path) do
      []
    else
      for {name, _} <- kept.entries,
          Regex.match?(~r"(^|/)worktrees/[^/]+/gitdir\z", name) do
        Path.join(path, name)
      end
      |> Enum.concat(Path.wildcard(Path.join(path, ".git/worktrees/*/gitdir"), match_dot: true))
      |> Enum.uniq()
      |> Enum.flat_map(fn file ->
        with {:ok, text} <- File.read(file),
             tree = text |> String.trim() |> Path.expand(Path.dirname(file)) |> Path.dirname(),
             false <- in?(tree, path),
             true <- File.exists?(tree) or File.exists?(Path.join(Path.dirname(file), "locked")) do
          [tree]
        else
          _ -> []
        end
      end)
    end
  end

  # --- out of the way while it is looked at ---

  @checking ".loopyard-checking-"

  @doc """
  Rename the folder at `path` to a name nobody knows, beside where it was:
  that name, or nil when it cannot be. Written down first, so a runner that
  stops meanwhile puts it back as it starts (`put_all_back/0`).
  """
  def put_aside(path) do
    tag = Base.encode32(:crypto.strong_rand_bytes(10), case: :lower, padding: false)
    aside = Path.join(Path.dirname(path), @checking <> tag)
    File.mkdir_p!(Path.dirname(note(aside)))
    File.write!(note(aside), path)

    case File.rename(path, aside) do
      :ok ->
        aside

      {:error, _} ->
        File.rm(note(aside))
        nil
    end
  end

  # An empty folder there by now (something began to start in it) gives way.
  defp put_back(aside, path) do
    with {:error, _} <- File.rename(aside, path), do: File.rename(aside, free(path))
    File.rm(note(aside))
  end

  defp free(path, n \\ 2) do
    other = "#{path}-#{n}"
    if match?({:ok, _}, File.lstat(other)), do: free(path, n + 1), else: other
  end

  @doc "Every folder a runner that stopped had put out of the way, back where it was."
  def put_all_back do
    for note <- Path.wildcard(note(@checking <> "*"), match_dot: true),
        {:ok, path} <- [File.read(note)],
        aside = Path.join(Path.dirname(path), Path.basename(note)) do
      if match?({:ok, _}, File.lstat(aside)), do: put_back(aside, path), else: File.rm(note)
    end

    :ok
  end

  defp note(aside),
    do: Path.join([LoopyardRunner.state_dir(), "moves", "checking", Path.basename(aside)])

  # --- what is put together from it ---

  @doc """
  Where the files of a folder that is to take the place of the one at `path`
  can come from: `[{under what name, folder, :link | :copy}]`. Linked, a file
  takes no time and no room; only what goes away once the move is over is
  linked.
  """
  def seeds(path) do
    case Pack.worktree(path) do
      {own, common} -> [{".git", own, :link}, {".git", common, :copy}, {"", path, :link}]
      nil -> [{"", path, :link}]
    end
  end

  defp dir, do: Path.join([LoopyardRunner.state_dir(), "moves", "sent"])
  defp file(part), do: Path.join(dir(), safe(part))
  defp safe(id), do: String.replace(id, ~r/[^A-Za-z0-9_-]/, "")
end
