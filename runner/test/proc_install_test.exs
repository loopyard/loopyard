defmodule LoopyardRunner.ProcInstallTest.FakeInstaller do
  @moduledoc false
  # Stands in for a coding agent's installer: it asks the test before it
  # finishes, and installs a program that echoes its input, or fails.
  @behaviour LoopyardRunner.Tools.Installer

  defp dir, do: Path.join(Application.fetch_env!(:loopyard_runner, :tools_dir), "fakeagent")

  def versions do
    path = Path.join([dir(), "1.0.0", "fakeagent"])
    if File.regular?(path), do: [{"1.0.0", path}], else: []
  end

  def install(version, say) do
    test = :persistent_term.get({__MODULE__, :test})
    say.("Fetching the fake agent.")
    send(test, {:installer, self(), version})

    receive do
      :go ->
        path = Path.join([dir(), "1.0.0", "fakeagent"])
        File.mkdir_p!(Path.dirname(path))
        File.write!(path, "#!/bin/sh\nexec cat\n")
        File.chmod!(path, 0o755)
        LoopyardRunner.Tools.done(say, "Fake agent 1.0.0", path)

      :fail ->
        {:error, "The fake installer stopped (status 7)."}
    end
  end

  def title, do: "Fake agent"

  def roll_forward, do: :ok
end

defmodule LoopyardRunner.ProcInstallTest do
  # A process whose coding agent is not on this machine has it installed
  # first by the tool's registered installer, instead of failing to start.
  use ExUnit.Case, async: false

  alias LoopyardRunner.{Proc, Procs}
  alias LoopyardRunner.ProcInstallTest.FakeInstaller

  setup do
    dir = Path.join(System.tmp_dir!(), "ly-proc-install-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    # Put back as it was: without it, the tools folder is the real one.
    was = Application.get_env(:loopyard_runner, :tools_dir)
    Application.put_env(:loopyard_runner, :tools_dir, Path.join(dir, "tools"))

    Application.put_env(:loopyard_runner, :tools, [
      %{
        kind: "fake",
        program: "fakeagent",
        installer: FakeInstaller,
        prefer_path: false,
        fact: nil
      }
    ])

    :persistent_term.put({FakeInstaller, :test}, self())

    on_exit(fn ->
      if was,
        do: Application.put_env(:loopyard_runner, :tools_dir, was),
        else: Application.delete_env(:loopyard_runner, :tools_dir)

      Application.delete_env(:loopyard_runner, :tools)
      :persistent_term.erase({FakeInstaller, :test})
      File.rm_rf!(dir)
    end)

    %{dir: dir}
  end

  defp start(ctx, cmd, args) do
    id = "i#{System.unique_integer([:positive])}"
    test = self()

    reply =
      Procs.start(id, %{cmd: cmd, args: args, cwd: ctx.dir, env: %{}},
        sink: &send(test, &1),
        state_dir: Path.join(ctx.dir, "state")
      )

    on_exit(fn -> Proc.stop(id) end)
    {id, reply}
  end

  test "a missing coding agent is installed, then started, and input held meanwhile is written",
       ctx do
    {id, reply} = start(ctx, "fakeagent", [])
    assert {:installing, ^id, line} = reply
    assert line in ["Installing fake on this machine.", "Fetching the fake agent."]
    assert_receive {:installer, installer, nil}, 2_000
    assert_receive {:installing, ^id, "Fetching the fake agent."}, 2_000

    # Asked again (a reconnect): still installing, nothing started twice.
    assert {:installing, ^id, _} =
             Procs.start(id, %{cmd: "fakeagent", args: [], cwd: ctx.dir, env: %{}})

    # The message queued on the agent arrives before the program is there.
    Proc.input(id, 2, "second")
    Proc.input(id, 1, "first")
    refute_receive {:taken, ^id, _}, 100

    send(installer, :go)
    assert_receive {:installing, ^id, "Fake agent 1.0.0 is installed: " <> _}, 2_000
    assert_receive {:started, ^id, os_pid}, 2_000
    assert os_pid > 1
    assert_receive {:taken, ^id, 1}, 2_000
    assert_receive {:taken, ^id, 2}, 2_000
    assert_receive {:output, ^id, 1, "first"}, 2_000
    assert_receive {:output, ^id, 2, "second"}, 2_000

    # Installed now: the next start runs it at once.
    {again, reply} = start(ctx, "fakeagent", [])
    assert {:started, ^again, _} = reply
    refute_receive {:installer, _, _}, 100
    for proc <- [id, again], do: stopped(proc)
  end

  # Ended before the test's folder goes, so its stderr file is still there.
  defp stopped(id) do
    Proc.stop(id)
    assert_receive {:exited, ^id, _, _, _}, 5_000
  end

  test "two agents starting at once install it once", ctx do
    {one, {:installing, one, _}} = start(ctx, "fakeagent", [])
    {two, {:installing, two, _}} = start(ctx, "fakeagent", [])
    assert_receive {:installer, installer, nil}, 2_000
    refute_receive {:installer, _, _}, 200
    send(installer, :go)
    assert_receive {:started, ^one, _}, 2_000
    assert_receive {:started, ^two, _}, 2_000
    refute_receive {:installer, _, _}, 100
    for proc <- [one, two], do: stopped(proc)
  end

  test "an install that fails is a failed start, with the installer's words", ctx do
    {id, {:installing, id, _}} = start(ctx, "fakeagent", [])
    assert_receive {:installer, installer, nil}, 2_000
    send(installer, :fail)
    assert_receive {:start_failed, ^id, "The fake installer stopped (status 7)."}, 2_000
    refute Proc.here?(id)
  end

  test "stopped while installing: the install is let go and the end is said", ctx do
    {id, {:installing, id, _}} = start(ctx, "fakeagent", [])
    assert_receive {:installer, installer, nil}, 2_000
    ref = Process.monitor(installer)
    Proc.stop(id)
    assert_receive {:exited, ^id, 1, 143, _}, 2_000
    assert_receive {:DOWN, ^ref, :process, _, _}, 2_000
  end

  test "the agent a bridge starts after -- is installed first too", ctx do
    {id, {:installing, id, _}} = start(ctx, "/bin/sh", ["-c", "exec cat", "--", "fakeagent"])
    assert_receive {:installer, installer, nil}, 2_000
    send(installer, :go)
    assert_receive {:started, ^id, _}, 2_000
    stopped(id)
  end

  test "a program that is no registered coding agent still fails as before", ctx do
    assert {_, {:start_failed, _, "no-such-program-xyz is not installed on this machine"}} =
             start(ctx, "no-such-program-xyz", [])

    refute_receive {:installer, _, _}, 100
  end
end
