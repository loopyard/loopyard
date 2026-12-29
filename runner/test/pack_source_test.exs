defmodule LoopyardRunner.PackSourceTest do
  # What a move leaves where it came from, and what it puts aside where it
  # goes: kept until the move is settled, and back as it was if it is not.
  use ExUnit.Case, async: false

  alias LoopyardRunner.{Pack, Roots}
  alias LoopyardRunner.Pack.{Away, Driver.Posix}

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp} do
    keys = [:state_dir, :roots, :claude_dir, :pack_git]
    was = Map.new(keys, &{&1, Application.get_env(:loopyard_runner, &1)})
    tmp = Roots.real(tmp)
    may = Path.join(tmp, "may")
    File.mkdir_p!(may)
    Application.put_env(:loopyard_runner, :state_dir, Path.join(tmp, "state"))
    Application.put_env(:loopyard_runner, :claude_dir, Path.join(tmp, "claude"))
    Application.put_env(:loopyard_runner, :roots, [may])

    on_exit(fn ->
      for {key, value} <- was do
        if value == nil,
          do: Application.delete_env(:loopyard_runner, key),
          else: Application.put_env(:loopyard_runner, key, value)
      end
    end)

    %{tmp: tmp, may: may, src: Path.join(may, "src"), dst: Path.join(may, "dst")}
  end

  defp write(dir, name, bytes) do
    path = Path.join(dir, name)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
    path
  end

  defp folder(path, more \\ %{}), do: Map.merge(%{"kind" => "folder", "path" => path}, more)

  # One part carried from one unit to the other, both ends at once, as a
  # stream is; put in place unless `place: false`. Says how many bytes the
  # pack was.
  defp carry(from, to, opts \\ []) do
    {move, part} = {opts[:move] || "m", opts[:part] || "m-1"}
    {:ok, sources} = Pack.sources(from)
    {:ok, place} = Pack.place(to)
    me = self()
    ref = make_ref()

    hear = fn ->
      receive do
        {^ref, :some, bytes} -> {:ok, bytes}
        {^ref, :ended} -> :eof
      after
        20_000 -> {:error, :silence}
      end
    end

    sender =
      spawn_link(fn ->
        out = fn bytes ->
          send(me, {:bytes, byte_size(bytes)})
          send(me, {ref, :some, bytes})
          :ok
        end

        keep = &LoopyardRunner.Pack.Source.sent(part, from, &1, &2)
        Pack.pack(Posix, sources, out, hear, fn _ -> :ok end, keep)
        Pack.Git.clean(sources)
        send(me, {ref, :ended})
      end)

    say = fn line ->
      if line["have"], do: send(sender, {ref, :some, JSON.encode!(line) <> "\n"})
      :ok
    end

    got = Pack.unpack(Posix, place, hear, say, move: move, part: part)

    placed =
      if got["ok"] and opts[:place] != false do
        unit = got |> Map.take(~w(files bytes sha)) |> Map.put("id", part)
        Pack.ask("place", %{"move" => move, "units" => [unit]})
      end

    Map.merge(got, %{"placed" => placed, "sent" => bytes(0)})
  end

  defp bytes(n) do
    receive do
      {:bytes, more} -> bytes(n + more)
    after
      0 -> n
    end
  end

  defp listing(dir) do
    for path <- Path.wildcard(Path.join(dir, "**"), match_dot: true), into: %{} do
      stat = File.lstat!(path, time: :posix)
      bytes = if stat.type == :regular, do: {stat.mtime, File.read!(path)}
      {Path.relative_to(path, dir), {stat.type, stat.mode, bytes}}
    end
  end

  defp aside(dir), do: Path.wildcard(Path.join(dir, "**/*loopyard-*"), match_dot: true)

  describe "a session record or attached files put where there are some already" do
    defp codex(_ctx, account, day, id, text) do
      dir = Path.join([LoopyardRunner.state_dir(), "codex", account])
      write(dir, "sessions/2026/12/#{day}/rollout-1-#{id}.jsonl", text)
    end

    defp codex_unit(account, id),
      do: %{"kind" => "session", "harness" => "codex", "session" => id, "account" => account}

    test "a Codex session arrives beside the account's others there, which stay", ctx do
      codex(ctx, "old", "01", "aaa", "ours\n")
      other = codex(ctx, "new", "02", "bbb", "another agent's\n")
      # Two accounts stand in for two machines with the same one.
      assert %{"placed" => %{"ok" => true}} =
               carry(codex_unit("old", "aaa"), codex_unit("new", "aaa"))

      Pack.settle("m")
      assert File.read!(other) == "another agent's\n"
      assert {:ok, _, [{_, path}]} = Pack.session(codex_unit("new", "aaa"))
      assert File.read!(path) == "ours\n"
    end

    test "a Gemini session takes its files and its sub-agents, and nobody else's", ctx do
      home = &Path.join([LoopyardRunner.state_dir(), "antigravity", &1, "antigravity-cli"])
      brain = &"brain/#{&1}/.system_generated/#{&2}"
      write(home.("old"), "conversations/aaa.db", "ours")
      write(home.("old"), brain.("aaa", "subagents/kid.json"), "{}")
      write(home.("old"), "conversations/kid.db", "the sub-agent's")
      # One that names its parent back is looked at once.
      write(home.("old"), brain.("kid", "subagents/aaa.json"), "{}")
      write(home.("old"), "conversations/ccc.db", "another agent's")
      write(home.("old"), "settings.json", "the account's here")
      there = write(home.("new"), "conversations/bbb.db", "another's there")
      _ = ctx

      unit = &%{codex_unit(&1, "aaa") | "harness" => "gemini"}
      assert %{"placed" => %{"ok" => true}} = carry(unit.("old"), unit.("new"))
      Pack.settle("m")

      assert File.read!(Path.join(home.("new"), "conversations/aaa.db")) == "ours"
      assert File.read!(Path.join(home.("new"), "conversations/kid.db")) == "the sub-agent's"
      assert File.exists?(Path.join(home.("new"), brain.("aaa", "subagents/kid.json")))
      refute File.exists?(Path.join(home.("new"), "conversations/ccc.db"))
      refute File.exists?(Path.join(home.("new"), "settings.json"))
      assert File.read!(there) == "another's there"
    end

    test "a file that was there under the same name is back when the move is put back", ctx do
      codex(ctx, "old", "01", "aaa", "the newer record\n")
      there = codex(ctx, "new", "01", "aaa", "the older record\n")

      assert %{"placed" => %{"ok" => true}} =
               carry(codex_unit("old", "aaa"), codex_unit("new", "aaa"))

      assert File.read!(there) == "the newer record\n"

      Pack.discard("m")
      assert File.read!(there) == "the older record\n"
      assert aside(ctx.tmp) == []
    end

    test "and nothing is left aside once the move is settled", ctx do
      codex(ctx, "old", "01", "aaa", "the newer record\n")
      there = codex(ctx, "new", "01", "aaa", "the older record\n")
      carry(codex_unit("old", "aaa"), codex_unit("new", "aaa"))
      Pack.settle("m")
      Away.wait(5_000)
      assert File.read!(there) == "the newer record\n"
      assert aside(ctx.tmp) == []
    end

    test "a runner stopped as it was putting it in place puts it back when it starts", ctx do
      there = codex(ctx, "new", "01", "aaa", "the older record\n")
      put_aside = Path.join(Path.dirname(there), ".loopyard-before-x")
      Pack.note("cut", "before", [[put_aside, there]])
      Pack.note("cut", "placed", [there])
      File.rename!(there, put_aside)
      File.write!(there, "the newer record\n")

      Pack.sweep()
      Away.wait(5_000)
      assert File.read!(there) == "the older record\n"
      assert aside(ctx.tmp) == []
    end
  end

  # As the server asks: the folder, and the part it was sent as.
  defp look(path, more \\ %{}) do
    Pack.ask("source", Map.merge(%{"folders" => [%{"path" => path, "part" => "m-1"}]}, more))[
      "stays"
    ]
  end

  defp remove(path, more \\ %{}),
    do:
      Pack.ask(
        "source_remove",
        Map.merge(%{"folders" => [%{"path" => path, "part" => "m-1"}]}, more)
      )

  defp moved(ctx) do
    write(ctx.src, "lib/a.ex", "a\n")
    write(ctx.src, "big.bin", :binary.copy("0123456789", 30_000))
    File.ln_s!("lib/a.ex", Path.join(ctx.src, "link"))
    assert %{"placed" => %{"ok" => true}} = carry(folder(ctx.src), folder(ctx.dst))
    Pack.settle("m")
    :ok
  end

  describe "the folder that was left" do
    test "nothing keeps it when it is as it was sent, and then it goes, with its list", ctx do
      moved(ctx)
      write(ctx.src, "lib/.DS_Store", "finder")
      assert look(ctx.src) == []
      assert remove(ctx.src) == %{"ok" => true, "removed" => 1}
      Away.wait(5_000)
      refute File.exists?(ctx.src)
      assert File.read!(Path.join(ctx.dst, "lib/a.ex")) == "a\n"
      assert File.ls!(Path.join(ctx.tmp, "state/moves/sent")) == []
      assert [%{"why" => "gone"}] = look(ctx.src)
    end

    test "a file changed, made or removed since keeps it, by name", ctx do
      moved(ctx)
      write(ctx.src, "lib/a.ex", "a, changed\n")
      assert [%{"why" => "changed", "names" => ["lib/a.ex"]}] = look(ctx.src)
      assert %{"stays" => [%{"why" => "changed"}]} = remove(ctx.src)
      assert File.exists?(ctx.src)

      carry(folder(ctx.src), folder(ctx.dst <> "2"))
      write(ctx.src, "new.txt", "n")
      assert [%{"names" => ["new.txt"]}] = look(ctx.src)
      File.rm!(Path.join(ctx.src, "new.txt"))
      File.rm!(Path.join(ctx.src, "big.bin"))
      assert [%{"names" => ["big.bin"]}] = look(ctx.src)
    end

    test "a change that keeps the size and the time is found before it is removed", ctx do
      moved(ctx)
      path = Path.join(ctx.src, "lib/a.ex")
      time = File.stat!(path, time: :posix).mtime
      File.write!(path, "b\n")
      File.touch!(path, time)
      assert %{"stays" => [%{"why" => "changed", "names" => ["lib/a.ex"]}]} = remove(ctx.src)
      assert File.read!(path) == "b\n"
    end

    test "what the pack could not carry keeps it", ctx do
      write(ctx.src, "a", "a")
      {_, 0} = System.cmd("mkfifo", [Path.join(ctx.src, "pipe")])
      carry(folder(ctx.src), folder(ctx.dst))
      assert [%{"why" => "left", "names" => ["pipe"]}] = look(ctx.src)
      assert %{"stays" => [_]} = remove(ctx.src)
      assert File.exists?(ctx.src)
    end

    test "another agent that works in it, or in a folder in it, keeps it", ctx do
      moved(ctx)
      inside = %{"others" => [["Robin", Path.join(ctx.src, "lib")], ["Kim", ctx.may]]}
      assert [%{"why" => "agents", "names" => ["Robin"]}] = look(ctx.src, inside)
      assert %{"stays" => [_]} = remove(ctx.src, inside)
      assert look(ctx.src, %{"others" => [["Kim", ctx.src <> "-2"]]}) == []
    end

    test "a folder agents may start in, and one there is no list of, stay", ctx do
      moved(ctx)
      Application.put_env(:loopyard_runner, :roots, [Path.join(ctx.src, "lib"), ctx.may])
      assert [%{"why" => "root"}] = look(ctx.src)
      Application.put_env(:loopyard_runner, :roots, [ctx.may])
      Pack.ask("source_forget", %{"move" => "m"})
      assert [%{"why" => "unknown"}] = look(ctx.src)
      assert %{"stays" => [%{"why" => "unknown"}]} = remove(ctx.src)
    end
  end

  defp git(dir, args) do
    env = [{"GIT_CONFIG_GLOBAL", "/dev/null"}, {"GIT_CONFIG_SYSTEM", "/dev/null"}]
    id = ~w(-c user.name=T -c user.email=t@example.com -c init.defaultBranch=main)
    {out, 0} = System.cmd("git", id ++ args, cd: dir, env: env, stderr_to_stdout: true)
    out
  end

  defp repo(ctx) do
    write(ctx.src, "README.md", "shop\n")
    git(ctx.src, ~w(init -q))
    git(ctx.src, ~w(add -A))
    git(ctx.src, ~w(commit -qm first))
    tree = Path.join(ctx.may, "tree")
    git(ctx.src, ["worktree", "add", "-q", "-b", "feature", tree])
    tree
  end

  describe "a git repository that was left" do
    test "stays while a worktree elsewhere hangs off it, and may go when none does", ctx do
      tree = repo(ctx)
      carry(folder(ctx.src), folder(ctx.dst))
      assert [%{"why" => "worktrees", "names" => [^tree]}] = look(ctx.src)
      assert %{"stays" => [_]} = remove(ctx.src)
      assert git(tree, ~w(status --porcelain)) == ""

      git(ctx.src, ["worktree", "remove", tree])
      carry(folder(ctx.src), folder(ctx.dst <> "2"))
      assert look(ctx.src) == []
    end

    test "a worktree goes as git would remove it: its branch and repository stay", ctx do
      tree = repo(ctx)
      write(tree, "work.txt", "not committed\n")
      carry(folder(tree), folder(ctx.dst))
      # The repository it is of goes on.
      write(ctx.src, "more.txt", "m")
      git(ctx.src, ~w(add -A))
      git(ctx.src, ~w(commit -qm more))
      assert look(tree) == []

      # Work in the worktree itself is seen, git's part of it too.
      git(tree, ~w(add work.txt))
      assert [%{"why" => "changed"}] = look(tree)

      carry(folder(tree), folder(ctx.dst <> "2"))
      assert %{"ok" => true, "removed" => 1} = remove(tree)
      Away.wait(5_000)
      refute File.exists?(tree)
      assert git(ctx.src, ~w(worktree list)) |> String.split("\n", trim: true) |> length() == 1
      assert git(ctx.src, ~w(branch --list feature)) =~ "feature"
    end

    test "a worktree git was told to keep stays", ctx do
      tree = repo(ctx)
      carry(folder(tree), folder(ctx.dst))
      git(ctx.src, ["worktree", "lock", tree])
      assert [%{"why" => "locked"}] = look(tree)
    end
  end

  describe "coming back to the folder that was left" do
    # Moved as part m-1; back as part b-1 of move b.
    defp back(ctx, opts \\ []) do
      carry(
        folder(ctx.dst),
        folder(ctx.src, %{"over" => "m-1"}),
        Keyword.merge([move: "b", part: "b-1"], opts)
      )
    end

    test "only what differs is sent, and it is what came", ctx do
      # Not to be squeezed: what is sent is seen in the bytes.
      write(ctx.src, "noise.bin", :crypto.strong_rand_bytes(400_000))
      moved(ctx)
      assert %{"placed" => %{"ok" => true}, "sent" => sent} = back(ctx)
      assert sent < 2_000
      assert listing(ctx.src) == listing(ctx.dst)

      Pack.settle("b")
      Away.wait(5_000)
      assert aside(ctx.may) == []
      assert listing(ctx.src) == listing(ctx.dst)
    end

    test "work done in between comes back, and a move put back leaves the folder as it was",
         ctx do
      moved(ctx)
      was = listing(ctx.src)
      write(ctx.dst, "lib/a.ex", "a, and more\n")
      File.rm!(Path.join(ctx.dst, "link"))

      assert %{"placed" => %{"ok" => true}} = back(ctx)
      assert listing(ctx.src) == listing(ctx.dst)
      Pack.discard("b")
      Away.wait(5_000)
      assert listing(ctx.src) == was
      assert aside(ctx.may) == []
      assert look(ctx.src) == []
    end

    test "one that changed since is not touched", ctx do
      moved(ctx)
      write(ctx.src, "lib/a.ex", "someone's work\n")
      assert %{"ok" => false, "why" => why} = back(ctx)
      assert why =~ "changed there since the agent left it (lib/a.ex)"
      assert File.read!(Path.join(ctx.src, "lib/a.ex")) == "someone's work\n"
    end

    test "one that changes between the carrying and the placing is not touched", ctx do
      moved(ctx)
      got = back(ctx, place: false)
      assert got["ok"]
      write(ctx.src, "lib/a.ex", "someone's work\n")
      unit = got |> Map.take(~w(files bytes sha)) |> Map.put("id", "b-1")
      assert %{"ok" => false} = Pack.ask("place", %{"move" => "b", "units" => [unit]})
      Pack.discard("b")
      assert File.read!(Path.join(ctx.src, "lib/a.ex")) == "someone's work\n"
    end

    test "a file that grew after a try that was cut does not grow in the folder that was left",
         ctx do
      moved(ctx)
      was = listing(ctx.src)
      assert back(ctx, place: false)["ok"]
      File.write!(Path.join(ctx.dst, "big.bin"), "more", [:append])
      assert back(ctx, place: false)["ok"]
      assert listing(ctx.src) == was
      Pack.discard("b")
      assert listing(ctx.src) == was
    end

    test "a worktree comes back to its place in its repository, with nothing of it doubled",
         ctx do
      tree = repo(ctx)
      write(tree, "work.txt", "not committed\n")
      carry(folder(tree), folder(ctx.dst))
      Pack.settle("m")
      write(ctx.dst, "work.txt", "more work\n")
      git(ctx.dst, ~w(add -A))
      git(ctx.dst, ~w(commit -qm there))
      head = git(ctx.dst, ~w(rev-parse HEAD))
      trees = git(ctx.src, ~w(worktree list))

      assert %{"placed" => %{"ok" => true}} =
               carry(folder(ctx.dst), folder(tree, %{"over" => "m-1"}), move: "b", part: "b-1")

      assert git(tree, ~w(rev-parse HEAD)) == head
      assert git(tree, ~w(status --porcelain)) == ""

      Pack.discard("b")
      Away.wait(5_000)
      assert git(ctx.src, ~w(worktree list)) == trees
      assert File.read!(Path.join(tree, "work.txt")) == "not committed\n"
      assert look(tree) == []
    end
  end

  defp asks(path, more),
    do: Map.merge(%{"folders" => [%{"path" => path, "part" => "m-1"}]}, more)

  # A change made in the same second and with the size and time put back,
  # as it can be made between a file being read and the folder being taken.
  defp quiet_change(path, bytes) do
    time = File.stat!(path, time: :posix).mtime
    File.write!(path, bytes)
    File.touch!(path, time)
  end

  describe "a folder that is not only this agent's" do
    test "is not replaced by the one that comes back: another agent works in it", ctx do
      moved(ctx)
      was = listing(ctx.src)
      over = folder(ctx.src, %{"over" => "m-1", "others" => [["Robin", ctx.src]]})
      got = carry(folder(ctx.dst), over, move: "b", part: "b-1")
      assert %{"ok" => false, "why" => why} = got
      assert why =~ "Robin"
      Pack.discard("b")
      assert listing(ctx.src) == was
    end

    test "nor when that agent came there after the carrying had begun", ctx do
      moved(ctx)
      was = listing(ctx.src)
      write(ctx.dst, "lib/a.ex", "a, and more\n")
      got = back(ctx, place: false)
      assert got["ok"]
      unit = got |> Map.take(~w(files bytes sha)) |> Map.put("id", "b-1")
      asked = %{"move" => "b", "units" => [unit], "others" => [["Robin", ctx.src]]}
      assert %{"ok" => false, "why" => why} = Pack.ask("place", asked)
      assert why =~ "Robin"
      Pack.discard("b")
      Away.wait(5_000)
      assert listing(ctx.src) == was
    end

    test "nor when worktrees elsewhere hang off the repository in it", ctx do
      tree = repo(ctx)
      carry(folder(ctx.src), folder(ctx.dst))
      Pack.settle("m")
      got = carry(folder(ctx.dst), folder(ctx.src, %{"over" => "m-1"}), move: "b", part: "b-1")
      assert %{"ok" => false} = got
      Pack.discard("b")
      assert git(tree, ~w(status --porcelain)) == ""
    end

    test "said as the move is worked out", ctx do
      moved(ctx)

      asked = %{
        "start" => ctx.src,
        "units" => ["."],
        "over" => %{"." => "m-1"},
        "others" => [["Robin", ctx.src]]
      }

      assert %{"units" => [%{"left" => false, "stays" => %{"why" => "agents"}}]} =
               Pack.ask("room", asked)
    end
  end

  describe "looked at once more as it is taken" do
    test "a file changed after it was read is not lost, whatever its size and time say", ctx do
      moved(ctx)
      assert %{"stays" => []} = Pack.ask("source", asks(ctx.src, %{"read" => true}))
      quiet_change(Path.join(ctx.src, "lib/a.ex"), "b\n")
      # By size and time alone it is what was sent; when it was changed is known too.
      assert [%{"why" => "changed", "names" => ["lib/a.ex"]}] = look(ctx.src)
      assert %{"stays" => [%{"why" => "changed"}]} = remove(ctx.src)
      assert File.read!(Path.join(ctx.src, "lib/a.ex")) == "b\n"
      assert aside(ctx.may) == []
    end

    test "changed while it is out of the way: it is put back as it is", ctx do
      moved(ctx)
      for n <- 1..400, do: write(ctx.src, "many/#{n}", "x")
      write(ctx.src, "zz.txt", "")
      carry(folder(ctx.src), folder(ctx.dst <> "2"))
      # By someone who had it open, as the folder is no longer where it was.
      # It is the last one looked at.
      last = Path.join(ctx.src, "zz.txt")
      me = self()

      writer =
        Task.async(fn ->
          {:ok, io} = File.open(last, [:write, :raw])
          send(me, :open)
          gone(ctx.src)
          :ok = :file.write(io, "written late\n")
          File.close(io)
        end)

      assert_receive :open
      assert %{"stays" => [%{"why" => "changed"}]} = remove(ctx.src)
      Task.await(writer)
      assert File.read!(last) == "written late\n"
      assert aside(ctx.may) == []
    end

    test "a runner stopped in the middle puts it back as it starts", ctx do
      moved(ctx)
      was = listing(ctx.src)
      LoopyardRunner.Pack.Source.put_aside(ctx.src)
      refute File.exists?(ctx.src)
      Pack.sweep()
      assert listing(ctx.src) == was
      assert aside(ctx.may) == []
    end

    test "what a move put there meanwhile is not what was left, however alike", ctx do
      moved(ctx)
      assert %{"placed" => %{"ok" => true}} = back(ctx)
      # The same bytes, times and names; asked for just before, done just after.
      assert %{"stays" => [%{"why" => "moving"}]} = remove(ctx.src)
      Pack.settle("b")
      assert %{"stays" => [%{"why" => "unknown"}]} = remove(ctx.src)
      assert File.read!(Path.join(ctx.src, "lib/a.ex")) == "a\n"
    end
  end

  defp gone(path) do
    if File.exists?(path), do: gone(path)
  end

  describe "who works in it, by the folder and not by how it is written" do
    test "in other letters, where the disk takes them for the same", ctx do
      moved(ctx)
      typed = Path.join(ctx.may, "SRC")

      if File.exists?(typed) do
        assert [%{"why" => "agents"}] = look(ctx.src, %{"others" => [["Robin", typed]]})

        assert [%{"why" => "agents"}] =
                 look(ctx.src, %{"others" => [["Robin", Path.join(typed, "LIB")]]})
      end
    end

    test "a worktree whose place is written relative to its repository", ctx do
      tree = repo(ctx)
      # As `worktree.useRelativePaths` has git write it.
      own = Path.join(ctx.src, ".git/worktrees/tree")
      File.write!(Path.join(own, "gitdir"), "../../../../tree/.git\n")
      File.write!(Path.join(tree, ".git"), "gitdir: ../src/.git/worktrees/tree\n")
      assert git(tree, ~w(status --porcelain)) == ""
      carry(folder(ctx.src), folder(ctx.dst))
      assert [%{"why" => "worktrees"}] = look(ctx.src)
      assert %{"stays" => [_]} = remove(ctx.src)
      assert git(tree, ~w(status --porcelain)) == ""
    end
  end

  test "a list that cannot be written down does not fail the move: the folder is not known",
       ctx do
    moved(ctx)
    # Nothing can be written where the lists are.
    lists = Path.join(ctx.tmp, "state/moves/sent")
    File.rm_rf!(lists)
    File.write!(lists, "in the way")
    assert %{"placed" => %{"ok" => true}} = carry(folder(ctx.src), folder(ctx.dst <> "2"))
    assert [%{"why" => "unknown"}] = look(ctx.src)
    assert %{"stays" => [_]} = remove(ctx.src)
  end

  test "a try beside the folder it came from never writes into a file the two share", ctx do
    moved(ctx)
    write(ctx.src, "grows.log", :binary.copy("0123456789abcdef", 600_000))
    carry(folder(ctx.src), folder(ctx.dst <> "2"))
    was = listing(ctx.src)
    from = folder(ctx.dst <> "2")
    # Put together from what was left there, and not placed.
    assert carry(from, folder(ctx.src, %{"over" => "m-1"}), move: "b", part: "b-1", place: false)[
             "ok"
           ]

    File.write!(Path.join(ctx.dst <> "2", "grows.log"), "more", [:append])
    # The same move, to a place beside it: the same folder it is written in.
    assert carry(from, folder(ctx.src <> "-2"), move: "b", part: "b-1")["placed"]["ok"]
    assert listing(ctx.src) == was
  end
end
