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
    * `"agents"`: another agent works in it;
    * `"worktrees"`: worktrees elsewhere on this machine hang off a
      repository in it;
    * `"locked"`: a worktree git was told to keep;
    * `"root"`: it is, or holds, a folder agents may start in, or the home
      folder;
    * `"unknown"`: there is no list of what was sent;
    * `"gone"`: it is not there any more.

  `look/1` goes by names, kinds, modes, sizes and times. `remove/1` reads
  every file again as well, and only then takes the folder away
  (`LoopyardRunner.Pack.Away`). A worktree's own folder in its repository
  goes with it, as `git worktree remove` does it; its branch stays.

  When the agent comes back, the same folder is what it is put together
  from (`seeds/1`), so that only what differs is sent.
  """

  alias LoopyardRunner.{Pack, Roots}
  alias LoopyardRunner.Pack.{Away, Receiver}

  @named 5

  # --- what was sent ---

  @doc "Write down what was packed of `unit`, as part `part`. Only folders are ever removed."
  def sent(part, %{"kind" => "folder", "path" => path}, list, left) when is_binary(part) do
    file = file(part)
    File.mkdir_p!(Path.dirname(file))
    own = with {own, _common} <- Pack.worktree(path), do: own

    kept = %{
      path: path,
      left: left,
      entries: for(entry <- list, kept = entry(entry, own), into: %{}, do: kept)
    }

    File.write!(file <> ".part", :erlang.term_to_binary(kept, compressed: 1))
    File.rename!(file <> ".part", file)
    :ok
  end

  def sent(_part, _unit, _list, _left), do: :ok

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

  # --- is it still what was sent? ---

  @doc """
  What is not as it was sent in the folder at `path`: `[]`, or some of the
  names, or nil when there is no list to go by. `read?`: every file is read.
  """
  def changed(part, path, read? \\ false) do
    with %{path: ^path, entries: was} <- kept(part) do
      {now, differing} =
        Pack.walk(Pack.driver(), sources(path), {0, []}, fn entry, {n, differing} ->
          name = elem(entry, 1)

          cond do
            noise?(name) or passed_over?(entry, path) -> {n, differing}
            same?(was[name], entry, read?) -> {n + 1, differing}
            true -> {n + if(was[name], do: 1, else: 0), [name | differing]}
          end
        end)

      count = Enum.count(was, fn {name, _} -> not noise?(name) end)
      gone = if now < count, do: missing(was, path), else: []
      Enum.reverse(differing) ++ gone
    else
      _ -> nil
    end
  catch
    {:stop, text} -> [text]
  end

  # Finder writes these as a person looks at a folder.
  defp noise?(name), do: Path.basename(name) == ".DS_Store"

  defp sources(path), do: Pack.own(path)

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
      (not read? or Receiver.hash(from) == sha)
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

  # --- why it stays ---

  @doc """
  Why each folder of `"folders"` (`%{"path", "part"}`) stays: `%{"ok" =>
  true, "stays" => [%{"path", "why", "names"}]}`. `"others"` are the places
  other agents on this machine work in (`[name, path]`).
  """
  def look(%{"folders" => folders} = params) when is_list(folders) do
    others = List.wrap(params["others"])
    %{"ok" => true, "stays" => Enum.flat_map(folders, &stays(&1, others, false))}
  end

  def look(_params), do: %{"ok" => false, "why" => "not understood"}

  @doc """
  Take the folders away, all of them or none: `%{"ok" => true, "removed" =>
  n}`, or the same as `look/1` when something says one of them stays.
  """
  def remove(%{"folders" => folders} = params) when is_list(folders) do
    others = List.wrap(params["others"])

    case Enum.flat_map(folders, &stays(&1, others, true))
         |> Enum.reject(&(&1["why"] == "gone")) do
      [] ->
        there = Enum.filter(folders, &File.dir?(&1["path"]))
        Enum.each(there, &take/1)
        forget(%{"parts" => Enum.map(folders, & &1["part"])})
        %{"ok" => true, "removed" => length(there)}

      stays ->
        %{"ok" => true, "stays" => stays}
    end
  end

  def remove(_params), do: %{"ok" => false, "why" => "not understood"}

  defp take(%{"path" => path}) do
    own = with {own, _common} <- Pack.worktree(path), do: own
    Away.take(path)
    if is_binary(own), do: File.rm_rf(own)
  end

  defp stays(%{"path" => path, "part" => part}, others, read?)
       when is_binary(path) and is_binary(part) do
    said = fn why, names -> [%{"path" => path, "why" => why, "names" => some(names)}] end
    own = with {own, _common} <- Pack.worktree(path), do: own
    working = for [name, at] <- others, Roots.within?(Roots.real(at), path), uniq: true, do: name

    cond do
      not match?({:ok, %{type: :directory}}, File.lstat(path)) -> said.("gone", [])
      root?(path) -> said.("root", [])
      working != [] -> said.("agents", working)
      is_binary(own) and File.exists?(Path.join(own, "locked")) -> said.("locked", [])
      true -> as_sent(part, path, read?, said)
    end
  end

  defp stays(_folder, _others, _read?), do: [%{"path" => nil, "why" => "unknown", "names" => []}]

  defp as_sent(part, path, read?, said) do
    kept = kept(part)
    left = (kept && kept.left) || []

    case kept && hanging(path, kept) do
      nil -> said.("unknown", [])
      [_ | _] = trees -> said.("worktrees", trees)
      [] when left != [] -> said.("left", left)
      [] -> with_changes(changed(part, path, read?), said)
    end
  end

  defp with_changes([], _said), do: []
  defp with_changes(nil, said), do: said.("unknown", [])
  defp with_changes(names, said), do: said.("changed", names)

  defp some(names), do: names |> Enum.take(@named) |> Enum.map(&String.slice(&1, 0, 300))

  # Removing it would take away where agents start, or everything a person has.
  defp root?(path) do
    kept = [System.user_home() | LoopyardRunner.roots() || []]
    Enum.any?(kept, &(is_binary(&1) and Roots.within?(Roots.real(&1), path)))
  end

  # The worktrees elsewhere of every repository in the folder: git writes
  # where each is into the repository's `worktrees/<name>/gitdir`.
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
             tree = text |> String.trim() |> Path.dirname(),
             false <- Roots.within?(Roots.real(tree), path),
             true <- File.exists?(tree) or File.exists?(Path.join(Path.dirname(file), "locked")) do
          [tree]
        else
          _ -> []
        end
      end)
    end
  end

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
