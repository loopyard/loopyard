defmodule Loopyard.MacOSProgramTest do
  # The Mac's native program (`rel/macos/`), packed by the code `mix package`
  # uses, around a stand-in for the runtime: what macOS is told of it, and
  # what it does in front of the runtime. Signed ad hoc: no identity of
  # anyone's is used here.
  use ExUnit.Case, async: true

  @moduletag skip: not match?({:unix, :darwin}, :os.type())

  setup do
    dir = Path.join(System.tmp_dir!(), "macos-program-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir, exe: Path.join(dir, "loopyard")}
  end

  defp program(ctx, id, runtime) do
    stage = Path.join(ctx.dir, "stage-#{id}")
    File.mkdir_p!(Path.join(stage, "erts-0/bin"))
    File.write!(Path.join(stage, "erts-0/bin/erl"), "#!/bin/sh\n" <> runtime)
    File.chmod!(Path.join(stage, "erts-0/bin/erl"), 0o755)
    File.write!(ctx.exe, Loopyard.TestProgram.pack(stage, id))
    File.chmod!(ctx.exe, 0o755)
  end

  defp env(ctx),
    do: [
      {"HOME", ctx.dir},
      {"XDG_DATA_HOME", Path.join(ctx.dir, "data")},
      {"LOOPYARD_EXE_AS", nil},
      {"LOOPYARD_EXE", nil}
    ]

  defp run(ctx, args), do: System.cmd(ctx.exe, args, env: env(ctx), stderr_to_stdout: true)

  # Started as a job is: its pid.
  defp start(ctx) do
    {pid, 0} =
      System.cmd(
        "/bin/sh",
        ["-c", ~s("$0" server start </dev/null >>"$HOME/out" 2>&1 & echo $!)] ++ [ctx.exe],
        env: env(ctx)
      )

    pid = String.trim(pid)
    runtime = eventually(fn -> read(ctx, "runtime") end, "the runtime starting")
    {pid, String.trim(runtime)}
  end

  defp read(ctx, name) do
    case File.read(Path.join(ctx.dir, name)) do
      {:ok, text} when text != "" -> text
      _ -> nil
    end
  end

  defp alive?(pid), do: match?({_, 0}, System.cmd("kill", ["-0", pid], stderr_to_stdout: true))

  defp ps(pid, what),
    do: "ps" |> System.cmd(["-o", what <> "=", "-p", pid]) |> elem(0) |> String.trim()

  defp eventually(fun, what, tries \\ 300) do
    cond do
      value = fun.() -> value
      tries == 0 -> flunk("#{what} never happened")
      true -> Process.sleep(50) && eventually(fun, what, tries - 1)
    end
  end

  defp codesign(args), do: System.cmd("codesign", args, stderr_to_stdout: true)

  @sleeps ~s(echo $$ >"$HOME/runtime"; exec sleep 600\n)

  test "signed whole, by one name whatever is in it, and named Loopyard in the process list",
       ctx do
    program(ctx, "one", @sleeps)
    assert {_, 0} = codesign(["--verify", "--deep", "--strict", ctx.exe])
    {pid, runtime} = start(ctx)

    # The process started is the one in front, called Loopyard; the runtime
    # is its child.
    assert Path.basename(ps(pid, "comm")) == "Loopyard"
    assert ps(runtime, "ppid") == pid
    app = Path.join(ctx.dir, "data/loopyard/one/Loopyard.app")
    assert {_, 0} = codesign(["--verify", "--deep", "--strict", app])

    said = fn file ->
      {text, 0} = codesign(["-dvv", file])
      text
    end

    for file <- [ctx.exe, app] do
      assert said.(file) =~ "Identifier=ai.loopyard.machine\n"
      assert said.(file) =~ ~r/flags=0x[0-9a-f]+\([a-z,]*runtime\)/
    end

    before = said.(app)
    System.cmd("kill", [pid])
    eventually(fn -> not alive?(pid) end, "its end")
    File.rm!(Path.join(ctx.dir, "runtime"))

    # Another build: the same identifier, and the app itself the same bytes.
    program(ctx, "two", @sleeps <> "# more\n")
    {pid, _} = start(ctx)
    other = Path.join(ctx.dir, "data/loopyard/two/Loopyard.app")
    hash = fn text -> Regex.run(~r/CodeDirectory.*|Identifier=.*/, text) end
    assert hash.(said.(other)) == hash.(before)
    exe = "Contents/MacOS/Loopyard"
    assert File.read!(Path.join(app, exe)) == File.read!(Path.join(other, exe))
    System.cmd("kill", [pid])

    # A changed byte anywhere in it is seen.
    bytes = File.read!(ctx.exe)
    at = div(byte_size(bytes), 2)
    <<head::binary-size(^at), b, rest::binary>> = bytes
    broken = Path.join(ctx.dir, "broken")
    File.write!(broken, <<head::binary, Bitwise.bxor(b, 1), rest::binary>>)
    assert {_, 1} = codesign(["--verify", "--strict", broken])
  end

  test "its build is read from the file without running it", ctx do
    program(ctx, "2.0.0-dev-abc123", "exit 0\n")
    assert LoopyardRunner.Programs.build_of(ctx.exe) == "2.0.0-dev-abc123"
    assert LoopyardRunner.Programs.build_of("/bin/ls") == nil
    File.write!(Path.join(ctx.dir, "cut"), binary_part(File.read!(ctx.exe), 0, 200))
    assert LoopyardRunner.Programs.build_of(Path.join(ctx.dir, "cut")) == nil
  end

  test "arguments, input, output and the exit status pass through", ctx do
    program(ctx, "io", ~S"""
    while [ "$1" != "-extra" ]; do shift; done
    shift
    printf '%s|' "$@"
    read line
    echo "read $line as $LOOPYARD_BUILD from $LOOPYARD_EXE; ${LOOPYARD_PAYLOAD-none}"
    exit 7
    """)

    script = ~s(echo "in it" | "$0" runner acp "a b" '$x' "";  echo "= $?")
    {out, 0} = System.cmd("/bin/sh", ["-c", script, ctx.exe], env: env(ctx))
    assert out == "runner|acp|a b|$x||read in it as io from #{ctx.exe}; none\n= 7\n"
  end

  test "found on PATH, or through a link, it is named by where it was started from", ctx do
    program(ctx, "path", ~s(echo "$LOOPYARD_EXE"\n))
    bin = Path.join(ctx.dir, "bin")
    File.mkdir_p!(bin)
    link = Path.join(bin, "loopyard")
    File.ln_s!(ctx.exe, link)

    env = [{"PATH", bin <> ":/usr/bin:/bin"} | env(ctx)]
    assert {out, 0} = System.cmd("/bin/sh", ["-c", "loopyard version"], env: env)
    assert String.trim(out) == link
  end

  # The runner asks this whether launchd would start it again, and restarts
  # into a new program only then.
  test "the runtime knows it is launchd's job", ctx do
    program(ctx, "job", ~s(echo "job $XPC_SERVICE_NAME"\n))
    env = [{"XPC_SERVICE_NAME", "ai.loopyard2.test"} | env(ctx)]
    assert {"job ai.loopyard2.test\n", 0} = System.cmd(ctx.exe, ["version"], env: env)
  end

  test "told to stop, the runtime is, and its last words and status are kept", ctx do
    program(ctx, "term", ~S"""
    trap 'echo bye >"$HOME/said"; exit 3' TERM
    echo $$ >"$HOME/runtime"
    while :; do sleep 0.1; done
    """)

    {pid, runtime} = start(ctx)
    System.cmd("kill", ["-TERM", pid])
    eventually(fn -> not alive?(pid) end, "its end")
    refute alive?(runtime)
    assert read(ctx, "said") == "bye\n"
  end

  test "it ends by the signal that ended the runtime", ctx do
    program(ctx, "sig", "kill -KILL $$\n")
    script = ~s("$0" version; echo "= $?")

    {out, 0} =
      System.cmd("/bin/sh", ["-c", script, ctx.exe], env: env(ctx), stderr_to_stdout: true)

    assert out =~ "= 137"
  end

  test "killed outright, it leaves no runtime behind", ctx do
    program(ctx, "kill", @sleeps)
    {pid, runtime} = start(ctx)
    assert alive?(runtime)
    System.cmd("kill", ["-KILL", pid])
    eventually(fn -> not alive?(runtime) end, "the runtime ending")
  end

  test "Loopyard.app opened by hand says what to use, and starts nothing", ctx do
    program(ctx, "app", "exit 0\n")
    {_, 0} = run(ctx, ["version"])
    app = Path.join(ctx.dir, "data/loopyard/app/Loopyard.app/Contents/MacOS/Loopyard")
    assert {"Loopyard runs what" <> _, 2} = System.cmd(app, [], stderr_to_stdout: true)
  end
end
