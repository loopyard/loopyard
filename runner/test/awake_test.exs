defmodule LoopyardRunner.AwakeTest do
  # Keeping the machine awake (`LoopyardRunner.Awake`) with a stand-in for
  # caffeinate: `/bin/sleep` for a length no other process here has, so
  # the test can count its own children by their command line. Nothing
  # real is held, and every child is ended before the test does.
  use ExUnit.Case, async: false

  alias LoopyardRunner.{Abilities, Awake, CLI, Systems}

  defmodule Fake do
    @behaviour LoopyardRunner.Awake
    @impl true
    def available?, do: Application.get_env(:loopyard_runner, :awake_fake_available, true)

    @impl true
    def command(watch) do
      send(Application.get_env(:loopyard_runner, :awake_fake_test), {:watching, watch})
      {"/bin/sleep", [Application.fetch_env!(:loopyard_runner, :awake_fake_length)]}
    end
  end

  defmodule Profile do
    @behaviour LoopyardRunner.Systems
    @impl true
    def abilities, do: %{"awake" => {:hold, LoopyardRunner.AwakeTest.Fake}}
    @impl true
    def platform, do: nil
    @impl true
    def needs, do: []
    @impl true
    def keeper, do: nil
  end

  setup do
    # Seconds, with a fraction only this test uses.
    length = "600.#{System.unique_integer([:positive])}"
    Application.put_env(:loopyard_runner, :awake_fake_length, length)
    Application.put_env(:loopyard_runner, :awake_fake_test, self())
    Application.put_env(:loopyard_runner, :system, Profile)
    File.rm(Path.join(LoopyardRunner.state_dir(), "awake-off"))

    on_exit(fn ->
      # Whatever a failed test left running, ended by its own pid.
      for pid <- children(length), do: System.cmd("/bin/kill", ["-TERM", pid])

      for key <- ~w(awake_fake_length awake_fake_test awake_fake_available system refused)a,
          do: Application.delete_env(:loopyard_runner, key)

      File.rm(Path.join(LoopyardRunner.state_dir(), "awake-off"))
    end)

    {:ok, length: length}
  end

  # The pids running the stand-in with this test's length.
  defp children(length) do
    case System.cmd("/usr/bin/pgrep", ["-f", "^/bin/sleep #{Regex.escape(length)}$"]) do
      {out, 0} -> String.split(out)
      _ -> []
    end
  end

  defp alive?(os_pid), do: match?({_, 0}, System.cmd("/bin/ps", ["-p", to_string(os_pid)]))

  defp start(opts \\ []) do
    name = :"awake_#{System.unique_integer([:positive])}"
    {:ok, pid} = Awake.start_link([name: name, least_ms: 20] ++ opts)
    on_exit(fn -> stop(pid) end)
    {name, pid}
  end

  # Linked to the test, so it may already be ending with it.
  defp stop(pid) do
    GenServer.stop(pid)
  catch
    :exit, _ -> :ok
  end

  defp eventually(fun, tries \\ 100) do
    cond do
      fun.() -> true
      tries == 0 -> flunk("never happened")
      true -> Process.sleep(50) && eventually(fun, tries - 1)
    end
  end

  test "on by default: one child, watching this VM, and none once it stops", ctx do
    {name, pid} = start()
    os_pid = Awake.holding(name)
    assert is_integer(os_pid)
    assert alive?(os_pid)
    vm = System.pid()
    assert_received {:watching, ^vm}
    assert children(ctx.length) == [to_string(os_pid)]

    # Said on again (as each attach says it): still the one.
    :ok = Awake.set(true, name)
    :ok = Awake.set(true, name)
    assert Awake.holding(name) == os_pid
    assert children(ctx.length) == [to_string(os_pid)]

    GenServer.stop(pid)
    refute alive?(os_pid)
    assert children(ctx.length) == []
  end

  test "off ends the child at once and is kept for the next start; on starts one", ctx do
    {name, pid} = start()
    os_pid = Awake.holding(name)

    :ok = Awake.set(false, name)
    assert Awake.holding(name) == nil
    refute alive?(os_pid)
    assert children(ctx.length) == []
    assert File.exists?(Path.join(LoopyardRunner.state_dir(), "awake-off"))

    # A runner started again while the server is away keeps to it.
    GenServer.stop(pid)
    {again, _} = start()
    assert Awake.holding(again) == nil

    :ok = Awake.set(true, again)
    assert is_integer(Awake.holding(again))
    assert length(children(ctx.length)) == 1
    refute File.exists?(Path.join(LoopyardRunner.state_dir(), "awake-off"))
  end

  test "a child that ends is started again, and there is still one", ctx do
    {name, _pid} = start()
    first = Awake.holding(name)
    # The test's own child, by the pid it started.
    System.cmd("/bin/kill", ["-TERM", to_string(first)])

    eventually(fn ->
      now = Awake.holding(name)
      is_integer(now) and now != first
    end)

    assert children(ctx.length) == [to_string(Awake.holding(name))]
  end

  test "a holder killed before it could end its child: the next one ends it first", ctx do
    {name, pid} = start()
    old = Awake.holding(name)
    Process.unlink(pid)
    ref = Process.monitor(pid)
    Process.exit(pid, :kill)
    assert_receive {:DOWN, ^ref, :process, ^pid, :killed}
    # Its terminate never ran: the child is still there.
    assert alive?(old)

    {:ok, again} = Awake.start_link(name: name, least_ms: 20)
    on_exit(fn -> stop(again) end)
    refute alive?(old)
    assert children(ctx.length) == [to_string(Awake.holding(name))]
  end

  test "--no-awake refuses it whatever the server says", ctx do
    {:ok, opts} = CLI.parse(~w(--url https://s:4040 --path / --no-awake))
    assert CLI.refused(opts) == ["awake"]
    assert "--no-awake" in CLI.install_flags(opts, nil)
    Application.put_env(:loopyard_runner, :refused, CLI.refused(opts))

    assert Abilities.offered()["awake"] == "refused"
    {name, _pid} = start()
    assert Awake.holding(name) == nil
    :ok = Awake.set(true, name)
    assert Awake.holding(name) == nil
    assert children(ctx.length) == []
  end

  test "a system with no way says unsupported and holds nothing", ctx do
    Application.put_env(:loopyard_runner, :awake_fake_available, false)
    assert Abilities.offered()["awake"] == "unsupported"
    {name, _pid} = start()
    assert Awake.holding(name) == nil
    assert children(ctx.length) == []

    Application.delete_env(:loopyard_runner, :awake_fake_available)
    assert Abilities.offered()["awake"] == "available"
  end

  test "it is said among the services by every system, and no stream opens it" do
    assert Abilities.offered()["awake"] == "available"
    assert Abilities.accept("awake", "s1", %{}) == {:refuse, :unsupported}

    Application.put_env(:loopyard_runner, :system, Systems.None)
    assert Abilities.offered()["awake"] == "unsupported"
  end

  test "each system's way: caffeinate on macOS, systemd-inhibit on Linux, none on Windows" do
    assert Systems.for_os({:unix, :darwin}).abilities()["awake"] ==
             {:hold, Awake.Caffeinate}

    assert Awake.Caffeinate.command("4321") ==
             {"/usr/bin/caffeinate", ["-i", "-s", "-w", "4321"]}

    assert Systems.for_os({:unix, :linux}).abilities()["awake"] ==
             {:hold, Awake.SystemdInhibit}

    if Awake.SystemdInhibit.available?() do
      {_exe, args} = Awake.SystemdInhibit.command("4321")
      assert "--what=idle:sleep" in args and "--pid=4321" in args
    end

    assert Systems.for_os({:win32, :nt}).abilities()["awake"] == nil
  end

  test "with no runner running, the server's word changes nothing" do
    assert Awake.set(false, :no_such_awake) == :ok
    assert Awake.holding(:no_such_awake) == nil
  end
end
