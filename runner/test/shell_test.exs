defmodule LoopyardRunner.ShellTest do
  # A real login shell on a real pty (`loopyard-pty`), opened over a real
  # Tether link the way the server opens one: the server's end is a
  # listener here, the runner's handler on the client that dials it.
  use ExUnit.Case, async: false

  alias LoopyardRunner.{Abilities, CLI, Pty}
  alias Tether.Stream

  defmodule Mothership do
    @behaviour Tether.Handler
    @impl true
    def handle_cast(_message, _peer), do: :ok
  end

  defmodule NoSystem do
    @behaviour LoopyardRunner.Systems
    @impl true
    def abilities, do: %{}
    @impl true
    def platform, do: nil
    @impl true
    def needs, do: []
    @impl true
    def keeper, do: nil
  end

  setup do
    # Short: the keepers' sockets are in it.
    dir = Path.join("/tmp", "lysh-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    previous = Application.get_env(:loopyard_runner, :state_dir)
    Application.put_env(:loopyard_runner, :state_dir, Path.join(dir, "state"))

    on_exit(fn ->
      Application.delete_env(:loopyard_runner, :refused)
      Application.delete_env(:loopyard_runner, :system)

      if previous,
        do: Application.put_env(:loopyard_runner, :state_dir, previous),
        else: Application.delete_env(:loopyard_runner, :state_dir)

      # A shell its keeper still holds goes with the test, and so does
      # the wait for it to be opened again.
      for pid <- Task.Supervisor.children(LoopyardRunner.Kept), do: Process.exit(pid, :kill)
      LoopyardRunner.Procs.end_all(state_dir: Path.join(dir, "state"))
      File.rm_rf(dir)
    end)

    {:ok, dir: dir}
  end

  defp link(ctx), do: elem(link_both(ctx), 0)

  # The server's end, and the runner's connection (to drop it).
  defp link_both(ctx) do
    path = Path.join(ctx.dir, "l#{System.unique_integer([:positive])}.sock")
    secret = :crypto.strong_rand_bytes(32)
    shapes = Loopyard.Wire.Shapes

    common = [
      transport: :local,
      path: path,
      secret: secret,
      protocol: shapes.protocol(),
      versions: shapes.versions(),
      max_streams: shapes.max_streams()
    ]

    {:ok, listener} =
      Tether.listen(
        common ++ [handler: Mothership, authenticate: fn hello -> {:ok, hello.machine, %{}} end]
      )

    on_exit(fn -> Tether.stop(listener) end)

    {:ok, client} =
      Tether.connect(
        common ++ [handler: LoopyardRunner.Link.Handler, hello: %{machine: "m"}, assigns: %{}]
      )

    on_exit(fn -> if Process.alive?(client), do: Tether.stop(client) end)
    assert wait_for(fn -> Tether.whereis(listener, "m") != nil end)
    {Tether.whereis(listener, "m"), client}
  end

  defp shell(server, id, rows \\ 24, cols \\ 80) do
    Stream.open(server, {:service, "shell", id, %{rows: rows, cols: cols}}, 10_000)
  end

  # Everything the shell writes until `pattern` shows up in it.
  defp until(stream, pattern, acc \\ "", deadline \\ nil) do
    deadline = deadline || System.monotonic_time(:millisecond) + 15_000
    left = deadline - System.monotonic_time(:millisecond)

    if acc =~ pattern do
      acc
    else
      case left > 0 && Stream.recv(stream, left) do
        {:ok, bytes} -> until(stream, pattern, acc <> bytes, deadline)
        other -> flunk("no #{inspect(pattern)} (#{inspect(other)}) in: #{inspect(acc)}")
      end
    end
  end

  defp type(stream, line), do: :ok = Stream.send(stream, line <> "\r")

  defp wait_for(fun, tries \\ 100) do
    cond do
      fun.() -> true
      tries == 0 -> false
      true -> Process.sleep(50) && wait_for(fun, tries - 1)
    end
  end

  defp alive?(pid), do: match?({_, 0}, System.cmd("kill", ["-0", pid], stderr_to_stdout: true))

  test "the helper is built with the runner and carried in its priv" do
    assert Pty.carried?()
    assert {:ok, _path} = Pty.path()
    assert Abilities.offered()["shell"] == "available"
    assert Abilities.offered()["screen"] in ["available", "off"]
  end

  test "a shell stream is a working login shell on a terminal, as this user in HOME", ctx do
    server = link(ctx)
    assert {:ok, stream} = shell(server, "t1", 30, 100)

    type(stream, "echo SAID-$((6*7)); test -t 0 && echo ON-A-TTY; stty size")
    out = until(stream, ~r/30 100\r?\n/)
    assert out =~ "SAID-42"
    assert out =~ "ON-A-TTY"

    type(stream, "echo WHO=$(id -un) WHERE=$(pwd) LOGIN=$0 RELEASE=${RELEASE_ROOT:-none}")
    out = until(stream, ~r/WHO=[^\s$]+ WHERE=\S+ LOGIN=\S+ RELEASE=[^\s$]+/)

    [_, who, where, login, release] =
      Regex.run(~r/WHO=([^\s$]+) WHERE=(\S+) LOGIN=(\S+) RELEASE=([^\s$]+)/, out)

    assert who == System.get_env("USER", who)
    {uid_name, 0} = System.cmd("id", ["-un"])
    assert who == String.trim(uid_name)
    assert where == System.user_home!()
    # A login shell (its name starts with a dash), with a login's environment.
    assert String.starts_with?(login, "-")
    assert release == "none"
    Stream.reset(stream, :closed)
  end

  test "a resize changes what the shell's terminal says its size is", ctx do
    server = link(ctx)
    {:ok, stream} = shell(server, "t2", 24, 80)
    type(stream, "stty size")
    until(stream, ~r/24 80/)

    assert :ok = Tether.cast(server, {:resize, "t2", 50, 132})
    Process.sleep(200)
    type(stream, "stty size")
    until(stream, ~r/50 132/)
    Stream.reset(stream, :closed)
  end

  test "the stream ending hangs up the shell and everything it started", ctx do
    server = link(ctx)
    {:ok, stream} = shell(server, "t3")
    type(stream, "sleep 4321 & echo PIDS:${$}:${!}:")
    [_, shell_pid, child] = Regex.run(~r/PIDS:(\d+):(\d+):/, until(stream, ~r/PIDS:\d+:\d+:/))
    # A job that ignores the hang-up goes too.
    type(stream, "nohup sleep 4322 >/dev/null 2>&1 & echo NOHUP:${!}:")
    [_, nohup] = Regex.run(~r/NOHUP:(\d+):/, until(stream, ~r/NOHUP:\d+:/))
    assert alive?(shell_pid) and alive?(child) and alive?(nohup)

    Stream.reset(stream, :closed)

    assert wait_for(fn -> not alive?(shell_pid) end)
    assert wait_for(fn -> not alive?(child) end)
    assert wait_for(fn -> not alive?(nohup) end)
    assert wait_for(fn -> LoopyardRunner.Shell.open() == 0 end)
  end

  test "the shell exiting ends the stream with its status, after all it wrote", ctx do
    server = link(ctx)
    {:ok, stream} = shell(server, "t4")
    type(stream, "echo BYE; exit 7")

    read = fn read, acc ->
      case Stream.recv(stream, 15_000) do
        {:ok, bytes} -> read.(read, acc <> bytes)
        other -> {other, acc}
      end
    end

    {ended, out} = read.(read, "")
    assert out =~ "BYE"
    assert ended == {:error, {:reset, {:exited, 7}}}
  end

  test "a machine started with --no-shell refuses a shell whatever the server asks", ctx do
    server = link(ctx)
    {:ok, opts} = CLI.parse(~w(--url https://s:4040 --path / --no-shell))
    assert CLI.refused(opts) == ["shell"]
    Application.put_env(:loopyard_runner, :refused, CLI.refused(opts))

    assert Abilities.offered()["shell"] == "refused"
    assert {:error, {:refused, :refused}} = shell(server, "t5")
    assert LoopyardRunner.Shell.open() == 0
  end

  test "the refusal is kept with the start's other flags, so a restart keeps it" do
    {:ok, opts} = CLI.parse(~w(--url https://s:4040 --path / --no-shell --no-screen))
    flags = CLI.install_flags(opts, nil)
    assert "--no-shell" in flags and "--no-screen" in flags
    {:ok, again} = CLI.parse(flags)
    assert CLI.refused(again) == ["screen", "shell"]

    {:ok, plain} = CLI.parse(~w(--url https://s:4040 --path /))
    assert CLI.refused(plain) == []
    refute Enum.any?(CLI.install_flags(plain, nil), &String.starts_with?(&1, "--no-"))
  end

  test "a system without a shell says so and refuses one", ctx do
    server = link(ctx)
    Application.put_env(:loopyard_runner, :system, NoSystem)

    assert Abilities.offered() == %{
             "awake" => "unsupported",
             "shell" => "unsupported",
             "screen" => "unsupported",
             "screen-viewer" => "unsupported",
             "pack" => "unsupported"
           }

    assert {:error, {:refused, :unsupported}} = shell(server, "t6")
  end

  test "Windows and unknown systems compose no abilities but a pack driver that says it cannot; macOS a shell, a screen, a viewer, staying awake and packing, Linux the same without a screen" do
    alias LoopyardRunner.Systems
    cannot = %{"pack" => {:pack, LoopyardRunner.Pack.Driver.Windows}}
    assert Systems.for_os({:win32, :nt}).abilities() == cannot
    assert Systems.for_os({:unix, :freebsd}).abilities() == cannot
    refute LoopyardRunner.Pack.Driver.Windows.available?()

    assert Systems.for_os({:unix, :darwin}).abilities() == %{
             "shell" => LoopyardRunner.Shell.Pty,
             "screen" => {:port, 5900},
             "screen-viewer" => {:viewer, LoopyardRunner.Opener.MacOS},
             "awake" => {:hold, LoopyardRunner.Awake.Caffeinate},
             "pack" => {:pack, LoopyardRunner.Pack.Driver.Posix}
           }

    assert Systems.for_os({:unix, :linux}).abilities() == %{
             "shell" => LoopyardRunner.Shell.Pty,
             "screen-viewer" => {:viewer, LoopyardRunner.Opener.Linux},
             "awake" => {:hold, LoopyardRunner.Awake.SystemdInhibit},
             "pack" => {:pack, LoopyardRunner.Pack.Driver.Posix}
           }
  end

  test "an unknown service and a malformed size are refused", ctx do
    server = link(ctx)

    assert {:error, {:refused, :unsupported}} =
             Stream.open(server, {:service, "printer", "s2", %{}}, 5_000)

    assert {:error, {:refused, :not_understood}} = shell(server, "t7", 0, 80)

    assert {:error, {:refused, :not_understood}} =
             Stream.open(server, {:service, "shell", "t8", %{rows: 24, cols: 80, x: 1}}, 5_000)
  end

  test "a bundle's helper, unpacked without its executable bit, is run from a private copy",
       ctx do
    {:ok, source} = Pty.path()
    bytes = File.read!(source)
    # As `Keel.Store` unpacks: owner-only, not executable.
    plain = Path.join(ctx.dir, "plain")
    File.write!(plain, bytes)
    File.chmod!(plain, 0o600)
    assert {:ok, copy} = Pty.path_for(plain, Path.join(ctx.dir, "private"))
    assert copy != plain
    assert File.read!(copy) == bytes
    %File.Stat{mode: mode} = File.stat!(copy)
    assert Bitwise.band(mode, 0o777) == 0o700
    %File.Stat{mode: dir_mode} = File.stat!(Path.dirname(copy))
    assert Bitwise.band(dir_mode, 0o777) == 0o700
    # The same bytes again use the same copy.
    assert {:ok, ^copy} = Pty.path_for(plain, Path.join(ctx.dir, "private"))
  end

  test "a dropped link lets go of the shell; opened again, it goes on from where it was", ctx do
    {server, client} = link_both(ctx)
    {:ok, stream} = shell(server, "t9")
    type(stream, "echo PID=$$; echo ONE-$((1+1))")
    out = until(stream, ~r/ONE-2\r?\n/)
    [_, pid] = Regex.run(~r/PID=(\d+)/, out)
    got = byte_size(out)
    type(stream, "sleep 1; echo TWO-$((2+2))")
    Process.sleep(200)
    # The link drops (or the runner stops): the shell is held, not hung up.
    Tether.stop(client)
    assert wait_for(fn -> Registry.lookup(LoopyardRunner.Registry, {:shell_kept, "t9"}) != [] end)
    assert alive?(pid)
    assert LoopyardRunner.Shell.open() == 1

    # The server opens it again from the bytes it had: what it missed
    # comes, and nothing it had comes twice.
    server = link(ctx)

    assert {:ok, stream} =
             Stream.open(
               server,
               {:service, "shell", "t9", %{rows: 24, cols: 80, from: got}},
               10_000
             )

    again = until(stream, ~r/TWO-4/)
    refute again =~ "ONE-2"
    type(stream, "echo SAME=$$")
    assert until(stream, ~r/SAME=\d+/) =~ "SAME=#{pid}"
    Stream.reset(stream, :closed)
    assert wait_for(fn -> not alive?(pid) end)
  end

  test "a shell let go of and not opened again is ended", ctx do
    Application.put_env(:loopyard_runner, :shell_kept_ms, 300)
    on_exit(fn -> Application.delete_env(:loopyard_runner, :shell_kept_ms) end)
    {server, client} = link_both(ctx)
    {:ok, stream} = shell(server, "t10")
    type(stream, "echo PID=$$")
    [_, pid] = Regex.run(~r/PID=(\d+)/, until(stream, ~r/PID=\d+/))
    Tether.stop(client)
    assert wait_for(fn -> not alive?(pid) end)
    assert wait_for(fn -> LoopyardRunner.Shell.open() == 0 end)
  end

  test "a shell that is not here is refused as ended when asked for again", ctx do
    server = link(ctx)

    assert {:error, {:refused, :ended}} =
             Stream.open(
               server,
               {:service, "shell", "t11", %{rows: 24, cols: 80, from: 5}},
               5_000
             )

    assert {:error, {:refused, :not_understood}} =
             Stream.open(
               server,
               {:service, "shell", "t12", %{rows: 24, cols: 80, from: -1}},
               5_000
             )
  end
end
