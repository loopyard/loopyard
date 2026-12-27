defmodule LoopyardRunner.PackSurveyTest do
  # What a machine says of an agent's start folder before a move, and of
  # the place it would arrive at: real folders and real repositories.
  use ExUnit.Case, async: false

  alias LoopyardRunner.Pack

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp} do
    was = Application.get_env(:loopyard_runner, :state_dir)
    roots = Application.get_env(:loopyard_runner, :roots)
    tmp = LoopyardRunner.Roots.real(tmp)
    Application.put_env(:loopyard_runner, :state_dir, Path.join(tmp, "state"))
    Application.put_env(:loopyard_runner, :roots, [Path.join(tmp, "may")])
    File.mkdir_p!(Path.join(tmp, "may"))

    on_exit(fn ->
      if was, do: Application.put_env(:loopyard_runner, :state_dir, was)

      if roots,
        do: Application.put_env(:loopyard_runner, :roots, roots),
        else: Application.delete_env(:loopyard_runner, :roots)
    end)

    %{tmp: tmp, may: Path.join(tmp, "may")}
  end

  defp write(dir, name, bytes) do
    path = Path.join(dir, name)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
    path
  end

  defp git(dir, args) do
    env = [{"GIT_CONFIG_GLOBAL", "/dev/null"}, {"GIT_CONFIG_SYSTEM", "/dev/null"}]
    id = ["-c", "user.name=T", "-c", "user.email=t@example.com", "-c", "init.defaultBranch=main"]
    {out, 0} = System.cmd("git", id ++ args, cd: dir, env: env, stderr_to_stdout: true)
    out
  end

  defp repo(dir) do
    write(dir, "README.md", Path.basename(dir))
    git(dir, ~w(init -q))
    git(dir, ~w(add -A))
    git(dir, ~w(commit -qm first))
    dir
  end

  # An organisation's folder: three repositories and two worktrees.
  defp org(ctx) do
    org = Path.join(ctx.may, "org")
    shop = repo(Path.join(org, "shop"))
    repo(Path.join(org, "site"))
    repo(Path.join(org, "tools"))
    git(shop, ["worktree", "add", "-q", "-b", "one", Path.join(org, "shop-one")])
    git(shop, ["worktree", "add", "-q", "-b", "two", Path.join(shop, ".claude/worktrees/two")])
    write(org, "CLAUDE.md", "notes for the org\n")
    write(org, "notes.txt", "n")
    write(org, "shop-one/work.txt", String.duplicate("w", 5_000))
    org
  end

  test "a start folder that is one repository is one project, moved whole", ctx do
    shop = repo(Path.join(ctx.may, "shop"))
    write(shop, "node_modules/x/index.js", "1")

    assert %{"ok" => true, "one" => true, "prefix" => "", "base" => ^shop, "projects" => [p]} =
             Pack.ask("measure", %{"start" => shop})

    assert %{"path" => ".", "git" => "repository", "wrote" => true} = p
    assert p["files"] > 10 and p["bytes"] > 0
  end

  test "a plain folder with no repository in it is one project too", ctx do
    write(Path.join(ctx.may, "scratch"), "a/b.txt", "12345")

    assert %{
             "ok" => true,
             "one" => true,
             "projects" => [%{"path" => ".", "git" => nil, "files" => 1, "bytes" => 5}]
           } =
             Pack.ask("measure", %{"start" => Path.join(ctx.may, "scratch")})
  end

  test "a start folder inside a repository travels with that repository", ctx do
    shop = repo(Path.join(ctx.may, "shop"))
    write(shop, "apps/web/index.html", "<p>")

    assert %{"ok" => true, "one" => true, "base" => ^shop, "prefix" => "apps/web"} =
             Pack.ask("measure", %{"start" => Path.join(shop, "apps/web")})
  end

  test "an organisation's folder is listed project by project, with what the agent worked in first",
       ctx do
    org = org(ctx)

    touched = [
      Path.join(org, "shop-one/work.txt"),
      Path.join(org, "shop/.claude/worktrees/two/lib"),
      Path.join(org, "notes.txt")
    ]

    assert %{"ok" => true, "one" => false, "projects" => projects, "loose" => loose} =
             Pack.ask("measure", %{"start" => org, "touched" => touched})

    assert Enum.map(projects, &{&1["path"], &1["wrote"], &1["git"]}) == [
             {"shop-one", true, "worktree"},
             {"shop/.claude/worktrees/two", true, "worktree"},
             {"shop", false, "repository"},
             {"site", false, "repository"},
             {"tools", false, "repository"}
           ]

    assert Enum.all?(projects, &(is_integer(&1["bytes"]) and &1["bytes"] > 0))
    assert hd(projects)["of"] == Path.join(org, "shop")
    # A worktree's size counts the history it needs to stand on its own.
    assert hd(projects)["bytes"] > 5_000
    assert loose == %{"files" => 2, "bytes" => 19}
  end

  test "a folder outside the ones agents may start in, or one that is gone, is said so", ctx do
    assert %{"ok" => false, "why" => "outside"} = Pack.ask("measure", %{"start" => ctx.tmp})

    assert %{"ok" => false, "why" => "missing"} =
             Pack.ask("measure", %{"start" => Path.join(ctx.may, "none")})
  end

  test "the place it would arrive: free, inside, and how much room", ctx do
    org = org(ctx)

    assert %{"ok" => true, "inside" => true, "there" => true, "free" => free, "units" => units} =
             Pack.ask("room", %{"start" => org, "units" => ["shop", "new-one", "notes.txt"]})

    assert is_integer(free) and free > 0

    assert [
             %{"path" => "shop", "taken" => true, "offer" => offer, "git" => "repository"},
             %{"path" => "new-one", "taken" => false},
             %{"path" => "notes.txt", "taken" => true}
           ] = units

    assert offer == Path.join(org, "shop-2")

    assert %{"ok" => true, "inside" => false} =
             Pack.ask("room", %{"start" => Path.join(ctx.tmp, "elsewhere"), "units" => ["."]})

    assert %{"units" => [%{"path" => ".", "taken" => false}], "there" => false} =
             Pack.ask("room", %{"start" => Path.join(ctx.may, "fresh/place"), "units" => ["."]})
  end
end
