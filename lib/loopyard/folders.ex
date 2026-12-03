defmodule Loopyard.Folders do
  @moduledoc """
  Finding a folder on the machine Loopyard runs on: searched for by a few
  letters, continued from a path, or chosen one screen at a time, so a path
  does not have to be typed out on a phone. Only names of directories are returned, never
  file contents, and only to the owner's own pages.
  """

  @limit 14

  @doc """
  Directories that continue what has been typed so far, written with `~`.
  The ones changed most recently come first: in a home folder those are the
  ones being worked in, and an alphabetical list cut short never reaches them.
  """
  def suggest(typed) when is_binary(typed) do
    home = System.user_home() || "/"
    typed = if String.trim(typed) == "", do: "~/", else: String.trim(typed)
    full = Loopyard.Claude.expand(typed, home)

    {dir, prefix} =
      if String.ends_with?(full, "/") or File.dir?(full),
        do: {full, ""},
        else: {Path.dirname(full), Path.basename(full)}

    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.filter(
          &(not String.starts_with?(&1, ".") and
              String.starts_with?(String.downcase(&1), String.downcase(prefix)))
        )
        |> Enum.map(&Path.join(dir, &1))
        |> Enum.flat_map(fn path ->
          case File.stat(path, time: :posix) do
            {:ok, %File.Stat{type: :directory, mtime: mtime}} -> [{path, mtime}]
            _ -> []
          end
        end)
        |> Enum.sort_by(fn {path, mtime} -> {-mtime, String.downcase(path)} end)
        |> Enum.take(@limit)
        |> Enum.map(fn {path, _mtime} -> tilde(path, home) end)

      _ ->
        []
    end
  end

  # Folders that are never where someone works; walking into them only makes
  # the search slow and its answers noise.
  @skip ~w(node_modules deps _build vendor target dist build tmp Library Applications Music Movies Pictures Public)
  @depth 3
  @fresh_ms 30_000
  # Few enough to take in at a glance and to leave the rest of the form in view.
  @found 8

  @doc """
  Folders for what has been typed, best first, written with `~`.

  Something that reads as a path (`~/Pro`, `/tmp/`) is continued, as
  `suggest/1` does. Anything else is searched for among the folders up to
  three levels under the home folder: every word has to be somewhere in the
  path, a folder whose own name matches comes before one that merely lies
  under a match, a project (a git checkout) before a plain folder, shallow
  before deep, recently changed before old. What is inside a project is not
  searched: an agent starts at its top.
  """
  def search(typed, home \\ System.user_home() || "/") when is_binary(typed) do
    typed = String.trim(typed)

    if typed == "" or String.starts_with?(typed, ["~", "/"]) do
      suggest(typed)
    else
      words = typed |> String.downcase() |> String.split()

      home
      |> index()
      |> Enum.flat_map(fn {path, rel, name, depth, mtime, project?} ->
        if Enum.all?(words, &String.contains?(rel, &1)),
          do: [{{rank(name, words), not project?, depth, -mtime}, path}],
          else: []
      end)
      |> Enum.sort()
      |> Enum.take(@found)
      |> Enum.map(fn {_score, path} -> tilde(path, home) end)
    end
  end

  defp rank(name, words) do
    cond do
      name in words -> 0
      Enum.any?(words, &String.starts_with?(name, &1)) -> 1
      Enum.any?(words, &String.contains?(name, &1)) -> 2
      true -> 3
    end
  end

  @doc "The folders directly inside `dir`, by name. For choosing one screen at a time."
  def inside(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        names
        |> Enum.reject(&String.starts_with?(&1, "."))
        |> Enum.filter(&File.dir?(Path.join(dir, &1)))
        |> Enum.sort_by(&String.downcase/1)

      _ ->
        []
    end
  end

  # Every folder under the home folder, walked once and kept for half a
  # minute. A search during a later walk is answered from the list before it.
  defp index(home) do
    key = {__MODULE__, home}
    now = System.monotonic_time(:millisecond)

    case :persistent_term.get(key, nil) do
      {at, entries} when now - at < @fresh_ms ->
        entries

      {_at, entries} ->
        :persistent_term.put(key, {now, entries})
        Task.start(fn -> :persistent_term.put(key, {now, walk(home)}) end)
        entries

      nil ->
        entries = walk(home)
        :persistent_term.put(key, {now, entries})
        entries
    end
  end

  defp walk(home), do: walk(home, home, 1, [])

  defp walk(dir, home, depth, found) do
    case File.ls(dir) do
      {:ok, names} ->
        Enum.reduce(names, found, fn name, found ->
          path = Path.join(dir, name)

          with false <- String.starts_with?(name, ".") or name in @skip,
               {:ok, %File.Stat{type: :directory, mtime: mtime}} <- File.lstat(path, time: :posix) do
            rel = path |> String.trim_leading(home) |> String.downcase()
            project? = File.exists?(Path.join(path, ".git"))
            found = [{path, rel, String.downcase(name), depth, mtime, project?} | found]

            if depth < @depth and not project?,
              do: walk(path, home, depth + 1, found),
              else: found
          else
            _ -> found
          end
        end)

      _ ->
        found
    end
  end

  @doc "A path as a person writes it: under the home folder it starts with `~`."
  def tilde(path, home \\ System.user_home() || "/") do
    if String.starts_with?(path, home <> "/"),
      do: "~" <> String.trim_leading(path, home),
      else: path
  end
end
