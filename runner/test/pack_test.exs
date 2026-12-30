defmodule LoopyardRunner.PackTest do
  # Real folders under the test's tmp dir, packed and unpacked through the
  # same code a stream runs, with a list of chunks standing in for the link.
  use ExUnit.Case, async: false

  alias LoopyardRunner.Pack
  alias LoopyardRunner.Pack.Driver.Posix

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp} do
    was = Application.get_env(:loopyard_runner, :state_dir)
    roots = Application.get_env(:loopyard_runner, :roots)
    tmp = LoopyardRunner.Roots.real(tmp)
    Application.put_env(:loopyard_runner, :state_dir, Path.join(tmp, "state"))
    Application.put_env(:loopyard_runner, :roots, [Path.join(tmp, "may")])
    File.mkdir_p!(Path.join(tmp, "may"))

    on_exit(fn ->
      restore(:state_dir, was)
      restore(:roots, roots)
    end)

    %{tmp: tmp, src: Path.join(tmp, "may/src"), dst: Path.join(tmp, "may/there/dst")}
  end

  defp restore(key, nil), do: Application.delete_env(:loopyard_runner, key)
  defp restore(key, value), do: Application.put_env(:loopyard_runner, key, value)

  defp write(dir, name, bytes) do
    path = Path.join(dir, name)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
    path
  end

  @nothing ~s({"have":[],"parts":[]}\n)

  # The pack of a unit, as the chunks a stream would carry to a machine
  # that has nothing of it yet (or has what `answer` says).
  defp packed(unit, answer \\ @nothing) do
    {:ok, sources} = Pack.sources(unit)
    {:ok, agent} = Agent.start_link(fn -> [] end)
    out = fn bytes -> Agent.update(agent, &[bytes | &1]) end
    result = Pack.pack(Posix, sources, out, input([answer]))
    # As the stream that carries a pack does once it is sent.
    Pack.Git.clean(sources)
    {result, agent |> Agent.get(& &1) |> Enum.reverse()}
  end

  defp input(chunks, ending \\ :eof) do
    {:ok, agent} = Agent.start_link(fn -> chunks end)

    fn ->
      Agent.get_and_update(agent, fn
        [] -> {ending, []}
        [chunk | rest] -> {{:ok, chunk}, rest}
      end)
    end
  end

  # One part received, where it waits.
  defp received(chunks, unit, opts \\ [], driver \\ Posix, ending \\ :eof) do
    opts = Keyword.merge([move: "t", part: "t-1"], opts)

    case Pack.place(unit) do
      {:ok, place} ->
        {:ok, said} = Agent.start_link(fn -> [] end)
        say = fn line -> Agent.update(said, &[line | &1]) end
        next = if is_function(chunks), do: chunks, else: input(chunks, ending)
        result = Pack.unpack(driver, place, next, say, opts)
        {result, said |> Agent.get(& &1) |> Enum.reverse()}

      {:error, why} ->
        {:refused, why}
    end
  end

  # And put in place, as a move of that one part.
  defp unpacked(chunks, unit, opts \\ [], driver \\ Posix, ending \\ :eof) do
    opts = Keyword.merge([move: "t", part: "t-1"], opts)

    with {%{"ok" => true} = got, said} <- received(chunks, unit, opts, driver, ending) do
      part = got |> Map.take(~w(files bytes sha)) |> Map.put("id", opts[:part])
      placed = Pack.ask("place", %{"move" => opts[:move], "units" => [part]})
      if placed["ok"] and opts[:move] == "t", do: Pack.ask("settle", %{"move" => "t"})
      {Map.merge(got, placed), said}
    end
  end

  # Both ends at once, each hearing the other, as a stream is.
  defp between(from, to, opts \\ []) do
    unit = &if is_map(&1), do: &1, else: %{"kind" => "folder", "path" => &1}
    {:ok, sources} = Pack.sources(unit.(from))
    {:ok, place} = Pack.place(unit.(to))
    receiver = self()
    {:ok, sent} = Agent.start_link(fn -> 0 end)
    limit = opts[:cut_after]

    hear = fn ->
      receive do
        {:some, bytes} -> {:ok, bytes}
        :ended -> :eof
      after
        20_000 -> {:error, :silence}
      end
    end

    sender =
      spawn_link(fn ->
        out = fn bytes ->
          n = Agent.get_and_update(sent, &{&1 + byte_size(bytes), &1 + byte_size(bytes)})

          if limit && n > limit do
            {:error, :disconnected}
          else
            send(receiver, {:some, bytes})
            :ok
          end
        end

        Pack.pack(Posix, sources, out, hear)
        send(receiver, :ended)
      end)

    say = fn line ->
      if line["have"], do: send(receiver, {:had, line})
      if line["have"], do: send(sender, {:some, JSON.encode!(line) <> "\n"})
      :ok
    end

    got =
      Pack.unpack(opts[:driver] || Posix, place, hear, say, move: opts[:move] || "t", part: "t-1")

    had =
      receive do
        {:had, line} -> line
      after
        0 -> nil
      end

    {got, had, Agent.get(sent, & &1)}
  end

  defp put_there(got) do
    part = got |> Map.take(~w(files bytes sha)) |> Map.put("id", "t-1")
    Pack.ask("place", %{"move" => "t", "units" => [part]})
  end

  defp carry(src, dst, opts \\ []) do
    {{:ok, sent}, chunks} = packed(%{"kind" => "folder", "path" => src})
    {result, _said} = unpacked(chunks, %{"kind" => "folder", "path" => dst}, opts)
    {sent, result}
  end

  # Every name under a folder with what it is, its mode, and for a file
  # its bytes and time: two folders that are the same give the same list.
  defp listing(dir) do
    for path <- Path.wildcard(Path.join(dir, "**"), match_dot: true), into: %{} do
      stat = File.lstat!(path, time: :posix)
      rel = Path.relative_to(path, dir)

      what =
        case stat.type do
          :regular -> {:file, stat.mode, stat.mtime, :crypto.hash(:sha256, File.read!(path))}
          :symlink -> {:link, File.read_link!(path)}
          :directory -> {:dir, stat.mode, stat.mtime}
          other -> other
        end

      {rel, what}
    end
  end

  # No folder a pack was being written into is left anywhere under `dir`.
  defp leftovers(dir),
    do: Path.wildcard(Path.join(dir, "**/.loopyard-arriving-*"), match_dot: true)

  test "a folder arrives as it was: files, modes, times, links, empty folders, odd names", ctx do
    write(ctx.src, "plain.txt", "hello")
    File.chmod!(write(ctx.src, "bin/run me.sh", "#!/bin/sh\n"), 0o755)
    File.chmod!(write(ctx.src, "secret", "s"), 0o600)
    write(ctx.src, "ünïcode/日本語 file.txt", "π")
    write(ctx.src, "-rf", "a name like a flag")
    write(ctx.src, "--help/-n", "another")
    write(ctx.src, ".hidden/.env", "KEY=1")
    write(ctx.src, "node_modules/dep/index.js", "module.exports = 1")
    write(ctx.src, "empty.bin", "")
    File.mkdir_p!(Path.join(ctx.src, "empty/inside"))
    File.ln_s!("plain.txt", Path.join(ctx.src, "to-file"))
    File.ln_s!("../plain.txt", Path.join(ctx.src, "bin/up"))
    File.ln_s!("nothing-here", Path.join(ctx.src, "dangling"))
    File.touch!(Path.join(ctx.src, "plain.txt"), 1_500_000_000)
    File.touch!(Path.join(ctx.src, "empty/inside"), 1_400_000_000)
    File.chmod!(Path.join(ctx.src, "empty"), 0o750)
    before = listing(ctx.src)

    {sent, result} = carry(ctx.src, ctx.dst)

    assert %{"ok" => true, "files" => files, "bytes" => bytes, "left" => []} = result
    assert files == sent.files and bytes == sent.bytes
    assert result["sha"] == Base.encode16(sent.sha, case: :lower)
    assert listing(ctx.dst) == before
    assert listing(ctx.src) == before
    assert File.read_link!(Path.join(ctx.dst, "dangling")) == "nothing-here"
    assert File.lstat!(Path.join(ctx.dst, "bin/run me.sh")).mode |> Bitwise.band(0o777) == 0o755
    assert leftovers(ctx.tmp) == []
  end

  test "many small files and a large one arrive whole", ctx do
    for n <- 1..2_000, do: write(ctx.src, "small/#{rem(n, 40)}/f#{n}.txt", "file #{n}\n")
    big = :crypto.strong_rand_bytes(5_000_000)
    write(ctx.src, "big.bin", big)
    write(ctx.src, "zeros.bin", :binary.copy(<<0>>, 8_000_000))

    {{:ok, sent}, chunks} = packed(%{"kind" => "folder", "path" => ctx.src})
    # Compressed, and never one piece: the zeros alone are 8 MB.
    assert IO.iodata_length(chunks) < 6_000_000 and length(chunks) > 10
    {result, _} = unpacked(chunks, %{"kind" => "folder", "path" => ctx.dst})

    assert %{"ok" => true, "files" => 2_002} = result
    assert sent.bytes == result["bytes"]
    assert listing(ctx.dst) == listing(ctx.src)
  end

  test "a link that points outside the folder is not made, and is named", ctx do
    write(ctx.src, "a/file", "x")
    File.ln_s!("/etc/hosts", Path.join(ctx.src, "absolute"))
    File.ln_s!("../../outside", Path.join(ctx.src, "a/escapes"))
    File.ln_s!("../a/file", Path.join(ctx.src, "a/stays"))

    {_sent, result} = carry(ctx.src, ctx.dst)

    assert result["ok"]

    assert Enum.sort(result["left"]) |> Enum.map(&(String.split(&1, " ") |> hd())) == [
             "a/escapes",
             "absolute"
           ]

    refute match?({:ok, _}, File.lstat(Path.join(ctx.dst, "absolute")))
    refute match?({:ok, _}, File.lstat(Path.join(ctx.dst, "a/escapes")))
    assert File.read_link!(Path.join(ctx.dst, "a/stays")) == "../a/file"
    # The link is still there on the machine it came from.
    assert File.read_link!(Path.join(ctx.src, "absolute")) == "/etc/hosts"
  end

  test "what is not kept: a hard link arrives as a file of its own, attributes do not arrive, a pipe is left out and named",
       ctx do
    one = write(ctx.src, "one", "same bytes")
    File.ln!(one, Path.join(ctx.src, "two"))
    {_, 0} = System.cmd("xattr", ["-w", "user.note", "kept here", one])
    {_, 0} = System.cmd("mkfifo", [Path.join(ctx.src, "s.sock")])

    {sent, result} = carry(ctx.src, ctx.dst)

    assert result["ok"] and sent.left == ["s.sock"]
    refute File.exists?(Path.join(ctx.dst, "s.sock"))
    assert File.read!(Path.join(ctx.dst, "two")) == "same bytes"

    assert File.lstat!(Path.join(ctx.dst, "one")).inode !=
             File.lstat!(Path.join(ctx.dst, "two")).inode

    assert File.lstat!(Path.join(ctx.dst, "one")).links == 1
    {names, 0} = System.cmd("xattr", [Path.join(ctx.dst, "one")])
    refute names =~ "user.note"
  end

  test "it is not unpacked over a folder that holds something; an empty one is fine", ctx do
    write(ctx.src, "f", "x")
    write(ctx.dst, "mine.txt", "already here")
    {{:ok, _}, chunks} = packed(%{"kind" => "folder", "path" => ctx.src})

    assert {:refused, :exists} = unpacked(chunks, %{"kind" => "folder", "path" => ctx.dst})
    assert File.ls!(ctx.dst) == ["mine.txt"]

    empty = Path.join(ctx.tmp, "may/empty")
    File.mkdir_p!(empty)
    assert {%{"ok" => true}, _} = unpacked(chunks, %{"kind" => "folder", "path" => empty})
    assert File.read!(Path.join(empty, "f")) == "x"
  end

  test "a folder that appears while the pack arrives is not written over", ctx do
    write(ctx.src, "f", "x")
    {{:ok, _}, chunks} = packed(%{"kind" => "folder", "path" => ctx.src})
    {got, _} = received(chunks, %{"kind" => "folder", "path" => ctx.dst})
    # Someone makes it between the check and the rename.
    write(ctx.dst, "theirs", "t")

    assert %{"ok" => false, "why" => why} = put_there(got)
    assert why =~ "there already"
    assert File.ls!(ctx.dst) == ["theirs"]
    # What came waits for another try, and goes when there is none.
    assert [_] = leftovers(ctx.tmp)
    Pack.ask("discard", %{"move" => "t"})
    assert leftovers(ctx.tmp) == []
    assert File.ls!(ctx.dst) == ["theirs"]
  end

  test "what was written is looked at where it lies: a file gone while the pack arrived fails it",
       ctx do
    for n <- 1..40, do: write(ctx.src, "d/f#{n}", :crypto.strong_rand_bytes(20_000))
    {{:ok, _}, chunks} = packed(%{"kind" => "folder", "path" => ctx.src})
    assert length(chunks) > 3
    next = input(chunks)
    {:ok, seen} = Agent.start_link(fn -> 0 end)

    # Something else empties the arriving folder when half has come: the
    # stream itself is whole, and its hash is right.
    meddling = fn ->
      if Agent.get_and_update(seen, &{&1, &1 + 1}) == div(length(chunks), 2) do
        [arriving] = leftovers(ctx.tmp)
        File.rm_rf!(Path.join(arriving, "d"))
      end

      next.()
    end

    {result, _} = received(meddling, %{"kind" => "folder", "path" => ctx.dst})
    assert %{"ok" => false} = result
    refute File.exists?(ctx.dst)
    # Sent again, it is whole.
    assert {%{"ok" => true}, _, _} = between(ctx.src, ctx.dst)
  end

  test "a link that goes away under it (reading exits) puts nothing in place", ctx do
    for n <- 1..20, do: write(ctx.src, "f#{n}", :crypto.strong_rand_bytes(20_000))
    {{:ok, _}, [first | _]} = packed(%{"kind" => "folder", "path" => ctx.src})
    {:ok, turn} = Agent.start_link(fn -> 0 end)

    gone = fn ->
      if Agent.get_and_update(turn, &{&1, &1 + 1}) == 0,
        do: {:ok, first},
        else: exit({:noproc, {GenServer, :call, [:link]}})
    end

    {result, _} = received(gone, %{"kind" => "folder", "path" => ctx.dst})
    assert %{"ok" => false, "why" => "The pack stopped arriving" <> _} = result
    refute File.exists?(ctx.dst)
  end

  test "neither end opens a folder outside the folders agents may start in", ctx do
    outside = Path.join(ctx.tmp, "elsewhere")
    write(outside, "f", "x")
    assert {:error, :outside} = Pack.sources(%{"kind" => "folder", "path" => outside})

    assert {:error, :outside} =
             Pack.place(%{"kind" => "folder", "path" => Path.join(outside, "new")})

    assert {:error, :outside} =
             Pack.place(%{
               "kind" => "folder",
               "path" => Path.join(ctx.src, "../../elsewhere/new")
             })

    assert {:error, :missing} =
             Pack.sources(%{"kind" => "folder", "path" => Path.join(ctx.tmp, "may/none")})
  end

  describe "a pack that is not what was sent" do
    setup ctx do
      for n <- 1..200, do: write(ctx.src, "d#{rem(n, 7)}/f#{n}", :crypto.strong_rand_bytes(4_000))
      {{:ok, _}, chunks} = packed(%{"kind" => "folder", "path" => ctx.src})
      %{bytes: IO.iodata_to_binary(chunks), unit: %{"kind" => "folder", "path" => ctx.dst}}
    end

    defp nothing_there(ctx) do
      refute File.exists?(ctx.dst)
      Pack.ask("discard", %{"move" => "t"})
      # The folder made above it on the way is gone again too.
      refute File.exists?(Path.dirname(ctx.dst))
      assert leftovers(ctx.tmp) == []
    end

    test "one wrong byte anywhere is caught, and nothing is put in place", ctx do
      size = byte_size(ctx.bytes)

      for at <- [0, 9, div(size, 3), div(size, 2), size - 40, size - 1] do
        <<head::binary-size(^at), byte, tail::binary>> = ctx.bytes
        wrong = <<head::binary, Bitwise.bxor(byte, 0x01), tail::binary>>
        {result, _} = unpacked([wrong], ctx.unit)
        assert %{"ok" => false} = result, "a wrong byte at #{at} of #{size} was not caught"
        nothing_there(ctx)
      end
    end

    test "a stream that ends early, cleanly or not, puts nothing in place", ctx do
      size = byte_size(ctx.bytes)

      for at <- [0, 5, div(size, 2), size - 1], ending <- [:eof, {:error, {:reset, :gone}}] do
        {result, _} = unpacked([binary_part(ctx.bytes, 0, at)], ctx.unit, [], Posix, ending)
        assert %{"ok" => false, "why" => why} = result
        assert why =~ "part-way"
        nothing_there(ctx)
      end
    end

    test "bytes after the end, or more than was said would come, are refused", ctx do
      assert {%{"ok" => false}, _} = unpacked([ctx.bytes, ctx.bytes], ctx.unit)
      nothing_there(ctx)
      assert {%{"ok" => false, "why" => why}, _} = unpacked([ctx.bytes], ctx.unit, max: 10_000)
      assert why =~ "More arrived"
      nothing_there(ctx)
    end

    test "the whole pack in tiny pieces still arrives", ctx do
      chunks = for <<chunk::binary-size(977) <- ctx.bytes>>, do: chunk
      rest = binary_part(ctx.bytes, length(chunks) * 977, rem(byte_size(ctx.bytes), 977))
      assert {%{"ok" => true, "files" => 200}, said} = unpacked(chunks ++ [rest], ctx.unit)

      assert Enum.map(said, & &1["at"]) |> Enum.reject(&is_nil/1) |> List.last() == "checking"

      assert listing(ctx.dst) == listing(ctx.src)
    end
  end

  defmodule Full do
    # A disk with room for 300 kB.
    @behaviour LoopyardRunner.Pack.Driver
    defdelegate available?, to: Posix
    defdelegate lstat(path), to: Posix
    defdelegate read_link(path), to: Posix
    defdelegate make_link(target, at), to: Posix
    defdelegate set(path, mode, mtime), to: Posix
    defdelegate free(path), to: Posix

    def write(io, data) do
      written = Process.get(:written, 0) + IO.iodata_length(data)
      Process.put(:written, written)
      if written > 300_000, do: {:error, :enospc}, else: Posix.write(io, data)
    end
  end

  test "a disk that fills up part-way leaves nothing, and says so", ctx do
    for n <- 1..50, do: write(ctx.src, "f#{n}", :crypto.strong_rand_bytes(20_000))
    {{:ok, _}, chunks} = packed(%{"kind" => "folder", "path" => ctx.src})

    {result, _} = unpacked(chunks, %{"kind" => "folder", "path" => ctx.dst}, [], Full)
    assert %{"ok" => false, "cleared" => true, "why" => "The disk filled up" <> _} = result
    refute File.exists?(ctx.dst)
    assert leftovers(ctx.tmp) == []
  end

  defmodule Entries do
    # Packs written by hand, as a sender that is not this code might.
    alias LoopyardRunner.Pack.Format

    # `list` as it is listed, `bodies` the bytes of its files in order.
    def pack(list, bodies, files, bytes) do
      list = IO.iodata_to_binary([Format.magic() | list])

      sent =
        for {body, n} <- Enum.with_index(bodies), do: [Format.start(n, 0), Format.some(body)]

      z = :zlib.open()
      :zlib.deflateInit(z)

      out =
        :zlib.deflate(
          z,
          [list, Format.listed(files, bytes, :crypto.hash(:sha256, list)), sent, Format.finish()],
          :finish
        )

      :zlib.close(z)
      [IO.iodata_to_binary(out)]
    end

    def x(name), do: Format.file(name, 0o644, 0, 1, :crypto.hash(:sha256, "x"))
  end

  test "an entry that is absolute, climbs out, or sits under a link is refused whole", ctx do
    alias LoopyardRunner.Pack.Format
    unit = %{"kind" => "folder", "path" => ctx.dst}
    outside = Path.join(ctx.tmp, "elsewhere")
    File.mkdir_p!(outside)

    bad = [
      [Entries.x("/etc/owned")],
      [Entries.x("../escaped")],
      [Entries.x("a/../../escaped")],
      [Format.dir("..", 0o755, 0)],
      [Entries.x("a//b")],
      # A link inside, then a file written through it, listed before or after.
      [Format.dir("d", 0o755, 0), Format.link("l", "d", 0), Entries.x("l/through")],
      [Format.dir("d", 0o755, 0), Entries.x("l/through"), Format.link("l", "d", 0)],
      # One name twice, and a file that is also a folder.
      [Entries.x("a"), Entries.x("a")],
      [Entries.x("a"), Entries.x("a/b")]
    ]

    for list <- bad do
      files = Enum.count(list, &(not match?([<<2, _::binary>> | _], &1)))
      bytes = Enum.count(list, &match?([<<3, _::binary>> | _], &1))
      pack = Entries.pack(list, List.duplicate("x", bytes), files, bytes)
      {result, _} = unpacked(pack, unit)
      assert %{"ok" => false, "why" => why} = result
      assert why =~ "may not be written"
      refute File.exists?(ctx.dst)
      assert File.ls!(outside) == []
      refute File.exists?(Path.join(ctx.tmp, "may/escaped"))
    end

    # The same writer, with a pack that is fine, is taken.
    good = [Format.dir("d", 0o755, 0), Entries.x("d/f")]
    assert {%{"ok" => true}, _} = unpacked(Entries.pack(good, ["x"], 1, 1), unit)
    File.rm_rf!(ctx.dst)
    # One whose counts are not its own, or whose file is another, is not.
    assert {%{"ok" => false, "why" => why}, _} = unpacked(Entries.pack(good, ["x"], 2, 1), unit)
    assert why =~ "counts differ"
    assert {%{"ok" => false, "why" => why}, _} = unpacked(Entries.pack(good, ["y"], 1, 1), unit)
    assert why =~ "hash differs"
    refute File.exists?(ctx.dst)
  end

  test "a file that changes while it is being packed stops the pack, and nothing is put in place",
       ctx do
    write(ctx.src, "a-first", "x")

    growing =
      write(
        ctx.src,
        "growing.log",
        :crypto.strong_rand_bytes(100_000) <> :binary.copy("line\n", 200_000)
      )

    {:ok, sources} = Pack.sources(%{"kind" => "folder", "path" => ctx.src})
    {:ok, agent} = Agent.start_link(fn -> [] end)

    # Something else writes to it as the first bytes of the pack go out.
    out = fn bytes ->
      File.write!(growing, "more\n", [:append])
      File.touch!(growing, System.os_time(:second) + 60)
      Agent.update(agent, &[bytes | &1])
    end

    assert {:error, "growing.log changed while it was being packed."} =
             Pack.pack(Posix, sources, out, input([@nothing]))

    chunks = agent |> Agent.get(& &1) |> Enum.reverse()

    {result, _} = unpacked(chunks, %{"kind" => "folder", "path" => ctx.dst})
    assert %{"ok" => false, "why" => "growing.log changed while it was being packed."} = result
    refute File.exists?(ctx.dst)
  end

  test "a file that changes while the list is made is named too, with nothing sent before", ctx do
    path = write(ctx.src, "big.bin", :crypto.strong_rand_bytes(1_000_000))
    {:ok, [{:tree, _, _, _}] = sources} = Pack.sources(%{"kind" => "folder", "path" => ctx.src})

    defmodule Moving do
      defdelegate read_link(path), to: Posix

      # Each look at a file finds it larger than the last.
      def lstat(path) do
        n = System.unique_integer([:positive, :monotonic])
        with {:ok, %{type: :file} = stat} <- Posix.lstat(path), do: {:ok, %{stat | mtime: n}}
      end
    end

    assert File.exists?(path)
    {:ok, agent} = Agent.start_link(fn -> [] end)
    out = fn bytes -> Agent.update(agent, &[bytes | &1]) end
    assert {:error, "big.bin changed" <> _} = Pack.pack(Moving, sources, out, input([]))

    {result, _} =
      unpacked(agent |> Agent.get(& &1) |> Enum.reverse(), %{
        "kind" => "folder",
        "path" => ctx.dst
      })

    assert %{"ok" => false, "why" => "big.bin changed while it was being packed."} = result
  end

  describe "a git worktree" do
    defp git(dir, args) do
      env = [{"GIT_CONFIG_GLOBAL", "/dev/null"}, {"GIT_CONFIG_SYSTEM", "/dev/null"}]

      id = [
        "-c",
        "user.name=T",
        "-c",
        "user.email=t@example.com",
        "-c",
        "init.defaultBranch=main"
      ]

      {out, 0} = System.cmd("git", id ++ args, cd: dir, env: env, stderr_to_stdout: true)
      out
    end

    setup ctx do
      main = Path.join(ctx.tmp, "may/org/shop")
      write(main, "README.md", "shop\n")
      write(main, ".gitignore", "ignored/\n.env\n")
      git(main, ~w(init -q))
      git(main, ~w(add -A))
      git(main, ~w(commit -qm first))
      tree = Path.join(ctx.tmp, "may/org/shop-feature")
      git(main, ["worktree", "add", "-q", "-b", "feature", tree])
      write(tree, "feature.txt", "committed\n")
      git(tree, ~w(add -A))
      git(tree, ~w(commit -qm feature))
      # Work in progress: staged, unstaged, untracked and ignored.
      write(tree, "README.md", "shop, changed\n")
      write(tree, "staged.txt", "staged\n")
      git(tree, ~w(add staged.txt))
      write(tree, "untracked.txt", "new\n")
      write(tree, ".env", "SECRET=1\n")
      write(tree, "ignored/build.o", "obj")
      # The main checkout moves on, on its own branch.
      write(main, "main-only.txt", "m\n")
      git(main, ~w(add -A))
      git(main, ~w(commit -qm on-main))
      %{main: main, tree: tree}
    end

    test "arrives as a repository of its own, with the same work in it, and the old one untouched",
         ctx do
      seen = fn dir ->
        %{
          status: git(dir, ~w(status --porcelain=v1 --branch --ignored)),
          diff: git(dir, ~w(diff)),
          staged: git(dir, ~w(diff --cached)),
          log: git(dir, ~w(log --format=%H%s feature)),
          head: git(dir, ~w(rev-parse HEAD))
        }
      end

      before = seen.(ctx.tree)
      files_before = listing(ctx.tree)
      main_before = listing(ctx.main)
      assert Pack.worktree(ctx.tree)

      dst = Path.join(ctx.tmp, "may/arrived/shop-feature")
      {_sent, result} = carry(ctx.tree, dst)
      assert %{"ok" => true} = result

      # Nothing on the machine it left changed: the worktree, or the repository it is of.
      assert listing(ctx.tree) == files_before
      assert listing(ctx.main) == main_before

      # Every file but git's own is byte for byte what it was.
      strip = fn list ->
        Map.reject(list, fn {name, _} -> name == ".git" or String.starts_with?(name, ".git/") end)
      end

      assert strip.(listing(dst)) == strip.(files_before)

      # It needs nothing else: git says the same of it with the old one gone from view.
      assert File.dir?(Path.join(dst, ".git"))
      assert seen.(dst) == before
      assert git(dst, ~w(fsck --no-dangling)) |> String.trim() == ""
      assert git(dst, ~w(rev-parse --git-common-dir)) |> String.trim() == ".git"
      # The other branch's history came too, but no worktree is registered.
      assert git(dst, ~w(log --format=%s main)) =~ "on-main"
      assert git(dst, ~w(worktree list)) |> String.split("\n", trim: true) |> length() == 1
      # And the repository it came from lists the same worktrees as before.
      assert git(ctx.main, ~w(worktree list)) =~ "shop-feature"
    end

    # --- the same repository is on the new machine: it joins it there ---

    defp seen(dir) do
      %{
        status: git(dir, ~w(status --porcelain=v1 --branch --ignored)),
        diff: git(dir, ~w(diff)),
        staged: git(dir, ~w(diff --cached)),
        log: git(dir, ~w(log --format=%H%s feature)),
        head: git(dir, ~w(rev-parse HEAD))
      }
    end

    defp no_git(list),
      do:
        Map.reject(list, fn {name, _} -> name == ".git" or String.starts_with?(name, ".git/") end)

    # The repository as another machine has it: a clone made before the
    # worktree's last commit, so it lacks that one.
    defp elsewhere(ctx, at \\ "may/a-two/shop") do
      there = Path.join(ctx.tmp, at)
      File.mkdir_p!(Path.dirname(there))
      git(ctx.tmp, ["clone", "-q", "--no-hardlinks", ctx.main, there])
      write(ctx.tree, "later.txt", "a commit the other machine has not got\n")
      git(ctx.tree, ~w(add later.txt))
      # Only that file: what else is staged stays staged.
      git(ctx.tree, ~w(commit -qm later later.txt))
      there
    end

    defp join(ctx, there, dst, opts \\ []) do
      facts = Pack.Git.facts(ctx.tree)
      ask = Map.merge(facts, %{"same" => opts[:same], "branch" => facts["branch"]})
      found = Pack.ask("repo", ask)
      assert found["found"] == there

      from = %{"kind" => "folder", "path" => ctx.tree, "attach" => %{"have" => found["have"]}}

      to = %{
        "kind" => "folder",
        "path" => dst,
        "attach" => %{"repo" => there, "head" => facts["head"], "branch" => facts["branch"]}
      }

      {{:ok, sent}, chunks} = packed(from)

      {result, _} =
        if opts[:again],
          do: {again(from, to), nil},
          else: unpacked(chunks, to, move: opts[:move] || "join")

      {facts, found, sent, result}
    end

    # Its machine has some of it, and says so.
    defp again(from, to) do
      {%{"ok" => true} = got, %{"have" => [_ | _]}, _} = between(from, to, move: "again")
      part = got |> Map.take(~w(files bytes sha)) |> Map.put("id", "t-1")
      Pack.ask("place", %{"move" => "again", "units" => [part]})
    end

    test "joins the repository that is on the new machine, and nothing in it is rewritten", ctx do
      there = elsewhere(ctx)
      {own, _common} = Pack.worktree(ctx.tree)
      before = seen(ctx.tree)
      index = File.read!(Path.join(own, "index"))
      files_before = listing(ctx.tree)
      main_before = listing(ctx.main)
      there_before = no_git(listing(there))
      there_main = git(there, ~w(rev-parse main))

      facts = Pack.Git.facts(ctx.tree)
      assert facts["branch"] == "feature" and facts["main"] == ctx.main
      found = Pack.ask("repo", Map.put(facts, "same", there))
      assert %{"found" => ^there, "checked_out" => nil, "branch_at" => nil} = found

      # One commit is not there yet, and only that is counted to be sent.
      assert %{"ok" => true, "commits" => 1, "continues" => true} =
               Pack.ask("lacking", %{"path" => ctx.tree, "have" => found["have"]})

      dst = Path.join(ctx.tmp, "may/a-two/shop-feature")
      {_facts, _found, sent, result} = join(ctx, there, dst)
      assert %{"ok" => true} = result

      # The whole history did not travel: the pack is the folder and one commit.
      {{:ok, whole}, _} = packed(%{"kind" => "folder", "path" => ctx.tree})
      assert sent.files < whole.files

      # Nothing on the machine it left changed, git's own files included.
      assert listing(ctx.tree) == files_before
      assert listing(ctx.main) == main_before
      assert Path.wildcard(Path.join(ctx.tmp, "state/moves/riding/*")) == []

      # Every file is byte for byte what it was, with its mode and time.
      assert no_git(listing(dst)) == no_git(files_before)
      # It is a worktree of the repository there, by one line in a file...
      admin = Path.join(there, ".git/worktrees/shop-feature")
      assert File.read!(Path.join(dst, ".git")) == "gitdir: #{admin}\n"
      # ...and its index is the very bytes that were sent: git has not touched it.
      assert File.read!(Path.join(admin, "index")) == index
      refute File.exists?(Path.join(admin, "loopyard-arriving.bundle"))

      # Git says the same of it as of the old one: branch, staged, unstaged,
      # untracked, ignored, history.
      assert seen(dst) == before
      assert git(dst, ~w(rev-parse --git-common-dir)) |> String.trim() == Path.join(there, ".git")
      assert git(there, ~w(worktree list)) =~ dst
      assert git(there, ~w(fsck --no-dangling)) |> String.trim() == ""
      # The repository there is as it was, but for the branch that came.
      assert no_git(listing(there)) == there_before
      assert git(there, ~w(rev-parse main)) == there_main
      assert git(there, ~w(rev-parse feature)) == before.head
      # What was staged can be committed there: its objects came too.
      git(dst, ~w(commit -qm staged-work))
      assert git(dst, ~w(show --stat --format=%s HEAD)) =~ "staged.txt"
    end

    test "a move that is put back leaves the repository there as it was: nothing registered",
         ctx do
      there = elsewhere(ctx)
      refs = git(there, ~w(for-each-ref))
      dst = Path.join(ctx.tmp, "may/a-two/shop-feature")
      {_, _, _, result} = join(ctx, there, dst, move: "back")
      assert result["ok"]
      assert git(there, ~w(worktree list)) =~ dst

      assert %{"ok" => true} = Pack.ask("discard", %{"move" => "back"})
      refute File.exists?(dst)
      assert File.ls(Path.join(there, ".git/worktrees")) in [{:ok, []}, {:error, :enoent}]
      assert git(there, ~w(for-each-ref)) == refs
      assert git(there, ~w(worktree list)) |> String.split("\n", trim: true) |> length() == 1
    end

    test "held with other parts, it is registered only when all of them are placed", ctx do
      there = elsewhere(ctx)
      facts = Pack.Git.facts(ctx.tree)
      found = Pack.ask("repo", Map.put(facts, "same", there))
      dst = Path.join(ctx.tmp, "may/a-two/shop-feature")
      from = %{"kind" => "folder", "path" => ctx.tree, "attach" => %{"have" => found["have"]}}
      attach = %{"repo" => there, "head" => facts["head"], "branch" => "feature"}
      {{:ok, _}, chunks} = packed(from)

      {%{"ok" => true, "held" => true} = got, _} =
        received(chunks, %{"kind" => "folder", "path" => dst, "attach" => attach},
          move: "h1",
          part: "h1-1"
        )

      refs = git(there, ~w(for-each-ref))
      refute File.exists?(Path.join(there, ".git/worktrees"))
      part = got |> Map.take(~w(files bytes sha)) |> Map.put("id", "h1-1")
      gone = %{"id" => "h1-2", "files" => 1, "bytes" => 1, "sha" => "00"}

      # Another part is missing: nothing is registered, and this one waits.
      assert %{"ok" => false} = Pack.ask("place", %{"move" => "h1", "units" => [part, gone]})
      refute File.exists?(dst)
      refute File.exists?(Path.join(there, ".git/worktrees"))
      assert git(there, ~w(for-each-ref)) == refs
      assert %{"ok" => true} = Pack.ask("place", %{"move" => "h1", "units" => [part]})
      assert git(there, ~w(worktree list)) =~ dst
    end

    test "a runner stopped as it registered it: that is undone, and it goes on from what is there",
         ctx do
      there = elsewhere(ctx)
      before = seen(ctx.tree)
      refs = git(there, ~w(for-each-ref))
      dst = Path.join(ctx.tmp, "may/a-two/shop-feature")
      {_, _, _, result} = join(ctx, there, dst, move: "again")
      assert result["ok"]
      # As it was before the runner had written down that it was done.
      ledger = Path.join(ctx.tmp, "state/moves/again.json")
      listed = JSON.decode!(File.read!(ledger))
      [temp] = listed["temps"]

      File.write!(
        ledger,
        JSON.encode!(Map.merge(listed, %{"answer" => nil, "putting" => [[temp, dst]]}))
      )

      assert :ok = Pack.sweep()
      refute File.exists?(dst)
      assert File.dir?(temp)
      assert git(there, ~w(for-each-ref)) == refs
      assert git(there, ~w(worktree list)) |> String.split("\n", trim: true) |> length() == 1

      {_, _, _, result} = join(ctx, there, dst, move: "again", again: true)
      assert result["ok"]
      assert seen(dst) == before
      assert git(there, ~w(worktree list)) |> String.split("\n", trim: true) |> length() == 2
    end

    test "its branch checked out there already: said before anything is sent, and refused if it happens meanwhile",
         ctx do
      there = elsewhere(ctx)
      facts = Pack.Git.facts(ctx.tree)
      found = Pack.ask("repo", Map.put(facts, "same", there))
      # Someone checks the branch out there.
      git(there, ~w(checkout -q -b feature origin/feature))
      assert %{"checked_out" => ^there} = Pack.ask("repo", Map.put(facts, "same", there))

      dst = Path.join(ctx.tmp, "may/a-two/shop-feature")
      from = %{"kind" => "folder", "path" => ctx.tree, "attach" => %{"have" => found["have"]}}
      attach = %{"repo" => there, "head" => facts["head"], "branch" => "feature"}
      {{:ok, _}, chunks} = packed(from)

      {result, _} =
        unpacked(chunks, %{"kind" => "folder", "path" => dst, "attach" => attach}, move: "c1")

      assert %{"ok" => false, "why" => "Branch feature is checked out at" <> _} = result
      refute File.exists?(dst)
      refute File.exists?(Path.join(there, ".git/worktrees"))
    end

    test "its branch there has other commits: it does not continue it, and is not put over it",
         ctx do
      there = elsewhere(ctx)
      git(there, ~w(branch feature origin/main))
      write(there, "theirs.txt", "t\n")
      git(there, ~w(add theirs.txt))
      git(there, ~w(commit -qm theirs))
      git(there, ~w(branch -f feature HEAD))
      facts = Pack.Git.facts(ctx.tree)
      found = Pack.ask("repo", Map.put(facts, "same", there))
      assert is_binary(found["branch_at"]) and found["checked_out"] == nil

      assert %{"continues" => false} =
               Pack.ask("lacking", %{
                 "path" => ctx.tree,
                 "have" => found["have"],
                 "branch_at" => found["branch_at"]
               })

      dst = Path.join(ctx.tmp, "may/a-two/shop-feature")
      from = %{"kind" => "folder", "path" => ctx.tree, "attach" => %{"have" => found["have"]}}
      attach = %{"repo" => there, "head" => facts["head"], "branch" => "feature"}
      {{:ok, _}, chunks} = packed(from)
      {result, _} = unpacked(chunks, %{"kind" => "folder", "path" => dst, "attach" => attach})
      assert %{"ok" => false, "why" => why} = result
      assert why =~ "has commits this worktree does not have"
      assert git(there, ~w(rev-parse feature)) |> String.trim() == found["branch_at"]
      refute File.exists?(dst)
    end

    test "the history travels once: a second worktree joins the first one that arrived", ctx do
      other = Path.join(ctx.tmp, "may/org/shop-other")
      git(ctx.main, ["worktree", "add", "-q", "-b", "other", other])
      # No repository there yet: the first arrives whole, the old way.
      first = Path.join(ctx.tmp, "may/a-two/shop-feature")
      facts = Pack.Git.facts(ctx.tree)

      assert %{"ok" => true, "found" => nil} =
               Pack.ask("repo", Map.put(facts, "roots", ["0" |> String.duplicate(40)]))

      {_sent, result} = carry(ctx.tree, first)
      assert result["ok"]

      # The second finds it by the history they share, and joins it.
      facts = Pack.Git.facts(other)
      found = Pack.ask("repo", facts)
      assert found["found"] == first
      second = Path.join(ctx.tmp, "may/a-two/shop-other")
      from = %{"kind" => "folder", "path" => other, "attach" => %{"have" => found["have"]}}
      attach = %{"repo" => first, "head" => facts["head"], "branch" => "other"}
      {{:ok, sent}, chunks} = packed(from)
      {result, _} = unpacked(chunks, %{"kind" => "folder", "path" => second, "attach" => attach})
      assert result["ok"]
      # Only its own files came: README, .gitignore, main-only and its git folder.
      assert sent.files < 12
      assert git(first, ~w(worktree list)) =~ second
      assert git(second, ~w(status --porcelain)) == git(other, ~w(status --porcelain))
      assert git(second, ~w(rev-parse HEAD)) == git(other, ~w(rev-parse HEAD))
    end

    test "a worktree in the middle of a merge does not join: it travels whole", ctx do
      {own, _} = Pack.worktree(ctx.tree)
      File.write!(Path.join(own, "MERGE_HEAD"), git(ctx.main, ~w(rev-parse HEAD)))
      assert Pack.Git.facts(ctx.tree) == nil
    end

    test "the repository itself travels as it is", ctx do
      dst = Path.join(ctx.tmp, "may/arrived/shop")
      {_sent, result} = carry(ctx.main, dst)
      assert result["ok"]
      assert listing(dst) == listing(ctx.main)
      assert git(dst, ~w(status --porcelain)) == git(ctx.main, ~w(status --porcelain))
    end
  end

  describe "loose files" do
    test "never take the place of one that differs: the arriving one is put beside it", ctx do
      write(ctx.src, "CLAUDE.md", "from the old machine\n")
      write(ctx.src, "same.txt", "same\n")
      write(ctx.src, "new.txt", "new\n")
      write(ctx.src, "Makefile", "old\n")
      write(ctx.src, "project/inside.txt", "not loose\n")
      write(ctx.dst, "CLAUDE.md", "already here\n")
      write(ctx.dst, "same.txt", "same\n")
      write(ctx.dst, "Makefile", "here\n")
      write(ctx.dst, "theirs/kept.txt", "k")

      {{:ok, sent}, chunks} = packed(%{"kind" => "loose", "path" => ctx.src})
      assert sent.files == 4
      {result, _} = unpacked(chunks, %{"kind" => "loose", "path" => ctx.dst})

      assert %{"ok" => true, "beside" => beside} = result

      assert Enum.sort_by(beside, & &1["kept"]) == [
               %{"kept" => "CLAUDE.md", "arrived" => "CLAUDE.arrived.md"},
               %{"kept" => "Makefile", "arrived" => "Makefile.arrived"}
             ]

      assert File.read!(Path.join(ctx.dst, "CLAUDE.md")) == "already here\n"
      assert File.read!(Path.join(ctx.dst, "CLAUDE.arrived.md")) == "from the old machine\n"
      assert File.read!(Path.join(ctx.dst, "new.txt")) == "new\n"
      assert File.read!(Path.join(ctx.dst, "theirs/kept.txt")) == "k"
      refute File.exists?(Path.join(ctx.dst, "project"))
      assert leftovers(ctx.tmp) == []
    end
  end

  describe "a coding agent's session record" do
    setup ctx do
      claude = Path.join(ctx.tmp, "claude")
      Application.put_env(:loopyard_runner, :claude_dir, claude)
      on_exit(fn -> Application.delete_env(:loopyard_runner, :claude_dir) end)
      %{claude: claude}
    end

    test "Claude Code's is found by its folder's path, and arrives under the new folder's", ctx do
      was = Path.join(ctx.tmp, "may/old place/shop.v2")
      now = Path.join(ctx.tmp, "may/new_place/shop")
      File.mkdir_p!(was)
      File.mkdir_p!(now)
      assert Pack.claude_name("/Users/me/my.proj_x/a b") == "-Users-me-my-proj-x-a-b"

      from = Path.join([ctx.claude, "projects", Pack.claude_name(was)])

      line =
        ~s|{"type":"user","cwd":#{JSON.encode!(was)},"message":{"content":"look in #{was}/lib"}}\n|

      write(from, "sess-1.jsonl", line <> ~s|{"cwd":#{JSON.encode!(was <> "/sub")}}\n|)
      write(from, "sess-1/subagents/agent-a.jsonl", ~s|{"cwd":#{JSON.encode!(was)}}\n|)
      write(from, "another.jsonl", "not ours\n")

      unit = %{"kind" => "session", "harness" => "claude", "session" => "sess-1"}
      {{:ok, sent}, chunks} = packed(Map.put(unit, "cwd", was))
      assert sent.files == 2

      {result, _} = unpacked(chunks, Map.merge(unit, %{"cwd" => now, "was" => was}))
      assert result["ok"]

      to = Path.join([ctx.claude, "projects", Pack.claude_name(now)])
      assert Enum.sort(File.ls!(to)) == ["sess-1", "sess-1.jsonl"]
      text = File.read!(Path.join(to, "sess-1.jsonl"))
      # The folder each line says it worked in is the new one; what was said is as it was.
      assert text =~ ~s|"cwd":#{JSON.encode!(now)},|
      assert text =~ ~s|"cwd":#{JSON.encode!(now <> "/sub")}|
      assert text =~ "look in #{was}/lib"
      assert File.read!(Path.join(to, "sess-1/subagents/agent-a.jsonl")) =~ JSON.encode!(now)
      # The old machine's record is as it was.
      assert File.read!(Path.join(from, "sess-1.jsonl")) =~ ~s|"cwd":#{JSON.encode!(was)},|
    end

    test "one that is not there packs as nothing; an id that is no id is refused", ctx do
      unit = %{"kind" => "session", "harness" => "claude", "cwd" => ctx.src}
      assert {{:ok, %{files: 0}}, _} = packed(Map.put(unit, "session", "none"))
      assert {:error, :not_understood} = Pack.sources(Map.put(unit, "session", "../../etc"))

      assert {:error, :not_understood} =
               Pack.sources(%{
                 "kind" => "session",
                 "harness" => "other",
                 "session" => "a",
                 "cwd" => "/"
               })
    end

    test "Gemini's comes with the sub-agents it started, and theirs; no id reaches outside",
         ctx do
      home = Path.join([LoopyardRunner.state_dir(), "antigravity", "acct-g"])
      cli = "antigravity-cli"
      write(home, "#{cli}/conversations/one.db", "1")
      write(home, "#{cli}/brain/one/.system_generated/subagents/two.json", "{}")
      write(home, "#{cli}/conversations/two.db", "2")
      write(home, "#{cli}/brain/two/.system_generated/subagents/three.json", "{}")
      # One that names the first again is not walked for ever.
      write(home, "#{cli}/brain/two/.system_generated/subagents/one.json", "{}")
      write(home, "#{cli}/conversations/three.db", "3")
      write(home, "#{cli}/conversations/other.db", "no")
      _ = ctx

      unit = %{
        "kind" => "session",
        "harness" => "gemini",
        "session" => "one",
        "account" => "acct-g"
      }

      assert {:ok, ^home, files} = Pack.session(unit)
      names = Enum.map(files, &elem(&1, 0))

      for id <- ~w(one two three),
          do: assert("#{cli}/conversations/#{id}.db" in names)

      refute "#{cli}/conversations/other.db" in names

      assert Pack.session(%{unit | "account" => "../acct-g"}) == :error
      assert Pack.session(%{unit | "session" => "*"}) == :error
      assert Pack.session(Map.delete(unit, "account")) == :error
      assert Pack.session(%{unit | "harness" => "unheard-of"}) == :error
    end

    test "Codex's is found by the session's id under the account's home", ctx do
      home = Path.join(ctx.tmp, "state/codex/acct1")
      write(home, "sessions/2026/12/23/rollout-2026-12-23T10-00-00-abc-123.jsonl", "{}\n")
      write(home, "sessions/2026/12/23/rollout-2026-12-23T11-00-00-zzz-999.jsonl", "{}\n")
      write(home, "auth.json", "secret")

      unit = %{
        "kind" => "session",
        "harness" => "codex",
        "session" => "abc-123",
        "account" => "acct1"
      }

      {{:ok, sent}, chunks} = packed(unit)
      assert sent.files == 1
      File.rm_rf!(home)
      assert {%{"ok" => true}, _} = unpacked(chunks, unit)

      assert Path.wildcard(Path.join(home, "**/*.jsonl")) |> Enum.map(&Path.basename/1) == [
               "rollout-2026-12-23T10-00-00-abc-123.jsonl"
             ]

      refute File.exists?(Path.join(home, "auth.json"))
    end
  end

  test "an owner's attached files arrive in place of the ones there", ctx do
    files = Path.join(ctx.tmp, "state/files/agent1")
    write(files, "photo.jpg", "new photo")
    write(files, "notes.txt", "n")
    unit = %{"kind" => "files", "owner" => "agent1"}
    {{:ok, _}, chunks} = packed(unit)
    File.write!(Path.join(files, "photo.jpg"), "an older copy")
    File.rm!(Path.join(files, "notes.txt"))

    assert {%{"ok" => true}, _} = unpacked(chunks, unit)
    assert File.read!(Path.join(files, "photo.jpg")) == "new photo"
    assert File.read!(Path.join(files, "notes.txt")) == "n"
    assert {:error, :not_understood} = Pack.sources(%{"kind" => "files", "owner" => "../x"})
  end

  describe "what a move put in place" do
    test "is taken away again when the move does not finish, and nothing else is", ctx do
      write(ctx.src, "f", "x")
      write(Path.join(ctx.tmp, "may/there"), "someone-elses.txt", "keep")
      {{:ok, _}, chunks} = packed(%{"kind" => "folder", "path" => ctx.src})
      deep = Path.join(ctx.tmp, "may/there/a/b/dst")

      assert {%{"ok" => true}, _} =
               received(chunks, %{"kind" => "folder", "path" => ctx.dst}, move: "m1", part: "a")

      assert {%{"ok" => true} = got, _} =
               received(chunks, %{"kind" => "folder", "path" => deep}, move: "m1", part: "b")

      got = Map.take(got, ~w(files bytes sha))
      parts = for id <- ["a", "b"], do: Map.put(got, "id", id)
      assert %{"ok" => true} = Pack.ask("place", %{"move" => "m1", "units" => parts})

      assert File.exists?(Path.join(deep, "f"))

      assert %{"ok" => true, "removed" => 2} = Pack.ask("discard", %{"move" => "m1"})
      refute File.exists?(ctx.dst)
      refute File.exists?(Path.join(ctx.tmp, "may/there/a"))
      assert File.read!(Path.join(ctx.tmp, "may/there/someone-elses.txt")) == "keep"
      # Asked again, or for a move that never was, nothing happens.
      assert %{"ok" => true, "removed" => 0} = Pack.ask("discard", %{"move" => "m1"})
    end

    test "is kept once the move is settled", ctx do
      write(ctx.src, "f", "x")
      {{:ok, _}, chunks} = packed(%{"kind" => "folder", "path" => ctx.src})

      assert {%{"ok" => true}, _} =
               unpacked(chunks, %{"kind" => "folder", "path" => ctx.dst}, move: "m2")

      assert %{"ok" => true} = Pack.ask("settle", %{"move" => "m2"})
      assert %{"removed" => 0} = Pack.ask("discard", %{"move" => "m2"})
      assert File.exists?(Path.join(ctx.dst, "f"))
    end

    test "asked for twice (the first answer was lost), it says the same and does nothing more",
         ctx do
      write(ctx.src, "f", "x")
      {{:ok, _}, chunks} = packed(%{"kind" => "folder", "path" => ctx.src})
      {got, _} = received(chunks, %{"kind" => "folder", "path" => ctx.dst})
      assert %{"ok" => true} = answer = put_there(got)
      write(ctx.dst, "since", "its agent works there")
      assert put_there(got) == answer
      # So does a runner that started since.
      assert :ok = Pack.sweep()
      assert put_there(got) == answer
      assert Enum.sort(File.ls!(ctx.dst)) == ["f", "since"]
    end
  end

  describe "a pack that goes on" do
    setup ctx do
      for n <- 1..400,
          do: write(ctx.src, "d#{rem(n, 7)}/f#{n}", :crypto.strong_rand_bytes(4_000))

      File.ln_s!("d1", Path.join(ctx.src, "link"))
      File.mkdir_p!(Path.join(ctx.src, "nothing/in/it"))
      write(ctx.src, "empty", "")
      File.chmod!(Path.join(ctx.src, "d3"), 0o500)
      on_exit(fn -> System.cmd("chmod", ["-R", "u+rwX", ctx.tmp]) end)
      :ok
    end

    defp arriving(ctx) do
      [temp] = leftovers(ctx.tmp)
      temp
    end

    test "gets only what had not arrived, however often it is cut", ctx do
      {cut, had, first} = between(ctx.src, ctx.dst, cut_after: 700_000)
      assert %{"ok" => false, "cut" => _} = cut
      # Only the link and the empty file, which are made from the list.
      assert %{"have" => [[400, 400]], "parts" => []} = had
      assert first > 700_000
      refute File.exists?(ctx.dst)

      {%{"ok" => false}, %{"have" => [[0, last] | _]}, _} =
        between(ctx.src, ctx.dst, cut_after: 500_000)

      assert last in 100..250

      {got, %{"have" => [[0, more] | _]}, rest} = between(ctx.src, ctx.dst)
      assert %{"ok" => true, "files" => 402} = got
      assert more > last
      assert rest < 1_000_000
      assert %{"ok" => true} = put_there(got)
      assert listing(ctx.dst) == listing(ctx.src)
      assert leftovers(ctx.tmp) == []
    end

    test "trusts nothing of what lies there: changed, half-written, odd or replaced by a link",
         ctx do
      {%{"ok" => true}, _, _} = between(ctx.src, ctx.dst)
      temp = arriving(ctx)
      outside = write(ctx.tmp, "outside", "mine")
      path = &Path.join(temp, &1)
      # The same size and time, other bytes.
      %{mtime: at} = File.stat!(path.("d1/f1"))
      File.write!(path.("d1/f1"), :binary.copy("z", 4_000))
      File.touch!(path.("d1/f1"), at)
      File.write!(path.("d2/f2"), "half")
      File.rm!(path.("d4/f4"))
      File.ln_s!(outside, path.("d4/f4"))
      File.rm_rf!(path.("d5"))
      File.ln_s!(ctx.tmp, path.("d5"))
      File.mkdir_p!(path.("not/listed"))
      File.write!(path.("not/listed/f"), "x")
      File.rm!(path.("link"))
      File.ln_s!("/etc", path.("link"))
      File.chmod!(path.("d6/f6"), 0o777)
      # Changed there since, and gone from there.
      write(ctx.src, "d0/f7", "changed since")
      File.rm!(Path.join(ctx.src, "d0/f14"))

      {got, had, _} = between(ctx.src, ctx.dst)
      assert %{"ok" => true, "files" => 401} = got
      kept = had["have"] |> Enum.map(fn [from, to] -> to - from + 1 end) |> Enum.sum()
      # 401 with the link, 400 files: all but f1, f2, f4, f7 and d5's.
      assert kept == 399 - 3 - 1 - length(File.ls!(Path.join(ctx.src, "d5"))) + 1
      assert %{"ok" => true} = put_there(got)
      assert listing(ctx.dst) == listing(ctx.src)
      assert File.read!(outside) == "mine"
    end

    test "goes on inside a large file where that begins as it does, and from its start where not",
         ctx do
      big = :crypto.strong_rand_bytes(30_000_000)
      write(ctx.src, "a-big", big)
      {%{"ok" => false}, _, _} = between(ctx.src, ctx.dst, cut_after: 20_000_000)
      half = File.stat!(Path.join(arriving(ctx), "a-big")).size
      assert half in 15_000_000..20_000_000
      kept = File.read!(Path.join(arriving(ctx), "a-big"))

      {%{"ok" => false}, %{"parts" => [[0, ^half, _]]}, sent} =
        between(ctx.src, ctx.dst, cut_after: 1_000_000)

      assert sent < 1_200_000

      # The last of it never reached the disk.
      File.write!(Path.join(arriving(ctx), "a-big"), [
        binary_part(kept, 0, 15_000_000),
        <<0::size(8_000)>>
      ])

      {%{"ok" => true} = got, %{"parts" => [[0, 15_001_000, _]]}, sent} =
        between(ctx.src, ctx.dst)

      assert sent > 30_000_000
      assert %{"ok" => true} = put_there(got)
      assert listing(ctx.dst) == listing(ctx.src)
    end

    test "to another place on this machine, what was in the first is not left", ctx do
      {%{"ok" => false}, _, _} = between(ctx.src, ctx.dst, cut_after: 700_000)
      # Beside the first one it is the same folder that waits.
      beside = Path.join(Path.dirname(ctx.dst), "other")

      {%{"ok" => false}, %{"have" => [[0, _] | _]}, _} =
        between(ctx.src, beside, cut_after: 700_000)

      assert Pack.arrived("t") > 700_000

      elsewhere = Path.join(ctx.tmp, "may/elsewhere/dst")
      {%{"ok" => true} = got, %{"have" => [[400, 400]]}, _} = between(ctx.src, elsewhere)
      assert %{"ok" => true} = put_there(got)
      assert leftovers(ctx.tmp) == []
      assert %{"ok" => true} = Pack.ask("settle", %{"move" => "t"})
      assert listing(elsewhere) == listing(ctx.src)
    end

    test "what arrived stays through a runner's restart, for a day", ctx do
      {%{"ok" => false}, _, _} = between(ctx.src, ctx.dst, cut_after: 700_000)
      ledger = Path.join(ctx.tmp, "state/moves/t.json")
      assert :ok = Pack.sweep()
      assert [_] = leftovers(ctx.tmp)

      File.touch!(ledger, System.os_time(:second) - 80_000)
      assert :ok = Pack.sweep()
      assert [_] = leftovers(ctx.tmp)

      File.touch!(ledger, System.os_time(:second) - 90_000)
      assert :ok = Pack.sweep()
      assert leftovers(ctx.tmp) == []
      refute File.exists?(ledger)
      refute File.exists?(Path.dirname(ctx.dst))
    end

    test "a machine that is taken away keeps none of it, however new", ctx do
      {%{"ok" => false}, _, _} = between(ctx.src, ctx.dst, cut_after: 700_000)
      assert :ok = Pack.sweep(wait: 5_000)
      assert leftovers(ctx.tmp) == []
      assert Pack.Away.left() == []
    end

    test "a disk that fills up as it goes on leaves nothing at all of the move", ctx do
      {%{"ok" => false}, _, _} = between(ctx.src, ctx.dst, cut_after: 700_000)
      {got, _, _} = between(ctx.src, ctx.dst, driver: Full)
      assert %{"ok" => false, "cleared" => true} = got
      refute File.exists?(ctx.dst)
      assert leftovers(ctx.tmp) == []
      assert Path.wildcard(Path.join(ctx.tmp, "state/moves/*.json")) == []
    end

    test "a runner stopped as it put things in place takes them out again, and it goes on from there",
         ctx do
      {%{"ok" => true} = got, _, _} = between(ctx.src, ctx.dst)
      temp = arriving(ctx)
      # As `commit/2` leaves it, stopped right after the rename.
      Pack.note("t", "putting", [[temp, ctx.dst]])
      File.rename!(temp, ctx.dst)
      assert :ok = Pack.sweep()
      refute File.exists?(ctx.dst)
      assert arriving(ctx) == temp
      assert %{"ok" => true} = put_there(got)
      assert listing(ctx.dst) == listing(ctx.src)
    end

    test "a folder a runner from before had finished is never touched", ctx do
      write(ctx.dst, "work", "its agent's")
      Pack.note("old", "placed", [ctx.dst])
      ledger = Path.join(ctx.tmp, "state/moves/old.json")
      # As that runner wrote it.
      File.write!(ledger, JSON.encode!(%{"temps" => [], "held" => [], "placed" => [ctx.dst]}))
      File.touch!(ledger, System.os_time(:second) - 900_000)
      assert :ok = Pack.sweep()
      assert File.read!(Path.join(ctx.dst, "work")) == "its agent's"
    end
  end

  describe "the parts of one move" do
    setup ctx do
      claude = Path.join(ctx.tmp, "claude")
      Application.put_env(:loopyard_runner, :claude_dir, claude)
      on_exit(fn -> Application.delete_env(:loopyard_runner, :claude_dir) end)
      write(ctx.src, "f", "x")
      from = Path.join([claude, "projects", Pack.claude_name(ctx.src)])
      write(from, "sess-1.jsonl", ~s|{"cwd":#{JSON.encode!(ctx.src)}}\n|)
      session = %{"kind" => "session", "harness" => "claude", "session" => "sess-1"}
      {{:ok, _}, folder} = packed(%{"kind" => "folder", "path" => ctx.src})
      {{:ok, _}, record} = packed(Map.put(session, "cwd", ctx.src))

      there = Map.merge(session, %{"cwd" => ctx.dst, "was" => ctx.src})
      to = Path.join([claude, "projects", Pack.claude_name(ctx.dst)])

      %{
        claude: claude,
        folder: folder,
        record: record,
        there: there,
        record_at: Path.join(to, "sess-1.jsonl")
      }
    end

    defp held(chunks, unit, id, move) do
      {%{"ok" => true, "held" => true} = got, _} = received(chunks, unit, move: move, part: id)

      got |> Map.take(~w(files bytes sha)) |> Map.put("id", id)
    end

    # Nothing is in place; and nothing is left once the move is given up.
    defp none_there(ctx, move) do
      refute File.exists?(ctx.dst)
      refute File.exists?(ctx.record_at)
      Pack.ask("discard", %{"move" => move})
      assert Path.wildcard(Path.join(ctx.tmp, "**/.loopyard-arriving-*"), match_dot: true) == []
    end

    test "wait where they were written, and are put in place together", ctx do
      a = held(ctx.folder, %{"kind" => "folder", "path" => ctx.dst}, "p1-1", "p1")
      # Nothing is where it goes while a part is still to come.
      refute File.exists?(ctx.dst)
      b = held(ctx.record, ctx.there, "p1-2", "p1")
      refute File.exists?(ctx.record_at)

      assert %{"ok" => true, "parts" => 2} =
               Pack.ask("place", %{"move" => "p1", "units" => [a, b]})

      assert File.read!(Path.join(ctx.dst, "f")) == "x"
      assert File.read!(ctx.record_at) =~ JSON.encode!(ctx.dst)
      assert Path.wildcard(Path.join(ctx.tmp, "**/.loopyard-arriving-*"), match_dot: true) == []
      # And all of it goes again if the move is put back after all.
      assert %{"ok" => true} = Pack.ask("discard", %{"move" => "p1"})
      none_there(ctx, "p1")
    end

    test "a part that never arrived fails all of it: nothing is put in place", ctx do
      a = held(ctx.folder, %{"kind" => "folder", "path" => ctx.dst}, "p2-1", "p2")

      missing = %{
        "id" => "p2-2",
        "what" => "the session record",
        "files" => 1,
        "bytes" => 9,
        "sha" => "00"
      }

      assert %{"ok" => false, "why" => why} =
               Pack.ask("place", %{"move" => "p2", "units" => [a, missing]})

      assert why =~ "is not here (the session record)"
      none_there(ctx, "p2")
    end

    test "a part that is not the one that was sent fails all of it", ctx do
      a = held(ctx.folder, %{"kind" => "folder", "path" => ctx.dst}, "p3-1", "p3")
      b = held(ctx.record, ctx.there, "p3-2", "p3")

      assert %{"ok" => false, "why" => "A part of it is not what was sent" <> _} =
               Pack.ask("place", %{"move" => "p3", "units" => [a, %{b | "sha" => "00"}]})

      none_there(ctx, "p3")
    end

    test "a part changed on the disk while it waited fails all of it", ctx do
      a = held(ctx.folder, %{"kind" => "folder", "path" => ctx.dst}, "p4-1", "p4")
      b = held(ctx.record, ctx.there, "p4-2", "p4")

      [temp] =
        Path.wildcard(Path.join(ctx.claude <> "/projects", ".loopyard-arriving-*"),
          match_dot: true
        )

      File.rm!(Path.join(temp, "sess-1.jsonl"))

      assert %{"ok" => false, "again" => true, "why" => "What was written is not all there" <> _} =
               Pack.ask("place", %{"move" => "p4", "units" => [a, b]})

      none_there(ctx, "p4")
    end

    test "the last part failing to go where it belongs takes the first away again", ctx do
      a = held(ctx.folder, %{"kind" => "folder", "path" => ctx.dst}, "p5-1", "p5")
      b = held(ctx.record, ctx.there, "p5-2", "p5")
      # Something that is no folder sits where the record's folder would be.
      File.write!(Path.dirname(ctx.record_at), "in the way")

      assert %{"ok" => false, "why" => "It could not be put at" <> _} =
               Pack.ask("place", %{"move" => "p5", "units" => [a, b]})

      refute File.exists?(ctx.dst)
      # Both wait again, and go once the way is clear. (The record was made
      # to say its new path, so it is asked for again.)
      File.rm!(Path.dirname(ctx.record_at))

      assert %{"ok" => false, "again" => true} =
               Pack.ask("place", %{"move" => "p5", "units" => [a, b]})

      b = held(ctx.record, ctx.there, "p5-2", "p5")
      assert %{"ok" => true} = Pack.ask("place", %{"move" => "p5", "units" => [a, b]})
      assert File.read!(ctx.record_at) =~ JSON.encode!(ctx.dst)
      assert Path.wildcard(Path.join(ctx.tmp, "**/.loopyard-arriving-*"), match_dot: true) == []
    end

    test "a runner that restarted while parts waited still has them", ctx do
      a = held(ctx.folder, %{"kind" => "folder", "path" => ctx.dst}, "p6-1", "p6")
      assert :ok = Pack.sweep()
      assert %{"ok" => true} = Pack.ask("place", %{"move" => "p6", "units" => [a]})
      assert File.read!(Path.join(ctx.dst, "f")) == "x"
      none_there_after = Pack.ask("discard", %{"move" => "p6"})
      assert %{"ok" => true, "removed" => 1} = none_there_after
      none_there(ctx, "p6")
    end
  end
end
