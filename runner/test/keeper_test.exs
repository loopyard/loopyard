defmodule LoopyardRunner.KeeperTest do
  # The keeper itself (`c_src/loopyard_keeper.c`), driven as a runner
  # drives it: real processes, a real socket, this test as the runner.
  use ExUnit.Case, async: false

  alias LoopyardRunner.{Keeper, OS}

  setup do
    # Short: a socket path has room for about a hundred bytes.
    dir = Path.join("/tmp", "lyk-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    previous = Application.get_env(:loopyard_runner, :state_dir)
    Application.put_env(:loopyard_runner, :state_dir, dir)
    {:ok, keep} = Keeper.dir(dir)

    on_exit(fn ->
      Keeper.end_all(keep)

      if previous,
        do: Application.put_env(:loopyard_runner, :state_dir, previous),
        else: Application.delete_env(:loopyard_runner, :state_dir)

      File.rm_rf(dir)
    end)

    {:ok, dir: dir, keep: keep}
  end

  defp start(ctx, exe, args, opts \\ []) do
    key = "k#{System.unique_integer([:positive])}"

    spec = %{
      exe: exe,
      args: args,
      cwd: Keyword.get(opts, :cwd, ctx.dir),
      stderr: Path.join(ctx.dir, key <> ".stderr"),
      env: %{"PATH" => "/usr/bin:/bin", "HOME" => ctx.dir, "ONLY" => "this"}
    }

    {:ok, socket, keeper, child} = Keeper.start_pipes(ctx.keep, key, %{"id" => key}, spec)
    %{socket: socket, keeper: keeper, child: child, stderr: spec.stderr, key: key}
  end

  defp attach(k) do
    {:ok, conn, hello} = Keeper.attach(k.socket)
    {conn, hello}
  end

  # Attached once the keeper's hello says `ready?`.
  defp attach_when(k, ready?, tries \\ 100) do
    {conn, hello} = attach(k)

    cond do
      ready?.(hello) ->
        {conn, hello}

      tries == 0 ->
        flunk("the keeper never said so: #{inspect(hello)}")

      true ->
        :gen_tcp.close(conn)
        Process.sleep(100)
        attach_when(k, ready?, tries - 1)
    end
  end

  # Frames until `done` says enough, as `{output bytes from offset, others}`.
  defp gather(conn, done, acc \\ {"", nil, []}, timeout \\ 10_000) do
    {out, first, others} = acc

    if done.(acc) do
      acc
    else
      case :gen_tcp.recv(conn, 0, timeout) do
        {:ok, frame} ->
          case Keeper.decode(frame) do
            {:output, at, bytes} ->
              # Offsets run on, with no gap and no repeat.
              if first, do: assert(at == first + byte_size(out))
              gather(conn, done, {out <> bytes, first || at, others}, timeout)

            other ->
              gather(conn, done, {out, first, others ++ [other]}, timeout)
          end

        {:error, reason} ->
          flunk("the keeper said nothing more (#{inspect(reason)}); had #{inspect(acc)}")
      end
    end
  end

  defp alive?(pid), do: OS.alive([pid]) != []

  defp gone?(pids, tries \\ 60) do
    cond do
      OS.alive(pids) == [] -> true
      tries == 0 -> false
      true -> Process.sleep(100) && gone?(pids, tries - 1)
    end
  end

  test "it speaks a version this runner knows, and is a private copy outside the program" do
    {out, 0} = System.cmd(elem(Keeper.path(), 1), ["version"])
    assert String.to_integer(String.trim(out)) in Keeper.versions()
    {:ok, exe} = Keeper.path()
    assert exe =~ "/bin/loopyard-keeper-"
  end

  test "holds a child: input numbered in, output by offset out, its environment exactly", ctx do
    k = start(ctx, "/bin/sh", ["-c", ~s(echo "only=$ONLY runner=$LOOPYARD_X"; exec cat)])
    {conn, hello} = attach(k)
    assert %{version: 1, mode: :pipes, exited: false, child: child, base: 0, taken: 0} = hello
    assert child == k.child
    assert hello.label == %{"id" => k.key}
    :ok = Keeper.from(conn, 0)
    :ok = Keeper.input(conn, 1, "hello\n")
    {out, 0, others} = gather(conn, &(elem(&1, 0) =~ "hello\n" and {:taken, 1} in elem(&1, 2)))
    assert out == "only=this runner=\nhello\n"
    assert others == [{:taken, 1}]
    # Its own folder and socket are the user's alone.
    assert Bitwise.band(File.stat!(ctx.keep).mode, 0o777) == 0o700
    assert Bitwise.band(File.lstat!(k.socket).mode, 0o777) == 0o600
  end

  test "a line of input is taken once, in order, however often it comes", ctx do
    k = start(ctx, "/bin/cat", [])
    {conn, _} = attach(k)
    :ok = Keeper.from(conn, 0)
    :ok = Keeper.input(conn, 1, "one\n")
    :ok = Keeper.input(conn, 1, "one\n")
    :ok = Keeper.input(conn, 3, "three\n")
    :ok = Keeper.input(conn, 2, "two\n")
    {out, _, others} = gather(conn, &(length(elem(&1, 2)) == 4))
    assert others == [{:taken, 1}, {:taken, 1}, {:taken, 1}, {:taken, 2}]
    {out, _, _} = gather(conn, &(elem(&1, 0) =~ "two\n"), {out, 0, []})
    assert out == "one\ntwo\n"
    :gen_tcp.close(conn)
    # A runner that comes back is told how far it got.
    {_conn, hello} = attach(k)
    assert hello.taken == 2
  end

  test "the child runs on while no runner is attached, and a runner resumes where it released",
       ctx do
    k =
      start(ctx, "/bin/sh", [
        "-c",
        "i=0; while [ $i -lt 40 ]; do i=$((i+1)); echo line$i; sleep 0.15; done"
      ])

    {conn, _} = attach(k)
    :ok = Keeper.from(conn, 0)
    {out, 0, _} = gather(conn, &(elem(&1, 0) =~ "line3\n"))
    # The runner passed on the first two lines for good, with its cookie.
    upto = byte_size("line1\nline2\n")
    assert binary_part(out, 0, upto) == "line1\nline2\n"
    :ok = Keeper.release(conn, upto, <<1, 2::64>>)
    # It goes away (a runner stopping), and the child goes on meanwhile.
    :gen_tcp.close(conn)
    assert alive?(k.child)
    {conn, hello} = attach_when(k, & &1.out_ended)
    assert hello.base == upto
    assert hello.cookie == <<1, 2::64>>
    assert hello.exited and hello.out_ended
    :ok = Keeper.from(conn, hello.base)
    {out, ^upto, others} = gather(conn, &({:ended, 0} in elem(&1, 2)))
    # Nothing lost, nothing repeated: line3 to line40, once each.
    assert out == Enum.map_join(3..40, &"line#{&1}\n")
    assert others == [{:ended, 0}]
  end

  test "a child that floods with nobody passing its output on waits, and loses nothing", ctx do
    # 80 MiB, more than the 64 MiB a keeper holds unreleased.
    k =
      start(ctx, "/bin/sh", [
        "-c",
        "dd if=/dev/zero bs=1048576 count=80 2>/dev/null | tr '\\0' 'x'; echo done >&2"
      ])

    {conn, _} = attach(k)
    :ok = Keeper.from(conn, 0)
    cap = 64 * 1024 * 1024
    {out, 0, _} = gather(conn, &(byte_size(elem(&1, 0)) >= cap))
    assert byte_size(out) == cap
    # Held there: nothing more comes, and the child has not finished.
    assert {:error, :timeout} = :gen_tcp.recv(conn, 0, 1_000)
    assert File.read!(k.stderr) == ""
    assert alive?(k.child)
    # Released, it goes on to the end.
    :ok = Keeper.release(conn, cap, "")
    {rest, ^cap, others} = gather(conn, &({:ended, 0} in elem(&1, 2)), {"", cap, []})
    assert byte_size(out) + byte_size(rest) == 80 * 1024 * 1024
    assert others == [{:ended, 0}]
    assert File.read!(k.stderr) == "done\n"
  end

  test "an exit status is kept until it is collected, across runners", ctx do
    k = start(ctx, "/bin/sh", ["-c", "echo bye; exit 7"])
    Process.sleep(300)
    {conn, hello} = attach(k)
    assert %{exited: true, status: 7, out_ended: true} = hello
    :ok = Keeper.from(conn, 0)
    {"bye\n", 0, [{:ended, 7}]} = gather(conn, &(elem(&1, 2) != []))
    # Not collected: the next runner hears it again.
    :gen_tcp.close(conn)
    {conn, hello} = attach(k)
    assert hello.status == 7
    :ok = Keeper.from(conn, 0)
    {"bye\n", 0, [{:ended, 7}]} = gather(conn, &(elem(&1, 2) != []))
    :ok = Keeper.collected(conn)
    assert {:error, :closed} = :gen_tcp.recv(conn, 0, 3_000)
    assert gone?([k.keeper])
    refute File.exists?(k.socket)
  end

  test "one runner at a time", ctx do
    k = start(ctx, "/bin/cat", [])
    {conn, _} = attach(k)
    assert {:error, :taken} = Keeper.attach(k.socket)
    :gen_tcp.close(conn)
    Process.sleep(100)
    assert {:ok, _conn, _hello} = Keeper.attach(k.socket)
  end

  test "the keeper is no part of the runner's session or process group", ctx do
    k = start(ctx, "/bin/cat", [])
    {me, 0} = System.cmd("ps", ["-o", "pgid=", "-p", System.pid()])
    {its, 0} = System.cmd("ps", ["-o", "pgid=", "-p", Integer.to_string(k.keeper)])
    {child, 0} = System.cmd("ps", ["-o", "pgid=", "-p", Integer.to_string(k.child)])
    assert String.trim(its) == Integer.to_string(k.keeper)
    assert String.trim(child) == Integer.to_string(k.child)
    refute String.trim(me) in [String.trim(its), String.trim(child)]
  end

  test "a keeper killed takes its child and what the child started with it", ctx do
    k = start(ctx, "/bin/sh", ["-c", "(trap '' HUP; exec sleep 300) & exec sleep 301"])
    Process.sleep(300)
    below = OS.descendants(k.child)
    assert below != []
    System.cmd("kill", ["-KILL", Integer.to_string(k.keeper)])
    assert gone?([k.child | below])
  end

  test "ended is said only when it surely is", ctx do
    k = start(ctx, "/bin/cat", [])
    refute Keeper.ended?(ctx.dir, k.key)
    # Asking let go of it again: a runner can still take it.
    {conn, _} = attach(k)
    # And held by a runner it is as alive.
    refute Keeper.ended?(ctx.dir, k.key)
    :gen_tcp.close(conn)

    System.cmd("kill", ["-9", "#{k.keeper}"])
    Process.sleep(200)
    assert Keeper.ended?(ctx.dir, k.key)
    assert Keeper.ended?(ctx.dir, "never kept here")
  end

  test "quit ends the child, its session and everything below it, and the keeper", ctx do
    k =
      start(ctx, "/bin/sh", [
        "-c",
        "(trap '' TERM HUP; exec sleep 300) & exec sleep 302"
      ])

    Process.sleep(300)
    below = OS.descendants(k.child)
    {conn, _} = attach(k)
    :ok = Keeper.quit(conn)
    assert {:error, :closed} = :gen_tcp.recv(conn, 0, 10_000)
    assert gone?([k.keeper, k.child | below])
    refute File.exists?(k.socket)
  end

  test "end_all ends every keeper in the folder", ctx do
    a = start(ctx, "/bin/cat", [])
    b = start(ctx, "/bin/cat", [])
    assert Keeper.end_all(ctx.keep) == 2
    assert gone?([a.keeper, a.child, b.keeper, b.child])
    assert Keeper.list(ctx.keep) == []
  end

  test "a child that cannot start is said, and nothing is left", ctx do
    key = "nope"

    spec = %{
      exe: "/nonexistent/thing",
      args: [],
      cwd: ctx.dir,
      stderr: Path.join(ctx.dir, "x"),
      env: %{}
    }

    assert {:error, why} = Keeper.start_pipes(ctx.keep, key, %{}, spec)
    assert why =~ "cannot run /nonexistent/thing"
    assert Keeper.list(ctx.keep) == []
  end

  test "a socket that a keeper holds is never taken over by another", ctx do
    k = start(ctx, "/bin/cat", [])

    spec = %{exe: "/bin/cat", args: [], cwd: ctx.dir, stderr: k.stderr, env: %{}}
    assert {:error, why} = Keeper.start_pipes(ctx.keep, k.key, %{}, spec)
    assert why =~ "another keeper"
    assert alive?(k.keeper)
  end

  test "a shell on a terminal: typed in, read out, and given again to a viewer that comes back",
       ctx do
    {:ok, socket, keeper, child} =
      Keeper.start_shell(ctx.keep, "shell-1", %{"id" => "shell-1"}, 24, 80)

    {:ok, conn, hello} = Keeper.attach(socket)
    assert %{mode: :shell, child: ^child} = hello
    :ok = Keeper.from(conn, 0)
    :ok = Keeper.data(conn, "echo kept-$((40+2))\r")
    {out, 0, _} = gather(conn, &(elem(&1, 0) =~ "kept-42"))
    # Passed on, released, then the runner goes.
    :ok = Keeper.release(conn, byte_size(out), "")
    :gen_tcp.close(conn)
    {:ok, conn, hello} = Keeper.attach(socket)
    assert hello.base == byte_size(out)
    # What it had already passed on is still there, for a viewer that missed it.
    :ok = Keeper.from(conn, 0)
    {again, 0, _} = gather(conn, &(byte_size(elem(&1, 0)) >= byte_size(out)))
    assert binary_part(again, 0, byte_size(out)) == out
    :ok = Keeper.size(conn, 30, 100)
    :ok = Keeper.data(conn, "stty size; exit 3\r")
    {_, _, others} = gather(conn, &({:ended, 3} in elem(&1, 2)), {again, 0, []})
    assert {:ended, 3} in others
    :ok = Keeper.collected(conn)
    assert gone?([keeper, child])
  end
end
