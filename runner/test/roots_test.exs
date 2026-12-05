defmodule LoopyardRunner.RootsTest do
  use ExUnit.Case, async: true

  alias LoopyardRunner.{Procs, Roots}

  setup do
    base = Path.join(System.tmp_dir!(), "runner-roots-#{System.unique_integer([:positive])}")
    allowed = Path.join(base, "allowed")
    outside = Path.join(base, "outside")
    File.mkdir_p!(Path.join(allowed, "project"))
    File.mkdir_p!(outside)
    # A link inside the allowed folder that points out of it.
    File.ln_s!(outside, Path.join(allowed, "escape"))
    on_exit(fn -> File.rm_rf(base) end)
    {:ok, roots} = Roots.parse([allowed])
    {:ok, base: base, allowed: allowed, outside: outside, roots: roots}
  end

  test "the folders given are made absolute and real, and each must be a folder", ctx do
    assert {:ok, [root]} = Roots.parse([ctx.allowed, ctx.allowed <> "/"])
    assert root == Roots.real(ctx.allowed)
    assert {:ok, [_]} = Roots.parse([Path.join(ctx.allowed, "project/..")])

    assert {:error, text} = Roots.parse([Path.join(ctx.base, "nowhere")])
    assert text =~ "no such folder"
    file = Path.join(ctx.base, "file")
    File.write!(file, "")
    assert {:error, text} = Roots.parse([file])
    assert text =~ "not a folder"
  end

  test "a folder inside a root may be used, even one that does not exist yet", ctx do
    assert :ok = Roots.check(ctx.roots, ctx.allowed)
    assert :ok = Roots.check(ctx.roots, Path.join(ctx.allowed, "project"))
    assert :ok = Roots.check(ctx.roots, Path.join(ctx.allowed, "new/deeper"))
  end

  test "neither .. nor a link nor a look-alike name steps outside", ctx do
    for cwd <- [
          ctx.outside,
          Path.join(ctx.allowed, "../outside"),
          Path.join(ctx.allowed, "project/../../outside"),
          Path.join(ctx.allowed, "escape"),
          Path.join(ctx.allowed, "escape/new"),
          Path.join(ctx.allowed, "new/../../outside"),
          ctx.allowed <> "-but-not",
          "relative/path"
        ] do
      assert {:error, text} = Roots.check(ctx.roots, cwd), "#{cwd} was allowed"
      assert text =~ "the folders this runner may start agents in"
    end
  end

  test "/ allows the whole machine, and no roots at all mean no limit", ctx do
    assert :ok = Roots.check(["/"], ctx.outside)
    assert :ok = Roots.check(nil, ctx.outside)
  end

  test "a start outside the roots is answered as a failed start, and nothing runs", ctx do
    spec = %{cmd: "true", args: [], cwd: ctx.outside, env: %{}}
    assert {:start_failed, "p1", reason} = Procs.start("p1", spec, roots: ctx.roots)
    assert reason =~ ctx.outside and reason =~ "--path"
    refute LoopyardRunner.Proc.here?("p1")
  end
end
