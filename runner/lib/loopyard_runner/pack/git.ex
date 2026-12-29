defmodule LoopyardRunner.Pack.Git do
  @moduledoc """
  A worktree that moves to a machine which has its repository already
  joins that repository there, as a worktree, instead of arriving as a
  repository of its own with the whole history.

  What travels then is the folder as it is (every file, from the pack),
  the folder git keeps for this worktree alone (its HEAD, its index, its
  logs), and only what the repository there lacks: the commits, as a git
  bundle, and the objects the index names that no commit holds yet (what
  was staged, and the trees it remembers), as a small pack. Both ride inside the pack, under `.git`.

  On the new machine the bundle and the objects are added to the
  repository, the worktree's own folder becomes
  `<repository>/.git/worktrees/<name>`, and the arrived folder gets the
  one-line `.git` file that points there. Git is never run in the arrived
  folder, so nothing in it is rewritten: the files and the index are the
  bytes that were sent, and what was staged and what was not is as it was.

  On the old machine git is only read (`bundle create` and `pack-objects`
  write to a file of the runner's own). On the new machine the repository
  gains objects, one folder under `.git/worktrees`, and the branch if it
  is not there or is behind; all of which `undo/1` takes away again.

  Not attached, and so carried the old way (a repository of its own): a
  worktree in the middle of a merge, rebase, cherry-pick, revert or
  bisect, one with no commit yet, one of a bare repository, and either
  machine without git.
  """

  alias LoopyardRunner.{Pack, Roots}

  @bundle "loopyard-arriving.bundle"
  @objects "loopyard-arriving.pack"
  @busy ~w(MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD BISECT_LOG rebase-merge rebase-apply)

  # `:pack_git` false is for tests where two machines are one disk: the
  # repository "on the new machine" would be the very one being left.
  def available?,
    do:
      Application.get_env(:loopyard_runner, :pack_git, true) and
        System.find_executable("git") != nil

  # --- on the machine it leaves ---

  @doc """
  What identifies a worktree's repository and where the worktree stands:
  `"head"` (its commit), `"branch"` (or nil, detached), `"remotes"` (the
  repository's remote addresses), `"roots"` (the first commits of its
  history) and `"main"` (the repository's own folder). Nil for a folder
  that is not a worktree that can join a repository elsewhere.
  """
  def facts(path) do
    with true <- available?(),
         {own, common} <- Pack.worktree(path),
         true <- Path.basename(common) == ".git",
         false <- Enum.any?(@busy, &File.exists?(Path.join(own, &1))),
         {:ok, head} <- out(path, ~w(rev-parse --verify -q HEAD^{commit})),
         {:ok, roots} <- out(path, ~w(rev-list --max-parents=0 HEAD), 30_000) do
      branch =
        case out(path, ~w(symbolic-ref -q HEAD)) do
          {:ok, "refs/heads/" <> branch} -> branch
          _ -> nil
        end

      %{
        "head" => head,
        "branch" => branch,
        "remotes" => remotes(path),
        "roots" => roots |> String.split("\n", trim: true) |> Enum.take(8),
        "main" => Path.dirname(common)
      }
    else
      _ -> nil
    end
  end

  defp remotes(repo) do
    case out(repo, ["config", "--get-regexp", "^remote\\..*\\.url$"]) do
      {:ok, text} ->
        for line <- String.split(text, "\n", trim: true),
            [_key, url] <- [String.split(line, " ", parts: 2)],
            do: url

      _ ->
        []
    end
  end

  @doc """
  What the repository on the new machine lacks of the worktree at `path`,
  given the commits it has (`"have"`): how many commits and about how many
  bytes. And whether the worktree continues `"branch_at"`, the commit its
  branch is at over there (true when that commit is the worktree's own or
  one before it).
  """
  def lacking(%{"path" => path} = params) when is_binary(path) do
    with :ok <- Roots.check(LoopyardRunner.roots(), path), %{} <- facts(path) do
      not_have = known(path, List.wrap(params["have"]))
      range = ["HEAD", "--not" | not_have]

      commits =
        case out(path, ["rev-list", "--count" | range], 60_000) do
          {:ok, n} -> String.to_integer(n)
          _ -> nil
        end

      bytes =
        case out(path, ["rev-list", "--objects", "--disk-usage" | range], 60_000) do
          {:ok, n} -> String.to_integer(n)
          _ -> nil
        end

      continues =
        case params["branch_at"] do
          at when is_binary(at) ->
            sha?(at) and match?({:ok, _}, out(path, ["merge-base", "--is-ancestor", at, "HEAD"]))

          _ ->
            true
        end

      %{"ok" => true, "commits" => commits, "bytes" => bytes, "continues" => continues}
    else
      _ -> %{"ok" => false, "why" => "not a worktree that can join a repository"}
    end
  end

  def lacking(_params), do: %{"ok" => false, "why" => "not understood"}

  # Of the commits the other machine has, the ones this repository has too.
  defp known(path, have) do
    have = have |> Enum.filter(&sha?/1) |> Enum.uniq() |> Enum.take(1_000)

    if have == [] do
      []
    else
      list = scratch("have")
      File.write!(list, Enum.map(have, &(&1 <> "\n")))

      found =
        case sh(path, "cat-file --batch-check < \"$1\"", [list]) do
          {:ok, text} ->
            for line <- String.split(text, "\n", trim: true),
                [sha, "commit", _size] <- [String.split(line, " ")],
                do: sha

          _ ->
            []
        end

      File.rm(list)
      found
    end
  end

  defp sha?(text), do: is_binary(text) and Regex.match?(~r/\A[0-9a-f]{40,64}\z/, text)

  @doc """
  What rides with a worktree that joins a repository which has the commits
  `have`: `{:ok, sources}` for the pack (the worktree's own git folder,
  and the bundle and the staged objects where there are any), files of the
  runner's own that `clean/1` removes once they are sent. `{:error, :git}`
  when git could not make them.
  """
  def riding(path, have) do
    with {own, _common} <- Pack.worktree(path),
         %{} <- facts(path),
         {:ok, bundle} <- bundle(path, known(path, List.wrap(have))),
         {:ok, objects} <- staged(path) do
      extra =
        for {name, file} <- [{@bundle, bundle}, {@objects, objects}],
            file != nil,
            do: {:one, ".git/" <> name, file}

      {:ok, [{:tree, ".git", [{own, ~w(gitdir commondir locked)}], %{}} | extra]}
    else
      _ -> {:error, :git}
    end
  end

  @doc "Remove the files `riding/2` made for these sources."
  def clean(sources) do
    dir = scratch_dir()
    for {:one, _rel, file} <- sources, Path.dirname(file) == dir, do: File.rm(file)
    :ok
  end

  @doc "What was made for a pack long ago and never sent goes."
  def sweep do
    old = System.os_time(:second) - 86_400

    for file <- Path.wildcard(Path.join(scratch_dir(), "*")),
        {:ok, %File.Stat{mtime: mtime}} <- [File.stat(file, time: :posix)],
        mtime < old,
        do: File.rm(file)

    :ok
  end

  defp scratch_dir, do: Path.join([LoopyardRunner.state_dir(), "moves", "riding"])

  defp scratch(what) do
    File.mkdir_p!(scratch_dir())
    Path.join(scratch_dir(), "#{what}-#{System.unique_integer([:positive])}-#{System.os_time()}")
  end

  # The commits the other side lacks, or nil when it has them all.
  defp bundle(path, not_have) do
    range = ["HEAD", "--not" | not_have]

    case out(path, ["rev-list", "-n", "1" | range], 60_000) do
      {:ok, ""} ->
        {:ok, nil}

      {:ok, _some} ->
        file = scratch("bundle")

        case out(path, ["bundle", "create", "-q", file | range], 600_000) do
          {:ok, _} ->
            {:ok, file}

          _ ->
            File.rm(file)
            :error
        end

      _ ->
        :error
    end
  end

  # What the index names that the commit it stands on does not hold: the
  # objects `git add` wrote and the trees the index remembers, which no
  # bundle carries. Nil when there are none (a pack of nothing is 32 bytes).
  defp staged(path) do
    list = scratch("staged")
    file = scratch("objects")
    File.write!(list, "--not\nHEAD\n")

    made =
      sh(
        path,
        "pack-objects --revs --indexed-objects --stdout -q < \"$1\" > \"$2\"",
        [list, file],
        600_000
      )

    File.rm(list)

    case {made, File.stat(file)} do
      {{:ok, _}, {:ok, %File.Stat{size: size}}} when size > 32 ->
        {:ok, file}

      {{:ok, _}, {:ok, _}} ->
        File.rm(file)
        {:ok, nil}

      _ ->
        File.rm(file)
        :error
    end
  end

  # --- on the machine it goes to ---

  @doc """
  Whether this machine has the repository a worktree belongs to
  (`"roots"`, `"remotes"`), looked for at `"same"` (where it is on the
  old machine) first, then under the folders agents may use: one with the
  same remote address or the same first commit, and in either case
  sharing its history. Answers `"found"` (its folder, or nil), `"have"`
  (commits it has, so only the rest is sent) and, for `"branch"`,
  `"checked_out"` (the worktree that has the branch checked out there) and
  `"branch_at"` (the commit the branch is at there).
  """
  def find(%{"roots" => roots} = params) when is_list(roots) do
    roots = Enum.filter(roots, &sha?/1)
    remotes = for url <- List.wrap(params["remotes"]), is_binary(url), do: url

    repo =
      if available?() and roots != [] do
        same = if is_binary(params["same"]), do: [params["same"]], else: []
        Enum.find(same, &shares?(&1, roots)) || scan(roots, remotes)
      end

    case repo do
      nil ->
        %{"ok" => true, "found" => nil}

      repo ->
        branch = params["branch"]

        %{
          "ok" => true,
          "found" => repo,
          "have" => tips(repo),
          "checked_out" => is_binary(branch) && elsewhere(checked_out(repo, branch), params),
          "branch_at" => is_binary(branch) && at(repo, "refs/heads/" <> branch)
        }
    end
  end

  def find(_params), do: %{"ok" => false, "why" => "not understood"}

  # Not in the folder the worktree left there itself and now takes the place of.
  defp elsewhere(path, params) do
    over = params["over"]

    if is_binary(path) and is_binary(over) and Roots.real(path) == Roots.real(over),
      do: nil,
      else: path
  end

  # A repository with its own `.git` folder, where agents may work, that
  # holds one of the first commits.
  defp shares?(repo, roots) do
    Path.type(repo) == :absolute and
      Roots.check(LoopyardRunner.roots(), repo) == :ok and
      match?({:ok, %File.Stat{type: :directory}}, File.lstat(Path.join(repo, ".git"))) and
      Enum.any?(roots, &has?(repo, &1))
  end

  defp has?(repo, sha),
    do: sha?(sha) and match?({:ok, _}, out(repo, ["cat-file", "-e", sha <> "^{commit}"]))

  # Repositories under the folders agents may use, a few levels down: not
  # into one that was found, nor into hidden folders.
  defp scan(roots, _remotes) do
    deadline = System.monotonic_time(:millisecond) + 15_000

    (LoopyardRunner.roots() || [])
    |> Stream.flat_map(&repositories(&1, 4, deadline))
    |> Stream.take(400)
    |> Enum.find(&shares?(&1, roots))
  end

  defp repositories(dir, depth, deadline) do
    cond do
      System.monotonic_time(:millisecond) > deadline ->
        []

      match?({:ok, %File.Stat{type: :directory}}, File.lstat(Path.join(dir, ".git"))) ->
        [dir]

      depth == 0 ->
        []

      true ->
        case File.ls(dir) do
          {:ok, names} ->
            names
            |> Enum.sort()
            |> Stream.reject(&(String.starts_with?(&1, ".") or &1 == "node_modules"))
            |> Stream.map(&Path.join(dir, &1))
            |> Stream.filter(&match?({:ok, %File.Stat{type: :directory}}, File.lstat(&1)))
            |> Stream.flat_map(&repositories(&1, depth - 1, deadline))

          _ ->
            []
        end
    end
  end

  defp tips(repo) do
    refs =
      case out(repo, [
             "for-each-ref",
             "--count=600",
             "--sort=-committerdate",
             "--format=%(objectname)",
             "refs/heads",
             "refs/remotes"
           ]) do
        {:ok, text} -> String.split(text, "\n", trim: true)
        _ -> []
      end

    head =
      case out(repo, ~w(rev-parse --verify -q HEAD^{commit})) do
        {:ok, sha} -> [sha]
        _ -> []
      end

    Enum.uniq(head ++ refs)
  end

  defp at(repo, ref) do
    case out(repo, ["rev-parse", "--verify", "-q", ref <> "^{commit}"]) do
      {:ok, sha} -> sha
      _ -> nil
    end
  end

  # The worktree of `repo` that has `branch` checked out, or nil.
  defp checked_out(repo, branch) do
    case out(repo, ~w(worktree list --porcelain)) do
      {:ok, text} ->
        text
        |> String.split("\n\n", trim: true)
        |> Enum.find_value(fn entry ->
          lines = String.split(entry, "\n", trim: true)

          if ("branch refs/heads/" <> branch) in lines do
            Enum.find_value(lines, fn
              "worktree " <> path -> path
              _ -> nil
            end)
          end
        end)

      _ ->
        nil
    end
  end

  @doc """
  Make the folder that arrived in `temp`, and will be `dst`, a worktree of
  the repository `attach` names. `temp/.git` is the worktree's own git
  folder as it was sent, with the bundle and the staged objects in it.
  Answers `%{placed: [the folder made in the repository], refs: [the
  branch as it was changed]}`; throws `{:stop, text}` with nothing
  registered when it cannot be done. `note` hears the same of what is about
  to be registered, before it is.
  """
  def attach(temp, dst, %{"repo" => repo, "head" => head} = attach, note) do
    own = Path.join(temp, ".git")
    branch = attach["branch"]
    stop = fn text -> throw({:stop, text}) end

    unless available?(), do: stop.("git is not on this machine.")

    unless match?({:ok, %File.Stat{type: :directory}}, File.lstat(Path.join(repo, ".git"))) and
             Roots.check(LoopyardRunner.roots(), repo) == :ok,
           do: stop.("The repository at #{repo} is not there any more.")

    unless match?({:ok, %File.Stat{type: :directory}}, File.lstat(own)) and sha?(head),
      do: stop.("What arrived is not a worktree.")

    said =
      case File.read(Path.join(own, "HEAD")) do
        {:ok, "ref: refs/heads/" <> name} -> String.trim(name)
        _ -> nil
      end

    if said != branch, do: stop.("What arrived is not on the branch that was planned.")

    if is_binary(branch) do
      if path = checked_out(repo, branch),
        do: stop.("Branch #{branch} is checked out at #{path} already.")
    end

    bundle = Path.join(own, @bundle)
    objects = Path.join(own, @objects)

    if File.exists?(bundle) do
      case out(repo, ["bundle", "unbundle", bundle], 600_000) do
        {:ok, _} -> File.rm!(bundle)
        {:error, why} -> stop.("The commits could not be added to #{repo} (#{brief(why)}).")
      end
    end

    if File.exists?(objects) do
      case sh(repo, "unpack-objects -q < \"$1\"", [objects], 600_000) do
        {:ok, _} -> File.rm!(objects)
        {:error, why} -> stop.("What was staged could not be added to #{repo} (#{brief(why)}).")
      end
    end

    unless has?(repo, head),
      do: stop.("The commit it stands on did not arrive in #{repo}.")

    # Registered from here: undone if anything after it fails.
    admin = free(Path.join([repo, ".git", "worktrees"]), Path.basename(dst))
    refs = if is_binary(branch), do: branch(repo, branch, head), else: []
    note.(%{placed: [admin], refs: refs})
    for ref <- refs, do: move_ref(ref, branch, stop)

    try do
      File.write!(Path.join(own, "commondir"), "../..\n")
      File.write!(Path.join(own, "gitdir"), Path.join(dst, ".git") <> "\n")
      File.mkdir_p!(Path.dirname(admin))
      :ok = File.rename(own, admin)
      File.write!(Path.join(temp, ".git"), "gitdir: #{admin}\n")
      %{placed: [admin], refs: refs}
    rescue
      error ->
        undo(%{placed: [admin], refs: refs})
        stop.("It could not be made a worktree of #{repo} (#{Exception.message(error)}).")
    end
  end

  # The branch there: made if it is not, moved up if it is behind, left
  # if it is where the worktree stands. Anything else is not continued.
  defp branch(repo, branch, head) do
    ref = "refs/heads/" <> branch

    case at(repo, ref) do
      ^head -> []
      old -> [%{"repo" => repo, "ref" => ref, "old" => old || "", "new" => head}]
    end
  end

  defp move_ref(%{"repo" => repo, "ref" => ref, "old" => "", "new" => head}, branch, stop) do
    with {:error, why} <- out(repo, ["update-ref", ref, head, ""]),
         do: stop.("Branch #{branch} could not be made there (#{brief(why)}).")
  end

  defp move_ref(%{"repo" => repo, "ref" => ref, "old" => old, "new" => head}, branch, stop) do
    with {:ok, _} <- out(repo, ["merge-base", "--is-ancestor", old, head]),
         {:ok, _} <- out(repo, ["update-ref", ref, head, old]) do
      :ok
    else
      _ ->
        stop.(
          "Branch #{branch} there has commits this worktree does not have, so it cannot take its place."
        )
    end
  end

  @doc "Take away again what `attach/3` registered: the folder in the repository, the branch as it was."
  def undo(%{placed: placed, refs: refs}) do
    Enum.each(placed, &File.rm_rf/1)

    for %{"repo" => repo, "ref" => "refs/heads/" <> _ = ref, "old" => old, "new" => new} <- refs do
      # Only if it is still where the move put it: someone may have committed since.
      if old == "",
        do: out(repo, ["update-ref", "-d", ref, new]),
        else: out(repo, ["update-ref", ref, old, new])
    end

    :ok
  end

  defp free(dir, name, n \\ 0) do
    name = String.replace(name, ~r/[^A-Za-z0-9._-]/, "-")
    path = Path.join(dir, if(n == 0, do: name, else: "#{name}#{n}"))
    if match?({:ok, _}, File.lstat(path)), do: free(dir, name, n + 1), else: path
  end

  defp brief(text),
    do: text |> to_string() |> String.split("\n", trim: true) |> List.last() |> to_string()

  # --- git itself ---

  # Run in `dir`: `{:ok, what it printed}` or `{:error, what it printed}`.
  defp out(dir, args, ms \\ 20_000),
    do: run(System.find_executable("git"), ["-C", dir | args], ms)

  # The same, through a shell, for what reads or writes a file (`$1`, `$2`).
  defp sh(dir, line, files, ms \\ 60_000) do
    git = System.find_executable("git")

    run("/bin/sh", ["-c", "exec \"$GIT\" -C \"$DIR\" " <> line, "sh" | files], ms,
      git: git,
      dir: dir
    )
  end

  defp run(exe, args, ms, more \\ []) do
    env =
      [
        {"GIT_TERMINAL_PROMPT", "0"},
        {"GIT_OPTIONAL_LOCKS", "0"},
        {"LC_ALL", "C"},
        {"GIT_DIR", nil},
        {"GIT_WORK_TREE", nil},
        {"GIT_INDEX_FILE", nil}
      ] ++
        if(more[:git], do: [{"GIT", more[:git]}, {"DIR", more[:dir]}], else: [])

    task =
      Task.async(fn ->
        try do
          System.cmd(exe, args, env: env, stderr_to_stdout: true)
        rescue
          error -> {Exception.message(error), 1}
        end
      end)

    case Task.yield(task, ms) || Task.shutdown(task, :brutal_kill) do
      {:ok, {text, 0}} -> {:ok, String.trim(text)}
      {:ok, {text, _}} -> {:error, String.trim(text)}
      _ -> {:error, "git took too long"}
    end
  end
end
