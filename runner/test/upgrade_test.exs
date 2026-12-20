defmodule LoopyardRunner.UpgradeTest do
  # Taking a program a part at a time, checking it, and the records the
  # launcher reads, against files in a folder of the test's own. The parts
  # come from a function standing in for the link: what it answers is what
  # the server would. The launcher's half (trying, going back) is in the
  # server's `upgrade_trial_test.exs`, which runs the real launcher.
  use ExUnit.Case, async: true

  import Bitwise

  alias LoopyardRunner.Upgrade

  @part Upgrade.part_bytes()

  setup do
    dir = Path.join(System.tmp_dir!(), "upgrade-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    on_exit(fn -> File.rm_rf!(dir) end)
    exe = Path.join(dir, "loopyard")
    File.write!(exe, "#!/bin/sh\necho old\n")
    File.chmod!(exe, 0o755)
    {:ok, dir: dir, exe: exe}
  end

  # A program that says it is `build` when asked its version, and leaves a
  # mark in `dir` whenever it runs: its `size` is padded out with bytes.
  defp program(dir, build, size \\ 3 * @part + 1_234) do
    script = """
    #!/bin/sh
    : >"#{dir}/ran-#{build}"
    [ "$1" = version ] && echo "loopyard 2.0.0 (build #{build})"
    exit 0
    """

    pad = :binary.copy("#", size - byte_size(script) - 1)
    script <> "#" <> pad
  end

  defp sha(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

  # What the server answers for part `n` of `bytes`, counting the calls
  # and how many were under way at once.
  defp serving(bytes, test \\ self()) do
    fn n ->
      send(test, {:asked, n})
      {:ok, binary_part(bytes, n * @part, min(@part, byte_size(bytes) - n * @part))}
    end
  end

  defp asked do
    receive do
      {:asked, n} -> [n | asked()]
    after
      0 -> []
    end
    |> Enum.sort()
  end

  defp mode(path), do: File.lstat!(path).mode &&& 0o777

  test "a program is taken a part at a time, checked, made runnable and run once", ctx do
    bytes = program(ctx.dir, "B")

    assert :ok = Upgrade.take(ctx.exe, "B", sha(bytes), byte_size(bytes), serving(bytes))

    assert File.read!(Upgrade.next(ctx.exe)) == bytes
    assert mode(Upgrade.next(ctx.exe)) == 0o700
    refute File.exists?(Upgrade.partial(ctx.exe))
    refute File.exists?(Upgrade.want(ctx.exe))
    assert asked() == [0, 1, 2, 3]
    # Run once, after it was checked: it says its build.
    assert File.exists?(Path.join(ctx.dir, "ran-B"))
    # The program in place is untouched.
    assert File.read!(ctx.exe) == "#!/bin/sh\necho old\n"
  end

  test "one part at a time, each no larger than a part: memory stays bounded", ctx do
    bytes = program(ctx.dir, "B", 20 * @part + 7)
    test = self()
    inflight = :counters.new(2, [])

    call = fn n ->
      :counters.add(inflight, 1, 1)
      :counters.put(inflight, 2, max(:counters.get(inflight, 2), :counters.get(inflight, 1)))
      reply = serving(bytes, test).(n)
      :counters.sub(inflight, 1, 1)
      {:ok, part} = reply
      assert byte_size(part) <= @part
      reply
    end

    assert :ok = Upgrade.take(ctx.exe, "B", sha(bytes), byte_size(bytes), call)
    assert :counters.get(inflight, 2) == 1
    assert length(asked()) == 21
  end

  test "a program that does not match the server's hash is never run nor kept", ctx do
    bytes = program(ctx.dir, "B")
    other = sha("something else")

    assert {:error, text} = Upgrade.take(ctx.exe, "B", other, byte_size(bytes), serving(bytes))
    assert text =~ "does not match the server's hash"

    refute File.exists?(Upgrade.next(ctx.exe))
    refute File.exists?(Upgrade.partial(ctx.exe))
    refute File.exists?(Path.join(ctx.dir, "ran-B"))
  end

  test "a part of the wrong size is refused before anything is run", ctx do
    bytes = program(ctx.dir, "B")
    short = fn n -> {:ok, binary_part(bytes, n * @part, 10)} end

    assert {:error, text} = Upgrade.take(ctx.exe, "B", sha(bytes), byte_size(bytes), short)
    assert text =~ "not the size"
    refute File.exists?(Upgrade.next(ctx.exe))
    refute File.exists?(Path.join(ctx.dir, "ran-B"))
  end

  test "a program that says another build is not staged", ctx do
    bytes = program(ctx.dir, "C")

    assert {:error, text} =
             Upgrade.take(ctx.exe, "B", sha(bytes), byte_size(bytes), serving(bytes))

    assert text =~ "another build"
    refute File.exists?(Upgrade.next(ctx.exe))
  end

  test "cut short, it resumes from the last whole part", ctx do
    bytes = program(ctx.dir, "B", 10 * @part + 99)
    test = self()

    cut = fn
      n when n < 4 -> serving(bytes, test).(n)
      _n -> {:error, :closed}
    end

    assert {:cut, _} = Upgrade.take(ctx.exe, "B", sha(bytes), byte_size(bytes), cut)
    assert asked() == [0, 1, 2, 3]
    assert File.lstat!(Upgrade.partial(ctx.exe)).size == 4 * @part
    assert mode(Upgrade.partial(ctx.exe)) == 0o600

    assert :ok = Upgrade.take(ctx.exe, "B", sha(bytes), byte_size(bytes), serving(bytes))
    assert asked() == Enum.to_list(4..10)
    assert File.read!(Upgrade.next(ctx.exe)) == bytes
  end

  test "a part file for another build is not resumed", ctx do
    bytes = program(ctx.dir, "B", 5 * @part)
    cut = fn n -> if n < 2, do: serving(bytes, self()).(n), else: {:error, :closed} end
    {:cut, _} = Upgrade.take(ctx.exe, "B", sha(bytes), byte_size(bytes), cut)
    _ = asked()

    other = program(ctx.dir, "C", 5 * @part)
    assert :ok = Upgrade.take(ctx.exe, "C", sha(other), byte_size(other), serving(other))
    assert asked() == [0, 1, 2, 3, 4]
    assert File.read!(Upgrade.next(ctx.exe)) == other
  end

  test "the server no longer having the build is not a refusal", ctx do
    bytes = program(ctx.dir, "B")
    gone = fn _n -> {:error, :unknown_build} end
    assert {:gone, _} = Upgrade.take(ctx.exe, "B", sha(bytes), byte_size(bytes), gone)
  end

  test "a link at the part file is not written through", ctx do
    bytes = program(ctx.dir, "B")
    victim = Path.join(ctx.dir, "victim")
    File.write!(victim, "mine")
    File.ln_s!(victim, Upgrade.partial(ctx.exe))

    # Even claimed as a transfer of this very build, under way.
    File.write!(Upgrade.want(ctx.exe), "sha=#{sha(bytes)}\nsize=#{byte_size(bytes)}\n")

    assert :ok = Upgrade.take(ctx.exe, "B", sha(bytes), byte_size(bytes), serving(bytes))
    assert File.read!(victim) == "mine"
    assert File.read!(Upgrade.next(ctx.exe)) == bytes
  end

  test "a link where the new program goes is replaced, not followed", ctx do
    bytes = program(ctx.dir, "B")
    victim = Path.join(ctx.dir, "victim")
    File.write!(victim, "mine")
    File.ln_s!(victim, Upgrade.next(ctx.exe))

    assert :ok = Upgrade.take(ctx.exe, "B", sha(bytes), byte_size(bytes), serving(bytes))
    assert File.read!(victim) == "mine"
    assert File.lstat!(Upgrade.next(ctx.exe)).type == :regular
  end

  test "a part file another made, or open to others, is started afresh", ctx do
    bytes = program(ctx.dir, "B", 4 * @part)
    File.write!(Upgrade.want(ctx.exe), "sha=#{sha(bytes)}\nsize=#{byte_size(bytes)}\n")
    File.write!(Upgrade.partial(ctx.exe), :binary.copy("x", @part))
    File.chmod!(Upgrade.partial(ctx.exe), 0o666)

    assert :ok = Upgrade.take(ctx.exe, "B", sha(bytes), byte_size(bytes), serving(bytes))
    assert asked() == [0, 1, 2, 3]
  end

  test "nothing is changed in a folder others can write, or through a link", ctx do
    bytes = program(ctx.dir, "B")
    File.chmod!(ctx.dir, 0o777)

    assert {:error, text} =
             Upgrade.take(ctx.exe, "B", sha(bytes), byte_size(bytes), serving(bytes))

    assert text =~ "only its owner can change"
    assert asked() == []
    File.chmod!(ctx.dir, 0o700)

    link = Path.join(ctx.dir, "linked")
    File.ln_s!(ctx.exe, link)
    assert {:error, _} = Upgrade.take(link, "B", sha(bytes), byte_size(bytes), serving(bytes))
    assert asked() == []
  end

  test "sizes and hashes that are not a program's are refused before asking", ctx do
    call = fn _ -> flunk("asked") end
    assert {:error, _} = Upgrade.take(ctx.exe, "B", "nothex", 10, call)
    assert {:error, _} = Upgrade.take(ctx.exe, "B", sha("x"), 0, call)
    assert {:error, _} = Upgrade.take(ctx.exe, "B", sha("x"), Upgrade.most_bytes() + 1, call)
  end

  describe "the records the launcher reads" do
    test "a trial is written whole, for the owner only", ctx do
      :ok = Upgrade.ready(ctx.exe, "A", "B", sha("b"), 30)

      assert %{"from" => "A", "to" => "B", "deadline" => "30", "at" => _} =
               Upgrade.record(Upgrade.trial(ctx.exe))

      assert mode(Upgrade.trial(ctx.exe)) == 0o600
      refute File.exists?(Upgrade.trial(ctx.exe) <> ".tmp")
    end

    test "on trial, acknowledged: the new program takes the place, the old is kept", ctx do
      File.write!(Upgrade.next(ctx.exe), "new")
      File.write!(Upgrade.trying(ctx.exe), "from=A\nto=B\nsha=#{sha("new")}\nclaim=1.2\n")

      assert Upgrade.on_trial?(ctx.exe, "B")
      refute Upgrade.on_trial?(ctx.exe, "A")
      assert %{"state" => "trying", "build" => "B", "from" => "A"} = Upgrade.report(ctx.exe, "B")

      assert :ok = Upgrade.promote(ctx.exe)
      assert File.read!(ctx.exe) == "new"
      assert File.read!(Upgrade.previous(ctx.exe)) == "#!/bin/sh\necho old\n"
      refute File.exists?(Upgrade.next(ctx.exe))
      refute File.exists?(Upgrade.trying(ctx.exe))
      refute File.exists?(Upgrade.good(ctx.exe))
      assert Upgrade.report(ctx.exe, "B") == nil
    end

    test "acknowledged after the watch ended it: nothing is switched", ctx do
      File.write!(Upgrade.next(ctx.exe), "new")
      File.write!(Upgrade.expired(ctx.exe), "from=A\nto=B\n")
      assert {:error, _} = Upgrade.promote(ctx.exe)
      assert File.read!(ctx.exe) == "#!/bin/sh\necho old\n"
    end

    test "a refusal is said, and remembered by hash until forgotten", ctx do
      File.write!(
        Upgrade.refused(ctx.exe),
        "from=A\nto=B\nsha=#{sha("b")}\nclaim=9.9\nreason=it stopped before the server acknowledged it\n"
      )

      assert Upgrade.refused?(ctx.exe, sha("b"))
      refute Upgrade.refused?(ctx.exe, sha("c"))

      assert %{
               "state" => "failed",
               "build" => "B",
               "from" => "A",
               "went_back" => true,
               "reason" => "it stopped before the server acknowledged it"
             } = Upgrade.report(ctx.exe, "A")

      Upgrade.forget_refusal(ctx.exe)
      refute Upgrade.refused?(ctx.exe, sha("b"))
    end

    test "a record that is a link, too large, or not text is no record", ctx do
      File.write!(Path.join(ctx.dir, "elsewhere"), "to=B\n")
      File.ln_s!(Path.join(ctx.dir, "elsewhere"), Upgrade.trying(ctx.exe))
      refute Upgrade.on_trial?(ctx.exe, "B")

      File.write!(Upgrade.refused(ctx.exe), :binary.copy("x", 10_000))
      assert Upgrade.record(Upgrade.refused(ctx.exe)) == nil
      File.write!(Upgrade.refused(ctx.exe), <<0xFF, 0xFE>>)
      assert Upgrade.record(Upgrade.refused(ctx.exe)) == nil
      File.write!(Upgrade.refused(ctx.exe), "to=B\nrun=rm -rf /\n")
      assert Upgrade.record(Upgrade.refused(ctx.exe)) == %{"to" => "B"}
    end
  end
end
