defmodule LoopyardRunner.Pack.Survey do
  @moduledoc """
  What a mothership asks a machine before a move, without changing
  anything: what an agent's folder holds and how big it is (`measure/1`,
  on the machine it is leaving), and whether there is a free place and
  room for it (`room/1`, on the machine it is going to).

  A folder an agent was started in is not always one project. One that is
  a repository or a worktree (or sits inside one, or holds none) is moved
  whole. One that holds several (an organisation's folder, with a
  repository and its worktrees side by side) is listed project by
  project: each folder directly in it, and each repository or worktree
  deeper down that the agent worked in (`"touched"`, paths from its
  record), with its size and whether the agent worked there.
  """

  alias LoopyardRunner.{Pack, Roots}

  @budget_ms 120_000

  def measure(%{"start" => start} = params) when is_binary(start) do
    driver = Pack.driver()
    start = Roots.real(start)

    cond do
      driver == nil ->
        no("unsupported")

      Roots.check(LoopyardRunner.roots(), start) != :ok ->
        no("outside")

      not File.dir?(start) ->
        no("missing")

      true ->
        deadline = System.monotonic_time(:millisecond) + (params["budget_ms"] || @budget_ms)
        touched = for p <- List.wrap(params["touched"]), is_binary(p), do: Roots.real(p)
        {base, prefix} = base(start)
        one? = prefix != "" or git(start) != nil or not holds_projects?(start)

        projects =
          if one?,
            do: [project(driver, base, ".", true, deadline)],
            else: projects(driver, start, touched, deadline)

        %{
          "ok" => true,
          "start" => start,
          "base" => base,
          "prefix" => prefix,
          "one" => one?,
          "projects" => projects,
          "loose" => if(one?, do: nothing(), else: sized(driver, [{:loose, start}], deadline)),
          "session" => unit(driver, params["session"], deadline),
          "attached" =>
            unit(
              driver,
              params["files"] && %{"kind" => "files", "owner" => params["files"]},
              deadline
            )
        }
    end
  end

  def measure(_params), do: no("not understood")

  defp no(why), do: %{"ok" => false, "why" => why}
  defp nothing, do: %{"files" => 0, "bytes" => 0}

  # A folder inside a repository travels with that repository: the folder
  # everything is relative to, and where the start folder is under it.
  defp base(start) do
    if git(start) do
      {start, ""}
    else
      case above(Path.dirname(start)) do
        nil -> {start, ""}
        top -> {top, Path.relative_to(start, top)}
      end
    end
  end

  defp above(dir) do
    cond do
      dir in ["/", "."] or Roots.check(LoopyardRunner.roots(), dir) != :ok -> nil
      git(dir) != nil -> dir
      true -> above(Path.dirname(dir))
    end
  end

  @doc "What git makes of a folder: `\"repository\"`, `\"worktree\"` (of one elsewhere) or nil."
  def git(dir) do
    case File.lstat(Path.join(dir, ".git")) do
      {:ok, %File.Stat{type: :directory}} ->
        "repository"

      {:ok, %File.Stat{type: :regular}} ->
        if Pack.worktree(dir), do: "worktree", else: "repository"

      _ ->
        nil
    end
  end

  # Whether any folder directly in it, or one below those, is a repository.
  defp holds_projects?(start) do
    Enum.any?(dirs(start), fn dir ->
      git(dir) != nil or Enum.any?(dirs(dir), &(git(&1) != nil))
    end)
  end

  defp dirs(dir) do
    case File.ls(dir) do
      {:ok, names} ->
        for name <- Enum.sort(names),
            path = Path.join(dir, name),
            match?({:ok, %File.Stat{type: :directory}}, File.lstat(path)),
            do: path

      _ ->
        []
    end
  end

  defp projects(driver, start, touched, deadline) do
    under = for p <- touched, Roots.within?(p, start), p != start, do: p
    roots = under |> Enum.map(&root(&1, start)) |> Enum.reject(&is_nil/1) |> Enum.uniq()
    tops = dirs(start)

    # What the agent worked in first: those must be measured.
    (roots ++ (tops -- roots))
    |> Enum.map(fn path ->
      project(driver, start, Path.relative_to(path, start), path in roots, deadline)
    end)
    |> Enum.sort_by(&{not &1["wrote"], &1["path"]})
  end

  # The project a path the agent touched belongs to: the nearest
  # repository or worktree at or above it, or else the folder directly in
  # the start folder. Nil for a file directly in the start folder.
  defp root(path, start) do
    dir = if File.dir?(path), do: path, else: Path.dirname(path)

    cond do
      dir == start -> nil
      found = nearest(dir, start) -> found
      true -> Path.join(start, dir |> Path.relative_to(start) |> Path.split() |> hd())
    end
  end

  defp nearest(dir, start) when dir == start, do: nil

  defp nearest(dir, start) do
    cond do
      not Roots.within?(dir, start) -> nil
      git(dir) != nil -> dir
      true -> nearest(Path.dirname(dir), start)
    end
  end

  defp project(driver, base, rel, wrote?, deadline) do
    path = if rel == ".", do: base, else: Path.join(base, rel)

    size =
      with {:ok, sources} <- Pack.sources(%{"kind" => "folder", "path" => path}),
           do: Pack.size(driver, sources, deadline)

    row = %{"path" => rel, "wrote" => wrote?, "git" => git(path), "mode" => mode(path)}

    # A worktree: whose it is, what identifies that repository, and how
    # much is the worktree's own (what travels if the repository is on
    # the other machine too).
    row =
      case Pack.worktree(path) do
        {_own, common} ->
          row
          |> Map.put("of", Path.dirname(common))
          |> Map.put("facts", Pack.Git.facts(path))
          |> Map.put("own", sized(driver, Pack.own(path), deadline))

        nil ->
          row
      end

    case size do
      {:ok, counted} ->
        Map.merge(row, counted)

      {:error, :slow} ->
        Map.merge(row, %{"files" => nil, "bytes" => nil})

      {:error, text} when is_binary(text) ->
        Map.merge(row, %{"files" => nil, "bytes" => nil, "problem" => text})

      {:error, why} ->
        Map.merge(row, %{"files" => nil, "bytes" => nil, "problem" => to_string(why)})
    end
  end

  # The pack is what is in the folder; this is the folder's own.
  defp mode(path) do
    case File.stat(path) do
      {:ok, %{mode: mode}} -> Bitwise.band(mode, 0o7777)
      _ -> nil
    end
  end

  defp sized(driver, sources, deadline) do
    case Pack.size(driver, sources, deadline) do
      {:ok, counted} -> Map.take(counted, ["files", "bytes"])
      _ -> nothing()
    end
  end

  defp unit(_driver, nil, _deadline), do: nothing()

  defp unit(driver, unit, deadline) do
    case Pack.sources(unit) do
      {:ok, sources} -> sized(driver, sources, deadline)
      _ -> nothing()
    end
  end

  @doc """
  Whether a move fits here: `"start"` is where the agent's start folder
  would be, `"units"` the folders that would arrive (relative to it, `"."`
  the folder itself). Says whether the start folder is inside the folders
  agents may start in, how much room the disk has, and for each unit
  whether something is in its place already, with a free name beside it.
  `"move"`, a move that did not get to its end, is how `"arrived"` counts what
  is here of it. `"over"` (path under the start folder => part) are folders
  the agent left here before (`"shas"`: the hash of all that was sent of each): `"left"` in the answer says whether one is still
  what it left and nothing else keeps it (`"stays"`: why it does, as
  `LoopyardRunner.Pack.Source.look/1` has it, `"others"` as there;
  `"changed"` names what changed).
  """
  def room(%{"start" => start, "units" => units} = params)
      when is_binary(start) and is_list(units) do
    driver = Pack.driver()

    if driver == nil or Path.type(start) != :absolute do
      no(if(driver == nil, do: "unsupported", else: "not understood"))
    else
      others = List.wrap(params["others"])
      inside? = Roots.check(LoopyardRunner.roots(), start) == :ok

      %{
        "ok" => true,
        "start" => start,
        "inside" => inside?,
        "there" => File.dir?(start),
        "free" => driver.free(start),
        "arrived" => if(is_binary(params["move"]), do: Pack.arrived(params["move"]), else: 0),
        "roots" => LoopyardRunner.roots() || [],
        "home" => System.user_home(),
        "units" =>
          for rel <- units, is_binary(rel) do
            path = if rel == ".", do: start, else: Path.join(start, rel)
            taken? = Pack.taken?(path) or (File.exists?(path) and not File.dir?(path))
            row = %{"path" => rel, "taken" => taken?, "git" => git(path)}
            row = if taken?, do: Map.put(row, "offer", offer(path)), else: row
            over = is_map(params["over"]) && params["over"][rel]
            sha = is_map(params["shas"]) && params["shas"][rel]
            folder = %{"path" => path, "part" => over, "sha" => sha || nil}
            stays = taken? && is_binary(over) && Pack.Source.stays(folder, others)

            case stays do
              [] ->
                Map.put(row, "left", true)

              [%{"why" => why, "names" => names} = stays] ->
                Map.merge(row, %{
                  "left" => false,
                  "stays" => Map.delete(stays, "path"),
                  "changed" => if(why == "changed", do: Enum.take(names, 3), else: [])
                })

              _ ->
                row
            end
          end
      }
    end
  end

  def room(_params), do: no("not understood")

  # A name beside a taken one that nothing has yet.
  defp offer(path, n \\ 2) do
    other = "#{path}-#{n}"
    if File.exists?(other), do: offer(path, n + 1), else: other
  end
end
