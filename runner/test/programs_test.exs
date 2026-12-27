defmodule LoopyardRunner.ProgramsTest do
  # Which copies of Loopyard stay on disk. Folders of its own in /tmp: the
  # real ones are never named here.
  use ExUnit.Case, async: true

  alias LoopyardRunner.{Keeper, Procs, Programs}

  setup do
    dir = Path.join(System.tmp_dir!(), "programs-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp copy(dir, name, at) do
    path = Path.join(dir, name)
    File.mkdir_p!(Path.join(path, "lib"))
    File.write!(Path.join(path, ".unpacked"), "")
    File.touch!(path, at)
    path
  end

  defp program(path, build), do: File.write!(path, ~s(#!/bin/sh\n# text\nid="#{build}"\n))

  test "kept: the one running, the installed, the one before, the next, and one more", ctx do
    share = Path.join(ctx.dir, "share")
    for {name, n} <- Enum.with_index(~w(a b c d e f g)), do: copy(share, name, 1_000 + n)
    exe = Path.join(ctx.dir, "loopyard")
    program(exe, "g")
    program(exe <> ".previous", "a")
    program(exe <> ".next", "b")

    assert Enum.sort(Programs.prune(exe, dir: share, own: "g", in_use: fn _ -> false end)) ==
             ~w(c d e)

    assert Enum.sort(File.ls!(share)) == ~w(a b f g)
    # Again, nothing more goes.
    assert Programs.prune(exe, dir: share, own: "g", in_use: fn _ -> false end) == []
  end

  test "none that something runs from, and none when that cannot be told", ctx do
    for {name, n} <- Enum.with_index(~w(a b c d)), do: copy(ctx.dir, name, 1_000 + n)
    used = &(Path.basename(&1) == "a")
    assert Programs.prune(nil, dir: ctx.dir, own: "d", in_use: fn _ -> nil end) == []
    assert Programs.prune(nil, dir: ctx.dir, own: "d", in_use: used) == ["b"]
    assert Enum.sort(File.ls!(ctx.dir)) == ~w(a c d)
  end

  test "the copy this program was started from stays, whatever build it is by now", ctx do
    for {name, n} <- Enum.with_index(~w(a b c d)), do: copy(ctx.dir, name, 1_000 + n)
    opts = [dir: ctx.dir, own: "d", root: Path.join(ctx.dir, "a"), in_use: fn _ -> false end]
    assert Programs.prune(nil, opts) == ["b"]
    assert Enum.sort(File.ls!(ctx.dir)) == ~w(a c d)
  end

  test "a process that runs from a copy is seen", ctx do
    for {name, n} <- Enum.with_index(~w(1.0+x-a 1.0+x-b 1.0+x-c)),
        do: copy(ctx.dir, name, 1_000 + n)

    script = Path.join([ctx.dir, "1.0+x-a", "lib", "run"])
    File.write!(script, "read line\n")
    port = Port.open({:spawn_executable, "/bin/sh"}, [:binary, args: [script]])
    assert Programs.prune(nil, dir: ctx.dir, own: "1.0+x-c") == []
    Port.close(port)
    Process.sleep(300)
    assert Programs.prune(nil, dir: ctx.dir, own: "1.0+x-c") == ["1.0+x-a"]
  end

  test "only copies: not a file, a link, another folder, nor one being unpacked now", ctx do
    copy(ctx.dir, "own", 1_000)
    copy(ctx.dir, "newer", 3_000)
    File.mkdir_p!(Path.join(ctx.dir, "something"))
    File.write!(Path.join(ctx.dir, "file"), "")
    File.ln_s!(ctx.dir, Path.join(ctx.dir, "link"))
    File.mkdir_p!(Path.join(ctx.dir, ".unpacking-now-1"))
    old = Path.join(ctx.dir, ".unpacking-old-1")
    File.mkdir_p!(old)
    File.touch!(old, 1_000)

    assert Programs.prune(nil, dir: ctx.dir, own: "own", in_use: fn _ -> false end) ==
             [".unpacking-old-1"]
  end

  test "run from a checkout there is no such folder, and nothing is taken" do
    assert Programs.dir() == nil
    assert Programs.prune("/nonexistent") == []
  end

  test "the runner's folder: old bundles go once layers are there, and helpers nothing runs",
       ctx do
    bin = Path.join(ctx.dir, "bin")
    File.mkdir_p!(bin)
    File.mkdir_p!(Path.join(ctx.dir, "kernel/bundles"))
    File.write!(Path.join(bin, "loopyard-keeper-0123456789abcdef"), "")
    File.write!(Path.join(bin, "loopyard-pty-fedcba9876543210"), "")
    File.write!(Path.join(bin, "mine"), "")
    used = &String.contains?(&1, "pty")

    assert Programs.tidy(ctx.dir, in_use: used) == ["loopyard-keeper-0123456789abcdef"]
    assert File.exists?(Path.join(ctx.dir, "kernel"))
    File.mkdir_p!(Path.join(ctx.dir, "layers"))
    Programs.tidy(ctx.dir, in_use: used)
    refute File.exists?(Path.join(ctx.dir, "kernel"))
    names = File.ls!(bin)
    assert "mine" in names and "loopyard-pty-fedcba9876543210" in names
    assert Enum.count(names, &String.starts_with?(&1, "loopyard-keeper-")) == 1
  end

  # A machine that goes back from a build finds the keepers that build
  # started: the build before must be able to read them (`Keeper`, Versions).
  test "the keepers this build starts are read by it and by the build before it" do
    assert Keeper.starts() in Keeper.versions()
    assert Keeper.starts() in Keeper.read_before()
    dir = Path.join(System.tmp_dir!(), "keeper-v-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, keeper} = Keeper.path(dir)
    {said, 0} = System.cmd(keeper, ["version"])
    assert String.trim(said) == Integer.to_string(Keeper.starts())
  end

  test "what a switch would cut, in words" do
    assert Procs.waits(0, 0) == nil
    assert Procs.waits(1, 1) == "1 agent would be cut off"
    assert Procs.waits(2, 2) == "2 agents would be cut off"
    assert Procs.waits(0, 1) == "1 request would lose the answer waited for"
    assert Procs.waits(0, 0, 1) == "1 move of a folder would be cut off"

    assert Procs.waits(2, 5) ==
             "2 agents would be cut off and 3 requests would lose the answer waited for"
  end
end
