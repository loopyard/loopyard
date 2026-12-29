# Moving an agent to another machine, under everything that goes wrong.
#
# A throwaway mothership and two real runners, each its own program with
# its own home under one scratch folder in /tmp, the runners reaching the
# mothership through a small proxy here that can cut, stall, slow and
# corrupt what passes. After every case the same things are checked, and
# one table is printed at the end.
#
#     test/chaos/run [case ...]          every case, or the ones named
#
# (`test/chaos/run` sets the environment and a node name for this script.)
# Nothing outside the scratch folder is written, no port in 4000-4199 is
# used, and only programs started here are ever signalled.

defmodule Chaos.Proxy do
  @moduledoc """
  A TCP proxy between a runner and the mothership's machine link, with a
  mode that can be changed while it runs: `:pass`, `:down` (every
  connection closed, new ones refused), `:stall` (connections kept, nothing
  passes), `{:slow, bytes_a_second}`, `{:corrupt, after_bytes}` and
  `{:cut, after_bytes}` (once that much more has gone to the mothership,
  one byte is changed, or the connection is closed; then it passes again).
  """
  def start(name, port, to_port) do
    :ets.insert(:chaos, {{:mode, name}, :pass})
    :ets.insert(:chaos, {{:up, name}, 0})

    {:ok, listen} =
      :gen_tcp.listen(port, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])

    spawn_link(fn -> accept(name, listen, to_port) end)
    :ok
  end

  def mode(name), do: :ets.lookup_element(:chaos, {:mode, name}, 2)

  def set(name, mode) do
    :ets.insert(:chaos, {{:up, name}, 0})
    :ets.insert(:chaos, {{:mode, name}, mode})

    if mode == :down do
      for {_, sock} <- :ets.take(:chaos_socks, {:socks, name}), do: :gen_tcp.close(sock)
    end

    :ok
  end

  def passed(name), do: :ets.lookup_element(:chaos, {:up, name}, 2)

  @doc "All that passed since `zero/0`: to the mothership (`:up`) or from it."
  def total(name, way) do
    case :ets.lookup(:chaos, {:total, name, way}) do
      [{_, n}] -> n
      _ -> 0
    end
  end

  def zero, do: :ets.match_delete(:chaos, {{:total, :_, :_}, :_})

  defp accept(name, listen, to_port) do
    {:ok, client} = :gen_tcp.accept(listen)

    if mode(name) == :down do
      :gen_tcp.close(client)
    else
      case :gen_tcp.connect({127, 0, 0, 1}, to_port, [:binary, active: false], 2_000) do
        {:ok, server} ->
          :ets.insert(:chaos_socks, {{:socks, name}, client})
          :ets.insert(:chaos_socks, {{:socks, name}, server})
          spawn(fn -> pump(name, :up, client, server) end)
          spawn(fn -> pump(name, :down, server, client) end)

        _ ->
          :gen_tcp.close(client)
      end
    end

    accept(name, listen, to_port)
  end

  defp pump(name, way, from, to) do
    case :gen_tcp.recv(from, 0, 250) do
      {:ok, data} ->
        if pass(name, way, data, to) == :ok, do: pump(name, way, from, to), else: shut(from, to)

      {:error, :timeout} ->
        pump(name, way, from, to)

      {:error, _} ->
        shut(from, to)
    end
  end

  defp shut(from, to) do
    :gen_tcp.close(from)
    :gen_tcp.close(to)
  end

  defp pass(name, way, data, to) do
    case mode(name) do
      :pass ->
        count(name, way, data)
        :gen_tcp.send(to, data)

      :down ->
        :closed

      :stall ->
        Process.sleep(100)
        pass(name, way, data, to)

      {:slow, rate} ->
        # In pieces of a tenth of a second's worth, each waited for.
        piece = max(div(rate, 10), 1)

        case data do
          <<now::binary-size(^piece), rest::binary>> ->
            count(name, way, now)

            with :ok <- :gen_tcp.send(to, now) do
              Process.sleep(100)
              pass(name, way, rest, to)
            end

          _ ->
            count(name, way, data)
            Process.sleep(div(byte_size(data) * 1000, rate))
            :gen_tcp.send(to, data)
        end

      {kind, after_bytes} when kind in [:corrupt, :cut] ->
        if way == :up and count(name, way, data) >= after_bytes do
          :ets.insert(:chaos, {{:mode, name}, :pass})

          case kind do
            :cut ->
              :closed

            :corrupt ->
              at = div(byte_size(data), 2)
              <<head::binary-size(^at), byte, tail::binary>> = data
              :gen_tcp.send(to, <<head::binary, Bitwise.bxor(byte, 0x5A), tail::binary>>)
          end
        else
          :gen_tcp.send(to, data)
        end
    end
  end

  defp count(name, way, data) do
    key = {:total, name, way}
    :ets.update_counter(:chaos, key, byte_size(data), {key, 0})
    if way == :up, do: :ets.update_counter(:chaos, {:up, name}, byte_size(data)), else: 0
  end
end

defmodule Chaos.World do
  @moduledoc "The three programs, their folders, and the calls into the mothership."

  @here Path.expand("../..", __DIR__)
  @cookie "lychaos#{:os.getpid()}"

  def root, do: :persistent_term.get(:chaos_root)
  def port, do: :persistent_term.get(:chaos_port)
  def dir(parts), do: Path.join([root() | List.wrap(parts)])
  def here, do: @here

  # The mothership's node. Every call into it goes through here.
  def node_m, do: :"lychaosm#{port()}@#{host()}"
  defp host, do: node() |> to_string() |> String.split("@") |> List.last()

  def m(mod, fun, args \\ [], ms \\ 60_000) do
    case :rpc.call(node_m(), mod, fun, args, ms) do
      {:badrpc, why} -> {:badrpc, why}
      other -> other
    end
  end

  def r(name, mod, fun, args \\ [], ms \\ 30_000),
    do: :rpc.call(:"lychaos#{name}#{port()}@#{host()}", mod, fun, args, ms)

  # A program of ours: started under sh so its pid is the program's own,
  # its output kept in a file, its pid remembered so only it is signalled.
  def spawn_os(name, dir, env, argv) do
    log = dir("#{name}.log")
    line = Enum.map_join(argv, " ", &sh/1)

    port =
      Port.open({:spawn_executable, "/bin/sh"}, [
        :binary,
        args: ["-c", "exec #{line} >> #{sh(log)} 2>&1 < /dev/null"],
        cd: dir,
        env:
          for(
            {k, v} <- env,
            do: {String.to_charlist(k), if(v, do: String.to_charlist(v), else: false)}
          )
      ])

    {:os_pid, pid} = Port.info(port, :os_pid)
    :ets.insert(:chaos, {{:pid, name}, pid})
    :ets.insert(:chaos, {{:port, name}, port})
    pid
  end

  defp sh(text), do: "'" <> String.replace(to_string(text), "'", "'\\''") <> "'"

  def pid(name), do: :ets.lookup_element(:chaos, {:pid, name}, 2)

  def alive?(name) do
    case :ets.lookup(:chaos, {:pid, name}) do
      [{_, pid}] -> match?({_, 0}, System.cmd("kill", ["-0", "#{pid}"], stderr_to_stdout: true))
      [] -> false
    end
  end

  # Only ever a pid this script started.
  def kill(name, signal \\ "KILL") do
    if alive?(name),
      do: System.cmd("kill", ["-#{signal}", "#{pid(name)}"], stderr_to_stdout: true)

    wait(fn -> not alive?(name) end, "#{name} gone", 20_000)
  end

  defp base_env(home) do
    real = System.user_home!()

    %{
      "HOME" => home,
      "XDG_DATA_HOME" => Path.join(home, "xdg"),
      "MIX_HOME" => System.get_env("MIX_HOME") || Path.join(real, ".mix"),
      "HEX_HOME" => System.get_env("HEX_HOME") || Path.join(real, ".hex"),
      "MIX_ENV" => "test",
      "LOOPYARD_RELAY" => "/nonexistent",
      "LOOPYARD_TEST_PORT" => "#{port()}",
      "LOOPYARD_EXE" => nil,
      "LOOPYARD_BUILD" => nil
    }
  end

  # The mothership as it is here, or as `main_mothership/0` built it.
  def start_mothership(from \\ @here) do
    home = dir("m/home")
    File.mkdir_p!(home)

    boot = """
    Application.put_env(:loopyard, :home, #{inspect(dir("m/data"))}, persistent: true)
    Application.put_env(:loopyard, :claude_cmd, #{inspect(dir("claude-cmd"))}, persistent: true)
    Application.put_env(:loopyard, :local_runner, false, persistent: true)
    # Never the ports the owner's own server gives out.
    Application.put_env(:loopyard, :ports, #{port() + 30}..#{port() + 59}, persistent: true)
    # A turn here never ends by itself: it is not given three minutes to.
    Application.put_env(:loopyard, :update_finish_ms, 3_000, persistent: true)
    {:ok, _} = Application.ensure_all_started(:loopyard)
    """

    File.write!(dir("m/boot.exs"), boot)

    spawn_os("m", from, base_env(home), [
      "elixir",
      "--sname",
      "lychaosm#{port()}",
      "--cookie",
      @cookie,
      "-S",
      "mix",
      "run",
      "--no-start",
      "--no-halt",
      dir("m/boot.exs")
    ])

    Node.set_cookie(String.to_atom(@cookie))

    wait(
      fn ->
        Node.connect(node_m()) == true and is_integer(m(Loopyard.RunnerLink, :link_port)) and
          is_list(m(Loopyard.Machines, :list))
      end,
      "the mothership up",
      180_000
    )
  end

  # A runner as its own program. The command line's join needs https, which
  # this throwaway server does not have, so the runner is started the way
  # `loopyard runner start` starts it once it has joined: its own key in its
  # own folder, the server's pin, the machine link's address (the proxy).
  def start_runner(name) do
    home = dir("#{name}/home")
    state = dir("#{name}/state")
    File.mkdir_p!(home)
    File.mkdir_p!(state)
    File.mkdir_p!(dir("#{name}/work"))
    proxy = :persistent_term.get({:chaos_proxy, name})
    # Empty, or a login shell there asks how it is to be set up.
    for file <- [".zshrc", ".zprofile", ".bash_profile"], do: File.touch!(Path.join(home, file))
    File.write!(dir("#{name}/pin"), :erlang.term_to_binary(m(Loopyard.ServerKey, :pin)))

    boot = """
    Application.put_env(:loopyard_runner, :state_dir, #{inspect(state)})
    Application.put_env(:loopyard_runner, :roots, [#{inspect(dir("#{name}/work"))}])
    Application.put_env(:loopyard_runner, :refused, ["awake"])
    # A stand-in for Screen Sharing, never this Mac's own.
    Application.put_env(:loopyard_runner, :machine_ports, %{"screen" => #{:persistent_term.get(:chaos_echo)}})
    key = LoopyardRunner.MachineKey.ensure()
    File.write!(#{inspect(dir("#{name}/certificate"))}, :erlang.term_to_binary(key.certificate))
    wait = fn wait -> if File.exists?(#{inspect(dir("#{name}/allowed"))}), do: :ok, else: (Process.sleep(100); wait.(wait)) end
    wait.(wait)
    :ok =
      LoopyardRunner.attach(
        url: "http://127.0.0.1:#{port()}",
        pin: :erlang.binary_to_term(File.read!(#{inspect(dir("#{name}/pin"))})),
        key: key,
        link: {"127.0.0.1", #{proxy}},
        machine: #{inspect(name)}
      )
    """

    File.write!(dir("#{name}/boot.exs"), boot)

    # The runner as it is here; or, for a machine that has not been
    # updated, as it was before it could pack (`older_runner/0`).
    from = :persistent_term.get({:chaos_runner, name}, Path.join(@here, "runner"))

    spawn_os(name, from, base_env(home), [
      "elixir",
      "--sname",
      "lychaos#{name}#{port()}",
      "--cookie",
      @cookie,
      "-S",
      "mix",
      "run",
      "--no-halt",
      dir("#{name}/boot.exs")
    ])
  end

  # A machine joins as its runner does: it asks with a one-time code,
  # showing its key, and an owner allows it. The code is never printed.
  def join(name) do
    File.rm(dir("#{name}/allowed"))
    File.rm(dir("#{name}/certificate"))
    start_runner(name)

    certificate =
      wait(
        fn ->
          match?({:ok, _}, File.read(dir("#{name}/certificate"))) &&
            :erlang.binary_to_term(File.read!(dir("#{name}/certificate")))
        end,
        "#{name}'s key",
        180_000
      )

    {:ok, request} =
      m(Loopyard.Machines, :ask, [m(Loopyard.Machines, :invite), name, certificate])

    {:ok, machine} = m(Loopyard.Machines, :allow, [request.id, owner()])
    File.write!(dir("#{name}/allowed"), "")
    wait(fn -> m(Loopyard.Machines, :attached?, [machine.id]) end, "#{name} attached", 60_000)
    :persistent_term.put({:chaos_machine, name}, machine)
    machine
  end

  def machine(name), do: :persistent_term.get({:chaos_machine, name})

  # The last commit before a runner could pack: what a machine that has
  # not had its update runs.
  @before "1defdee2a00e8ce655ca87117f12dc344cc90d40"

  # The last commit before what is packed was listed first (and on the
  # Tether before, 1529987). It packs another way, so a machine or a server
  # on it takes no part in a move with one from since.
  @unlisted "161947694d08ceee64ca2edf4abba5a92a3e8cee"

  # A build from since then that packs the same way, but knows nothing of
  # what a move leaves behind: it writes no list of what it sent, and cannot
  # look at a folder. Moves to and from it are offered.
  @listed "78938264"

  @doc """
  A third machine, "old", whose runner is the code of the commit before
  moves existed, built in this run's folder (read out of the repository
  with `git archive`; nothing is written there). Joined once.
  """
  def older, do: other_runner("old", @before, 13)

  @doc """
  A machine "unlisted", whose runner and Tether are those of the last
  commit before packs were listed. Joined once.
  """
  def unlisted, do: other_runner("unlisted", @unlisted, 14)

  @doc """
  A machine "listed", whose runner packs as this one does and has not had
  the update that looks at what a move leaves. Joined once.
  """
  def listed, do: other_runner("listed", @listed, 15)

  defp other_runner(name, commit, offset) do
    case :persistent_term.get({:chaos_machine, name}, nil) do
      nil ->
        to = built("runner-#{name}", commit, "runner kernel keel", "runner")
        :persistent_term.put({:chaos_runner, name}, to)
        link = m(Loopyard.RunnerLink, :link_port)
        Chaos.Proxy.start(name, port() + offset, link)
        :persistent_term.put({:chaos_proxy, name}, port() + offset)
        join(name)

      machine ->
        machine
    end
  end

  @doc "The folder of a mothership from before packs were listed."
  def unlisted_mothership, do: built("mothership-unlisted", @unlisted, "", "")

  # `paths` of `commit` in this run's folder, `project` compiled there with
  # its own dependencies (Tether's revision among them).
  defp built(folder, commit, paths, project) do
    to = dir(folder)
    at = Path.join(to, project)

    unless File.exists?(to) do
      File.mkdir_p!(to)
      archive = "git -C \"$0\" archive #{commit} #{paths} | tar -x -C \"$1\""
      {_, 0} = System.cmd("/bin/sh", ["-c", archive, @here, to], stderr_to_stdout: true)

      # What is the same is copied; `deps.get` puts right what is not.
      {_, 0} = System.cmd("cp", ["-R", Path.join([@here, project, "deps"]), at])

      for task <- ["deps.get", "compile"] do
        {out, code} =
          System.cmd("mix", [task],
            cd: at,
            env: [{"MIX_ENV", "test"}, {"LOOPYARD_RELAY", "/nonexistent"}],
            stderr_to_stdout: true
          )

        if code != 0, do: throw({folder, String.slice(out, -400, 400)})
      end
    end

    at
  end

  # The machines that joined, by name.
  def names,
    do:
      for(
        name <- ["one", "two", "unlisted", "listed"],
        :persistent_term.get({:chaos_machine, name}, nil),
        do: name
      )

  def owner do
    Enum.find(m(Loopyard.People, :list), &(&1.name == "Chaos owner")) ||
      elem(m(Loopyard.People, :create, ["Chaos owner", "owner"]), 1)
  end

  def attached?(name), do: m(Loopyard.Machines, :attached?, [machine(name).id]) == true

  def wait(fun, what, ms \\ 30_000) do
    until = System.monotonic_time(:millisecond) + ms
    wait_until(fun, what, until)
  end

  defp wait_until(fun, what, until) do
    value =
      try do
        fun.()
      catch
        _, _ -> nil
      end

    cond do
      value -> value
      System.monotonic_time(:millisecond) > until -> throw({:never, what})
      true -> Process.sleep(50) && wait_until(fun, what, until)
    end
  end

  # Everything started here that is still running: the three programs, and
  # the keepers their agents run under (found by this run's scratch folder
  # in their command lines, which no other program has).
  def ours do
    {out, _} = System.cmd("ps", ["-axo", "pid=,command="])

    for line <- String.split(out, "\n", trim: true),
        String.contains?(line, root()),
        [pid, command] = String.split(String.trim(line), " ", parts: 2),
        pid != "#{:os.getpid()}",
        do: {String.to_integer(pid), command}
  end

  def stop_all do
    for name <- names(), alive?(name) do
      try do
        r(name, LoopyardRunner.Procs, :end_all, [], 10_000)
      catch
        _, _ -> :ok
      end
    end

    for name <- ["one", "two", "unlisted", "listed", "old", "m"], do: kill(name, "TERM")
    Process.sleep(500)
    # Whatever of ours outlived them (keepers are made to): named by this
    # run's folder, so never anyone else's.
    for {pid, _command} <- ours(),
        do: System.cmd("kill", ["-KILL", "#{pid}"], stderr_to_stdout: true)
  end
end

defmodule Chaos.Folders do
  @moduledoc "Real folders to move, and what is in them, hashed."

  # Every entry under `dir`: kind, mode, link target, and a file's bytes.
  # `.git` is left out when `git: false` (a worktree arrives as a
  # repository of its own, so its `.git` is another shape by design).
  def tree(dir, opts \\ []) do
    skip_git = opts[:git] == false

    for path <- Path.wildcard(Path.join(dir, "**"), match_dot: true),
        rel = Path.relative_to(path, dir),
        not (skip_git and (rel == ".git" or String.starts_with?(rel, ".git/"))),
        into: %{} do
      stat = File.lstat!(path, time: :posix)

      {rel,
       case stat.type do
         :regular -> {:file, stat.mode, stat.mtime, hash_file(path)}
         :symlink -> {:link, File.read_link!(path)}
         other -> {other, stat.mode}
       end}
    end
  end

  def hash(dir, opts \\ []),
    do:
      :crypto.hash(:sha256, :erlang.term_to_binary(Enum.sort(tree(dir, opts))))
      |> Base.encode16(case: :lower)

  defp hash_file(path) do
    path
    |> File.stream!(1_048_576)
    |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
    |> :crypto.hash_final()
  end

  def plain(dir, bytes \\ 200_000, files \\ 12) do
    File.mkdir_p!(Path.join(dir, "lib/deep/er"))
    File.mkdir_p!(Path.join(dir, "empty"))
    each = max(div(bytes, files), 1)

    # Half of each file is random and half is text, so it packs about as
    # real work does: neither all noise nor all the same.
    for n <- 1..files do
      sub = if files > 200, do: "lib/deep/er/d#{rem(n, 200)}", else: "lib/deep/er"
      if files > 200, do: File.mkdir_p!(Path.join(dir, sub))
      half = div(each, 2)

      text =
        :binary.copy("defmodule Thing#{n} do\n  def value, do: #{n}\nend\n", div(half, 40) + 1)

      File.write!(Path.join([dir, sub, "f#{n}.bin"]), [
        :crypto.strong_rand_bytes(half),
        binary_part(text, 0, min(half, byte_size(text)))
      ])
    end

    File.write!(Path.join(dir, ".env"), "SECRET=not-one\n")
    File.write!(Path.join(dir, "run.sh"), "#!/bin/sh\necho hi\n")
    File.chmod!(Path.join(dir, "run.sh"), 0o755)
    File.ln_s!("lib/deep", Path.join(dir, "link"))
    dir
  end

  def git(dir, args) do
    env = [
      {"GIT_CONFIG_GLOBAL", "/dev/null"},
      {"GIT_CONFIG_SYSTEM", "/dev/null"},
      {"GIT_AUTHOR_NAME", "Chaos"},
      {"GIT_AUTHOR_EMAIL", "chaos@example.invalid"},
      {"GIT_COMMITTER_NAME", "Chaos"},
      {"GIT_COMMITTER_EMAIL", "chaos@example.invalid"}
    ]

    {out, code} = System.cmd("git", ["-C", dir | args], env: env, stderr_to_stdout: true)
    if code != 0, do: throw({:git, args, out})
    String.trim(out)
  end

  def repo(dir, bytes \\ 200_000) do
    plain(dir, bytes)
    git(dir, ["init", "-q", "-b", "main"])
    File.write!(Path.join(dir, ".gitignore"), ".env\nbuild/\n")
    git(dir, ["add", "-A"])
    git(dir, ["commit", "-q", "-m", "first"])
    # Uncommitted, staged and ignored work, all of which must arrive.
    File.write!(Path.join(dir, "run.sh"), "#!/bin/sh\necho changed\n")
    File.write!(Path.join(dir, "new.txt"), "staged\n")
    git(dir, ["add", "new.txt"])
    File.mkdir_p!(Path.join(dir, "build"))
    File.write!(Path.join(dir, "build/out.o"), :crypto.strong_rand_bytes(5_000))
    dir
  end

  # An org folder: a repository, and a worktree of it with uncommitted work.
  # The worktree is what is given back.
  def worktree(org, bytes \\ 200_000) do
    main = repo(Path.join(org, "app"), bytes)
    tree = Path.join(org, "app-feature")
    git(main, ["worktree", "add", "-q", "-b", "feature", tree])
    File.write!(Path.join(tree, "feature.txt"), "not committed\n")
    File.write!(Path.join(tree, "run.sh"), "#!/bin/sh\necho feature\n")
    tree
  end

  def status(dir),
    do:
      {git(dir, ["status", "--porcelain"]), git(dir, ["rev-parse", "HEAD"]), git(dir, ["diff"]),
       git(dir, ["diff", "--cached"])}
end

defmodule Chaos do
  import Chaos.World
  alias Chaos.{Folders, Proxy}

  @agents Loopyard.Agents

  # ---- an agent with a real folder on machine "one"

  def scene(name, kind \\ :plain, opts \\ []) do
    from = opts[:on] || "one"
    to = opts[:to] || if(from == "one", do: "two", else: "one")
    base = dir("#{from}/work/#{name}")
    bytes = opts[:bytes] || 200_000

    {folder, watched} =
      case kind do
        :plain ->
          {Folders.plain(base, bytes, opts[:files] || 12), [base]}

        :repo ->
          {Folders.repo(base, bytes), [base]}

        :worktree ->
          {Folders.worktree(base, bytes),
           [Path.join(base, "app"), Path.join(base, "app-feature")]}

        # A worktree whose repository the other machine has too, as a
        # clone made before the worktree's last commit.
        :joining ->
          tree = Folders.worktree(base, bytes)
          there = dir("#{to}/work/#{name}/app")
          File.mkdir_p!(Path.dirname(there))

          Folders.git(Path.dirname(there), [
            "clone",
            "-q",
            # Its own files: a clone on one disk shares them otherwise.
            "--no-hardlinks",
            Path.join(base, "app"),
            there
          ])

          File.write!(Path.join(tree, "later.txt"), "a commit the other machine lacks\n")
          Folders.git(tree, ["add", "later.txt"])
          Folders.git(tree, ["commit", "-q", "-m", "later", "later.txt"])
          File.write!(Path.join(tree, "staged.txt"), "staged, not committed\n")
          Folders.git(tree, ["add", "staged.txt"])
          {tree, [Path.join(base, "app"), Path.join(base, "app-feature")]}
      end

    there = if kind == :joining, do: dir("#{to}/work/#{name}/app")
    kind = if kind == :joining, do: :worktree, else: kind

    {:ok, agent} =
      m(@agents, :create, [
        %{
          "folder" => folder,
          "name" => name,
          "machine_id" => machine(from).id,
          "account_id" => :persistent_term.get(:chaos_account).id
        }
      ])

    target = dir("#{to}/work/#{name}" <> if(kind == :worktree, do: "/app-feature", else: ""))

    scene = %{
      name: name,
      kind: kind,
      id: agent.id,
      from: from,
      to: to,
      folder: folder,
      target: target,
      watched: watched,
      there: there
    }

    case opts[:state] || :idle do
      :never -> :ok
      :idle -> talk(scene, "hello")
      :working -> work(scene)
    end

    scene |> Map.put(:before, snapshot(scene)) |> Map.put(:before_trees, trees(scene))
  end

  def trees(scene), do: Map.new(scene.watched, &{&1, Folders.tree(&1)})

  # Which names under the watched folders are not as they were.
  def changed(scene) do
    for {dir, was} <- scene[:before_trees] || %{},
        now = Folders.tree(dir),
        name <- Enum.uniq(Map.keys(was) ++ Map.keys(now)),
        was[name] != now[name],
        do: Path.join(Path.basename(dir), name)
  end

  def unmoved_note(id),
    do:
      Enum.find(
        Enum.reverse(notes(id)),
        &(&1 =~ ~r/not moved to|was cancelled|stopped when Loopyard/)
      )

  def snapshot(scene), do: Map.new(scene.watched, &{&1, Folders.hash(&1)})

  def view(id), do: m(@agents, :view, [id])
  def agent(id), do: m(@agents, :get, [id])
  def said(id), do: for(%{kind: :text, text: text} <- view(id).items, do: text)
  def notes(id), do: for(%{kind: :note, text: text} <- view(id).items, is_binary(text), do: text)

  # A turn, answered: what the stand-in said back, which names its session.
  def talk(scene, text) do
    had = length(said(scene.id))
    :ok = m(@agents, :send_message, [scene.id, text])
    wait(fn -> length(said(scene.id)) > had end, "an answer to #{text}", 40_000)
    wait(fn -> view(scene.id).status.phase != :working end, "the turn over", 20_000)
    List.last(said(scene.id))
  end

  def session(text),
    do:
      text |> to_string() |> String.split(" session ") |> List.last() |> String.split(" ") |> hd()

  # A turn that does not end by itself.
  def work(scene) do
    :ok = m(@agents, :send_message, [scene.id, "slow build"])
    wait(fn -> view(scene.id).status.phase == :working end, "the agent working", 40_000)
    Process.sleep(300)
  end

  def plan(scene, opts \\ %{}) do
    m(
      @agents,
      :move_plan,
      [scene.id, machine(scene.to).id, Map.merge(%{"path" => scene.target}, opts)],
      120_000
    )
  end

  def move(scene, opts \\ %{}) do
    plan = plan(scene, opts)

    if plan["ok"] == true,
      do: m(@agents, :move_machine, [scene.id, plan]),
      else: {:error, plan["problem"] || first_problem(plan)}
  end

  def first_problem(plan),
    do: Enum.find_value(plan["checks"] || [], "not allowed", &(&1["ok"] == false && &1["text"]))

  def step(id, name) do
    case view(id) do
      %{move: %{steps: steps}} -> Enum.find_value(steps, &(&1.id == name && &1.state))
      _ -> nil
    end
  end

  def outcome(id) do
    case view(id) do
      %{move: %{outcome: outcome}} -> outcome
      _ -> nil
    end
  end

  def at(scene, name, ms \\ 60_000),
    do: wait(fn -> step(scene.id, name) in [:live, :done] end, "step #{name}", ms)

  def settled(scene, ms \\ 90_000),
    do:
      wait(
        fn -> outcome(scene.id) not in [nil, :going] && outcome(scene.id) end,
        "the move settled",
        ms
      )

  def moved?(scene), do: agent(scene.id).machine_id == machine(scene.to).id

  # ---- the checks made after every case

  # What is written and not in place yet, and what is being taken away.
  # (`find`, since a case leaves 200,000 files that are walked each time.)
  def arriving do
    kinds = ["-name", ".loopyard-arriving-*", "-o", "-name", ".loopyard-leaving-*"]
    {out, _} = System.cmd("find", Enum.map(names(), &dir/1) ++ kinds, stderr_to_stdout: true)

    for path <- String.split(out, "\n", trim: true),
        String.starts_with?(Path.basename(path), ".loopyard-"),
        # What is written down of it is the ledger's (`ledgers/0`).
        not String.contains?(path, "/state/moves/"),
        do: path
  end

  # What a machine notes of moves: their parts, what it takes away, and
  # the bundles of commits that ride along.
  def ledgers do
    for name <- names(),
        kept <- ["*.json", "leaving/.*", "riding/*"],
        path <- Path.wildcard(dir("#{name}/state/moves/#{kept}"), match_dot: true),
        do: path
  end

  # Processes in the three programs that are still carrying, packing or unpacking.
  def busy do
    # Sent as text: a function made here is not one the other program has.
    there = fn node, mods ->
      code = """
      for pid <- Process.list(),
          {:current_stacktrace, stack} <- [Process.info(pid, :current_stacktrace)],
          Enum.any?(stack, fn {mod, _, _, _} -> mod in #{inspect(mods)} end),
          do: Enum.map(stack, fn {mod, name, arity, _} -> {mod, name, arity} end)
      """

      case :rpc.call(node, Code, :eval_string, [code], 10_000) do
        {list, _} when is_list(list) -> list
        _ -> []
      end
    end

    host = node() |> to_string() |> String.split("@") |> List.last()

    there.(node_m(), [Loopyard.Moves]) ++
      Enum.concat(
        for name <- names(), alive?(name) do
          there.(:"lychaos#{name}#{port()}@#{host}", [
            LoopyardRunner.Pack,
            LoopyardRunner.Pack.Away,
            LoopyardRunner.Pack.Survey
          ])
        end
      )
  end

  # Nothing of a move anywhere; or, for one that is kept for another try,
  # what arrived of it in one place, and one note of that.
  def quiet?(kept?) do
    busy() == [] and
      if kept? do
        there = arriving()

        length(ledgers()) == 1 and there != [] and
          Enum.all?(there, &String.starts_with?(Path.basename(&1), ".loopyard-arriving-"))
      else
        arriving() == [] and ledgers() == []
      end
  end

  def check(scene, expect) do
    kept? = expect[:kept] == true

    # Everything is given a moment to be put back before it is looked at.
    quiet =
      try do
        wait(fn -> quiet?(kept?) end, "quiet", 60_000)
        true
      catch
        _ ->
          IO.puts("   still there: #{inspect({arriving(), ledgers(), busy()}, limit: 40)}")
          false
      end

    moved = moved?(scene)
    record = agent(scene.id)
    move = view(scene.id)[:move]

    a = snapshot(scene) == scene.before
    if not a, do: IO.puts("   the source changed: #{inspect(Enum.take(changed(scene), 12))}")

    b =
      cond do
        moved and scene.kind == :worktree ->
          Folders.hash(scene.target, git: false) == Folders.hash(scene.folder, git: false) and
            Folders.status(scene.target) == Folders.status(scene.folder) and
            Folders.git(scene.target, ["fsck", "--no-progress"]) |> is_binary()

        moved ->
          Folders.hash(scene.target) == Folders.hash(scene.folder)

        true ->
          expect[:target_kept] || not File.exists?(scene.target)
      end

    # Startable on exactly one machine, with what was said still there.
    before = said(scene.id)

    c =
      try do
        m(@agents, :move_seen, [scene.id])
        if view(scene.id).status.phase == :working, do: m(@agents, :stop, [scene.id])
        wait(fn -> view(scene.id).status.phase != :working end, "it stopped", 20_000)
        word = "ping#{System.unique_integer([:positive])}"
        answer = talk(scene, word)
        # The same session carried on, where it had one, not a new one.
        named = before |> Enum.filter(&(&1 =~ " session ")) |> List.last()
        same = named == nil or session(answer) == session(named)
        if not same, do: IO.puts("   a new session: #{session(answer)}, was #{session(named)}")
        now = said(scene.id)
        on = agent(scene.id).machine_id
        folder = m(@agents, :full_folder, [agent(scene.id)])

        same and Enum.all?(before, &(&1 in now)) and
          on == if(moved, do: machine(scene.to).id, else: machine(scene.from).id) and
          folder == if(moved, do: scene.target, else: scene.folder)
      catch
        _ -> false
      end

    d = quiet and m(Loopyard.Moves, :kept, [scene.id]) == nil

    e =
      case {moved, move} do
        {true, %{outcome: :done}} ->
          Enum.any?(notes(scene.id), &(&1 =~ "Continued on #{scene.to}."))

        {false, %{outcome: {:failed, line}}} ->
          is_binary(line) and line != "" and
            not Enum.any?(notes(scene.id), &(&1 =~ "Continued on #{scene.to}."))

        # An archived agent has no page: the list of the batch said it.
        {true, nil} ->
          expect[:no_steps] == true

        # No steps to show: refused before it began, or said in the
        # conversation (cancelled before anything was stopped; put back as
        # the server stopped).
        {false, nil} ->
          (expect[:refused] == true or unmoved_note(scene.id) != nil) and
            not Enum.any?(notes(scene.id), &(&1 =~ "Continued on"))

        _ ->
          false
      end

    said =
      case move do
        %{outcome: {:failed, line}} -> line
        %{outcome: :done} -> "moved"
        _ -> expect[:said] || unmoved_note(scene.id) || "refused before it began"
      end

    %{a: a, b: b, c: c, d: d, e: e, moved: moved, said: said, record: record}
  end

  # What a case leaves for a next try (looked at by then) is not the next
  # case's.
  defp clear do
    for name <- names(),
        path <- Path.wildcard(dir("#{name}/state/moves/*.json")),
        do: m(Loopyard.Moves, :discard, [machine(name).id, Path.basename(path, ".json")])

    wait(fn -> quiet?(false) end, "everything cleared", 30_000)
    # Sixty cases' folders were some gigabytes by the end.
    for name <- names(),
        path <- Path.wildcard(dir("#{name}/work/*")),
        Path.basename(path) != "small",
        do: File.rm_rf(path)
  catch
    _kind, _ -> IO.puts("   not cleared: #{inspect({arriving(), ledgers(), busy()}, limit: 40)}")
  end

  # The move made again once what was wrong is put right.
  def rerun(scene, result) do
    if result.moved do
      :already
    else
      try do
        wait(fn -> Enum.all?(names(), &attached?/1) end, "every machine back", 60_000)
        scene = Map.put(scene, :before, snapshot(scene))

        case move(scene) do
          :ok ->
            settled(scene, 300_000) == :done and moved?(scene) and
              Folders.hash(scene.target, git: false) == Folders.hash(scene.folder, git: false) and
              wait(fn -> quiet?(false) end, "nothing left of either try", 60_000)

          other ->
            {:refused, other}
        end
      catch
        thrown -> {:threw, thrown}
      end
    end
  end

  def row(name, expect, fun) do
    IO.puts("\n== #{name}")
    started = System.monotonic_time(:millisecond)

    row =
      try do
        {scene, expect2} =
          case fun.() do
            {scene, extra} -> {scene, Map.merge(expect, extra)}
            scene -> {scene, expect}
          end

        for name <- names(), do: Proxy.set(name, :pass)
        result = check(scene, expect2)
        # What a case looks at besides, before the move is made again.
        also = expect2[:also] == nil or expect2[:also].() == true

        Proxy.zero()

        again =
          if expect2[:no_rerun], do: :skipped, else: rerun(expect2[:rerun_scene] || scene, result)

        # Made again, only what had not arrived is sent.
        again =
          case expect2[:rest] do
            most when is_integer(most) and again == true ->
              sent = Proxy.total(scene.from, :up)
              IO.puts("   made again: #{mb(sent)} sent, at most #{mb(most)} looked for")
              sent < most

            _ ->
              again
          end

        want =
          case expect2[:moves] do
            true -> result.moved
            false -> not result.moved
            :either -> true
          end

        %{
          name: name,
          want: want,
          a: result.a,
          b: result.b and also,
          c: result.c,
          d: result.d,
          e: result.e,
          f: again,
          moved: result.moved,
          said: result.said
        }
      catch
        _kind, thrown ->
          for name <- names(), do: Proxy.set(name, :pass)
          if System.get_env("CHAOS_DEBUG"), do: debug()
          %{name: name, error: inspect(thrown, limit: 8, printable_limit: 200)}
      end

    clear()
    ms = System.monotonic_time(:millisecond) - started
    row = Map.put(row, :ms, ms)
    IO.puts(line(row))
    :ets.insert(:chaos_rows, {System.unique_integer([:monotonic]), row})
    row
  end

  def debug do
    for agent <- m(@agents, :list), is_map(agent) do
      id = Map.get(agent, :id) || get_in(agent, [:agent, Access.key(:id)])
      view = view(id)

      IO.inspect(
        {id, view[:status], view[:move],
         for(
           item <- Enum.take(view.items, -6),
           do:
             {item.kind, item[:text] && String.slice(to_string(item[:text]), 0, 300),
              item[:detail]}
         )},
        limit: 60,
        printable_limit: 600
      )
    end
  catch
    kind, what -> IO.inspect({kind, what}, limit: 20)
  end

  def mb(bytes), do: "#{Float.round(bytes / 1_000_000, 1)} MB"

  defp mark(true), do: "ok"
  defp mark(:already), do: "-"
  defp mark(:skipped), do: "-"
  defp mark(_), do: "FAIL"

  def line(%{error: error} = row), do: "| #{row.name} | ERROR | | | | | | | #{error} |"

  def line(row) do
    cells = Enum.map([row.a, row.b, row.c, row.d, row.e, row.f], &mark/1)

    "| #{row.name} | #{if row.moved, do: "moved", else: "stayed"}#{if row.want, do: "", else: " (UNEXPECTED)"} | " <>
      Enum.join(cells, " | ") <> " | #{row.said |> to_string() |> String.slice(0, 110)} |"
  end

  def table do
    rows = :chaos_rows |> :ets.tab2list() |> Enum.sort() |> Enum.map(&elem(&1, 1))

    IO.puts("""

    | case | result | a source same | b target whole or nothing | c startable on one | d nothing left | e steps true | f rerun | what it said |
    |---|---|---|---|---|---|---|---|---|
    #{Enum.map_join(rows, "\n", &line/1)}
    """)

    bad =
      Enum.count(rows, fn row ->
        row[:error] != nil or not row.want or
          Enum.any?([row.a, row.b, row.c, row.d, row.e, row.f], &(mark(&1) == "FAIL"))
      end)

    IO.puts("#{length(rows)} cases, #{bad} with a failed check.")
    bad
  end
end

defmodule Chaos.Across do
  @moduledoc """
  What a machine's link carries besides moves, through this server: an
  agent's turn, a terminal, a dev server's port and the machine's screen, all
  open at once, and a terminal that goes on after the link was cut. For
  machines and servers that are updated at different times.

  This script is the viewer: the server's own processes are asked from here,
  as a page's process would.
  """
  import Chaos.World
  import Chaos, only: [talk: 2, agent: 1]
  alias Chaos.Proxy

  @hello "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n"
  @banner "RFB 003.889\n"
  @bytes 3_000_000

  @doc "A listener on loopback that sends back what it is sent; its port."
  def echo do
    {:ok, listener} =
      :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, reuseaddr: true])

    {:ok, port} = :inet.port(listener)
    pid = spawn(fn -> receive(do: (:go -> accept(listener))) end)
    :ok = :gen_tcp.controlling_process(listener, pid)
    send(pid, :go)
    port
  end

  defp accept(listener) do
    {:ok, socket} = :gen_tcp.accept(listener)
    pid = spawn(fn -> receive(do: (:go -> greet(socket))) end)
    :ok = :gen_tcp.controlling_process(socket, pid)
    send(pid, :go)
    accept(listener)
  end

  # Screen Sharing speaks first; a dev server is asked first.
  defp greet(socket) do
    case :gen_tcp.recv(socket, 0, 1_000) do
      {:ok, "GET " <> _} -> :gen_tcp.send(socket, @hello)
      {:error, :timeout} -> :gen_tcp.send(socket, @banner)
      _ -> :ok
    end

    back(socket)
  end

  defp back(socket) do
    with {:ok, bytes} <- :gen_tcp.recv(socket, 0), :ok <- :gen_tcp.send(socket, bytes) do
      back(socket)
    else
      _ -> :gen_tcp.close(socket)
    end
  end

  @doc "All of it with machine `name`, for the agent of `scene` there. Throws what did not work."
  def all(name, scene) do
    id = machine(name).id
    talk(scene, "over this pair")

    peer = m(Loopyard.RunnerLink, :peer, [m(Loopyard.Machines, :runner, [id])])
    {:ok, %{revision: revision}} = m(Tether, :info, [peer])

    shell = open(Loopyard.Terminals, {:open, id, :command_line, %{rows: 24, cols: 80}, self()})
    typed(shell, "echo here-$((6*7))", "here-42")

    :ok = m(Loopyard.Screens, :gate, [id, :command_line])
    screen = open(Loopyard.Screens, {:open, id, :command_line, self()})
    @banner = shown(screen, byte_size(@banner), "the screen's first words")
    visitor = visitor(name, scene)

    # All at once: each its own bytes, whole, and the terminal in between.
    {sent, there} = {:crypto.strong_rand_bytes(@bytes), :crypto.strong_rand_bytes(@bytes)}
    GenServer.cast(screen.pid, {:in, self(), sent})
    spawn(fn -> :gen_tcp.send(visitor, there) end)
    typed(shell, "head -c 2000000 /dev/zero | tr '\\0' x; echo; echo much-$((40+2))", "much-42")
    ^sent = shown(screen, @bytes, "the screen's bytes")
    {:ok, ^there} = :gen_tcp.recv(visitor, @bytes, 60_000)
    talk(scene, "beside all that")

    GenServer.cast(shell.pid, {:resize, self(), 31, 101})
    typed(shell, "sleep 1; stty size", "31 101")

    # A cut link: the terminal is the same shell after it.
    typed(shell, "kept=same", "kept")
    Proxy.set(name, :down)
    wait(fn -> not attached?(name) end, "#{name} away", 60_000)
    Proxy.set(name, :pass)
    wait(fn -> attached?(name) end, "#{name} back", 60_000)
    typed(shell, "echo $kept-$((1+1))", "same-2")
    talk(scene, "after the cut")

    :gen_tcp.close(visitor)
    again = visitor(name, scene)
    :ok = :gen_tcp.send(again, "still here")
    {:ok, "still here"} = :gen_tcp.recv(again, 10, 20_000)
    :gen_tcp.close(again)

    GenServer.cast(shell.pid, {:in, self(), "exit\n"})
    exited(shell)
    IO.puts("   #{name}: turns, terminal, port, screen; Tether revision #{revision}")
    :ok
  end

  defp open(server, request) do
    {:ok, id, pid} = GenServer.call({server, node_m()}, request, 20_000)
    as = if server == Loopyard.Screens, do: :screen, else: :terminal

    receive do
      {^as, ^id, :opened} -> %{as: as, id: id, pid: pid}
      {^as, ^id, other} -> throw({as, other})
    after
      20_000 -> throw({:never, "#{as} opened"})
    end
  end

  defp typed(shell, line, wanted) do
    GenServer.cast(shell.pid, {:in, self(), line <> "\n"})
    until(shell, wanted, "")
  end

  defp until(%{id: id} = shell, wanted, tail) do
    receive do
      {:terminal, ^id, {:out, bytes}} ->
        GenServer.cast(shell.pid, {:taken, self(), byte_size(bytes)})
        tail = tail <> bytes

        if String.contains?(tail, wanted),
          do: :ok,
          else:
            until(shell, wanted, binary_part(tail, byte_size(tail), -min(byte_size(tail), 200)))

      {:terminal, ^id, {ended, why}} when ended in [:ended, :exited] ->
        throw({:terminal, ended, why})
    after
      60_000 -> throw({:never, "the terminal said #{wanted}", tail})
    end
  end

  defp exited(%{id: id} = shell) do
    receive do
      {:terminal, ^id, {:exited, 0}} -> :ok
      {:terminal, ^id, {:out, _}} -> exited(shell)
    after
      20_000 -> throw({:never, "the shell exited"})
    end
  end

  defp shown(%{id: id} = screen, n, what, got \\ "") do
    if byte_size(got) >= n do
      got
    else
      receive do
        {:screen, ^id, {:data, bytes}} ->
          GenServer.cast(screen.pid, {:taken, self(), byte_size(bytes)})
          shown(screen, n, what, got <> bytes)

        {:screen, ^id, other} ->
          throw({:screen, other, what})
      after
        60_000 -> throw({:never, what, byte_size(got)})
      end
    end
  end

  # A visitor's connection to the port its agent opened, through the door.
  defp visitor(name, scene) do
    port = :persistent_term.get(:chaos_echo)
    proc = m(Loopyard.Agents, :proc_id, [agent(scene.id)])
    {:ok, _} = r(name, LoopyardRunner.Ports, :open, [proc, port, "web"])
    mine = &(&1.port == port and &1.agent_id == scene.id)

    %{listen: listen} =
      wait(fn -> Enum.find(m(Loopyard.Ports, :list), mine) end, "the port listed")

    head =
      String.replace(
        m(Loopyard.Ports.Door, :probe_request),
        "\r\n\r\n",
        "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\n" <>
          "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"
      )

    {:ok, socket} = :gen_tcp.connect({127, 0, 0, 1}, listen, [:binary, active: false], 5_000)
    :ok = :gen_tcp.send(socket, head)
    {:ok, "HTTP/1.1 101" <> _} = :gen_tcp.recv(socket, 0, 20_000)
    socket
  end
end

defmodule Chaos.Cases do
  import Chaos
  import Chaos.World
  alias Chaos.{Folders, Proxy}

  @agents Loopyard.Agents
  # Slow enough that a step can be caught, fast enough to finish.
  @slow {:slow, 400_000}
  @mid 40_000_000

  defp n, do: System.unique_integer([:positive])

  # A move under way and slowed, caught while it is sending.
  defp sending(kind \\ :plain, opts \\ []) do
    {rate, opts} = Keyword.pop(opts, :rate, @slow)
    {upto, opts} = Keyword.pop(opts, :upto, 300_000)
    scene = scene("c#{n()}", kind, Keyword.merge([bytes: @mid], opts))
    Proxy.zero()
    Proxy.set(scene.from, rate)
    :ok = move(scene)
    at(scene, "send")
    wait(fn -> Proxy.passed(scene.from) > upto end, "bytes on their way", 60_000)
    scene
  end

  # 40 MB in 400 files, half of it random: about 20 MB as it is packed.
  @halfway [files: 400, rate: {:slow, 4_000_000}, upto: 12_000_000]
  @packed 20_500_000

  # How long a move waits, for one case (ten minutes otherwise).
  defp waits(ms, fun) do
    m(Application, :put_env, [:loopyard, :move_wait_ms, ms])

    try do
      fun.()
    after
      m(Application, :delete_env, [:loopyard, :move_wait_ms])
    end
  end

  defp waiting?(scene) do
    match?(%{move: %{steps: _}}, view(scene.id)) and
      Enum.any?(view(scene.id).move.steps, &(to_string(&1.detail) =~ "Waiting for "))
  end

  defp waiting(scene),
    do: wait(fn -> waiting?(scene) end, "it saying that it waits", 60_000)

  # What passed on each leg, against the whole pack: what arrived before
  # the fault may not pass again, but for what was on its way. A stream's
  # window (16 MB) is more than all that was left then (8.5 MB of it), so
  # that, and a little.
  defp only_rest(scene, extra \\ 9_500_000) do
    up = Proxy.total(scene.from, :up)
    down = Proxy.total(scene.to, :down)
    IO.puts("   the pack is #{mb(@packed)}; passed: #{mb(up)} up, #{mb(down)} down")
    {more_up, more_down} = if is_tuple(extra), do: extra, else: {extra, extra}
    true = up < @packed + more_up and down < @packed + more_down
    scene
  end

  defp resent(side) do
    scene = sending(:plain, @halfway)
    Proxy.set(side, :down)
    waiting(scene)
    # Said on its page, calmly, with Cancel.
    %{outcome: :going, cancel: true} = view(scene.id).move
    Process.sleep(5_000)
    Proxy.set(side, :pass)
    :done = settled(scene, 300_000)
    only_rest(scene)
  end

  defp cut_often do
    scene = sending(:plain, files: 400, rate: {:slow, 4_000_000}, upto: 1_500_000)

    for {side, n} <- Enum.with_index(["one", "two", "one", "two", "one", "two"]) do
      if n > 0 do
        Proxy.set("one", {:slow, 4_000_000})
        wait(fn -> Proxy.passed("one") > 2_000_000 end, "some more on its way", 60_000)
      end

      Proxy.set(side, :down)
      Process.sleep(1_500)
      Proxy.set(side, :pass)
    end

    :done = settled(scene, 300_000)
    # Nothing that arrived goes to the new machine again. From the old one
    # up to a window more for each cut: what this server held then was not
    # there yet.
    only_rest(scene, {6 * 16_777_216, 6 * 1_500_000})
  end

  defp too_long(side, opts \\ []) do
    scene =
      waits(10_000, fn ->
        scene = sending(:plain, @halfway ++ opts)
        Proxy.set(side, :down)
        {:failed, line} = settled(scene, 120_000)
        true = line =~ "The link to #{side} ended"
        true = line =~ "It was waited for 10 seconds."
        true = line =~ "it is still on one, as it was"
        true = line =~ "What had arrived is kept on two for a day"
        scene
      end)

    Proxy.set(side, :pass)
    wait(fn -> attached?(side) end, "#{side} back", 60_000)
    # It was at work: it is started where it was, once its machine is there.
    if opts[:state] == :working,
      do: wait(fn -> view(scene.id).status.phase in [:ready, :working] end, "it up", 60_000)

    {scene, %{rest: 12_000_000}}
  end

  # One file, larger than what is sent again whole.
  defp large_file do
    scene = scene("c#{n()}", :plain, bytes: 200_000)
    File.write!(Path.join(scene.folder, "big.bin"), :crypto.strong_rand_bytes(100_000_000))
    scene = Map.put(scene, :before, snapshot(scene))
    Proxy.zero()
    Proxy.set("one", {:slow, 20_000_000})
    :ok = move(scene)
    wait(fn -> Proxy.passed("one") > 80_000_000 end, "most of it on its way", 60_000)
    Proxy.set("two", :down)
    waiting(scene)
    Proxy.set("two", :pass)
    at_cut = Proxy.total("one", :up)
    started = System.monotonic_time(:millisecond)
    :done = settled(scene, 300_000)
    up = Proxy.total("one", :up)
    ms = System.monotonic_time(:millisecond) - started
    IO.puts("   100 MB; #{mb(at_cut)} up at the cut, #{mb(up)} in all, #{div(ms, 1000)} s after")
    true = up < 110_000_000
    scene
  end

  defp cancel_waiting(side) do
    scene = sending(:plain, @halfway)
    Proxy.set(side, :down)
    waiting(scene)
    :ok = m(@agents, :move_cancel, [scene.id])
    {:failed, line} = settled(scene)
    true = line =~ "was cancelled"
    Proxy.set(side, :pass)
    wait(fn -> attached?(side) end, "#{side} back", 60_000)
    scene
  end

  defp pulled(side, ms) do
    Proxy.set(side, :down)
    Process.sleep(ms)
    Proxy.set(side, :pass)
  end

  defp killed(side) do
    kill(side)
    start_runner(side)
    wait(fn -> attached?(side) end, "#{side} back", 120_000)
  end

  # So many files that looking at them once more before they are put in
  # place takes a while: `fault` comes in the middle of that.
  defp placing(fault) do
    scene = scene("c#{n()}", :plain, bytes: 30_000_000, files: 30_000, state: :never)
    :ok = move(scene)
    wait(fn -> step(scene.id, "place") == :live end, "it being put in place", 200_000)
    fault.()
    settled(scene, 300_000)
    scene
  end

  # Cut half-way, `fun` while it waits, and back.
  defp between(fun, opts \\ []) do
    scene = sending(:plain, @halfway ++ opts)
    Proxy.set("two", :down)
    waiting(scene)
    wait(fn -> busy_there("two") == 0 end, "the new machine done writing", 30_000)
    fun.(scene)
    Proxy.set("two", :pass)
    settled(scene, 300_000)
    # The person's own changes are what the source is now.
    Map.merge(scene, %{before: snapshot(scene), before_trees: trees(scene)})
  end

  defp busy_there(name), do: r(name, LoopyardRunner.Pack, :under_way)

  defp source_changes_between do
    between(fn scene ->
      # The first of them had arrived, the last had not.
      [first | _] = files = Path.wildcard(Path.join(scene.folder, "lib/deep/er/d*/*.bin"))
      File.write!(first, "changed since it was sent\n")
      File.write!(List.last(files), "changed before it was sent\n")
      File.rm!(Enum.at(files, 1))
      File.rm!(Enum.at(files, -2))
      File.write!(Path.join(scene.folder, "added.txt"), "new\n")
    end)
  end

  defp arriving_changes_between do
    scene =
      between(fn _scene ->
        [temp] = arriving()
        files = Path.wildcard(Path.join(temp, "lib/deep/er/d*/*.bin"))
        true = length(files) > 100
        [one, two, three, four | _] = files
        %{size: size, mtime: at} = File.stat!(one)
        # The same size and time, other bytes: only its hash tells.
        File.write!(one, :binary.copy("z", size))
        File.touch!(one, at)
        File.write!(two, "short")
        File.rm!(three)
        File.rm!(four)
        File.ln_s!("/etc/hosts", four)
        File.write!(Path.join(temp, "not-ours.txt"), "someone's\n")
      end)

    only_rest(scene)
  end

  defp disk_full_between do
    mount = small_disk()
    scene = scene("d#{n()}", :plain, bytes: @mid, files: 400)
    scene = %{scene | target: Path.join(mount, scene.name)}
    Proxy.set("one", {:slow, 4_000_000})
    :ok = move(scene)
    wait(fn -> Proxy.passed("one") > 8_000_000 end, "bytes on their way", 60_000)
    Proxy.set("two", :down)
    waiting(scene)
    fill(mount, 2)
    Proxy.set("two", :pass)
    {:failed, line} = settled(scene, 120_000)
    true = line =~ "disk"
    true = arriving() == [] or wait(fn -> arriving() == [] end, "all of it cleared", 20_000)
    File.rm(Path.join(mount, "filler"))
    {scene, %{}}
  end

  # All but `left` MB of what is free there now.
  defp fill(mount, left) do
    {out, 0} = System.cmd("df", ["-m", mount])
    free = out |> String.split("\n") |> Enum.at(1) |> String.split() |> Enum.at(3)

    System.cmd(
      "dd",
      [
        "if=/dev/zero",
        "of=#{Path.join(mount, "filler")}",
        "bs=1m",
        "count=#{max(String.to_integer(free) - left, 1)}"
      ],
      stderr_to_stdout: true
    )
  end

  defp runner_gone do
    scene =
      waits(10_000, fn ->
        scene = sending(:plain, @halfway)
        kill("two")
        {:failed, _} = settled(scene, 120_000)
        scene
      end)

    start_runner("two")
    wait(fn -> attached?("two") end, "two back", 120_000)
    {scene, %{rest: 12_000_000}}
  end

  # The machine went off: its runner and its agents' keepers, and what the
  # disk had not written yet of the last file (its size is there, its
  # bytes are not), and of one before it.
  defp rebooted do
    scene = sending(:plain, @halfway)
    kill("two")

    for {pid, command} <- ours(),
        String.contains?(command, dir("two")),
        do: System.cmd("kill", ["-KILL", "#{pid}"], stderr_to_stdout: true)

    [temp] = arriving()

    newest =
      Path.wildcard(Path.join(temp, "lib/deep/er/d*/*.bin"))
      |> Enum.sort_by(&File.stat!(&1, time: :posix).ctime, :desc)

    [last, before | _] = newest
    File.write!(last, binary_part(File.read!(last) <> <<0>>, 0, div(File.stat!(last).size, 2)))
    %{size: size, mtime: at} = File.stat!(before)
    File.write!(before, :binary.copy(<<0>>, size))
    File.touch!(before, at)

    start_runner("two")
    wait(fn -> attached?("two") end, "two back", 120_000)
    Proxy.set("one", :pass)
    :done = settled(scene, 300_000)
    only_rest(scene)
  end

  def all do
    [
      # ---- the plain moves, idle first
      {"idle, plain folder", %{moves: true}, fn -> go(scene("p#{n()}", :plain)) end},
      {"idle, repository with uncommitted and ignored work", %{moves: true},
       fn -> go(scene("r#{n()}", :repo)) end},
      {"idle, worktree in an org folder", %{moves: true},
       fn -> go(scene("w#{n()}", :worktree)) end},
      {"never started", %{moves: true}, fn -> go(scene("n#{n()}", :plain, state: :never)) end},
      {"mid-turn: finishes up, stops, moves, starts there", %{moves: true},
       fn -> go(scene("t#{n()}", :repo, state: :working)) end},

      # ---- a machine that has not had its update
      {"a machine whose runner is from before moves (built from the commit before): not offered, and says why",
       %{moves: false, refused: true}, &older_machine/0},

      # ---- 1. the link, on each side: the move waits and goes on
      {"old machine's link cut half-way, back after 5 s: only the rest is sent", %{moves: true},
       fn -> resent("one") end},
      {"new machine's link cut half-way, back after 5 s: only the rest is sent", %{moves: true},
       fn -> resent("two") end},
      {"both links cut six times, one after the other", %{moves: true}, &cut_often/0},
      {"old machine's link stalls (nothing passes), back after 2 min", %{moves: true},
       fn -> cut("one", :stall, 120_000) end},
      {"new machine's link stalls (nothing passes), back after 2 min", %{moves: true},
       fn -> cut("two", :stall, 120_000) end},
      {"new machine's link cut for longer than a move waits; made again, only the rest is sent",
       %{moves: false, kept: true}, fn -> too_long("two") end},
      {"old machine's link cut for longer than a move waits, its agent at work; made again, only the rest is sent",
       %{moves: false, kept: true}, fn -> too_long("one", state: :working) end},
      {"a large file cut at 80 %: it goes on inside it", %{moves: true}, &large_file/0},
      {"Cancel while the new machine is waited for", %{moves: false},
       fn -> cancel_waiting("two") end},
      {"Cancel while the old machine is waited for", %{moves: false},
       fn -> cancel_waiting("one") end},
      {"new machine's link cut as it is put in place, back after 3 s", %{moves: true},
       fn -> placing(fn -> pulled("two", 3_000) end) end},

      # ---- 1b. what lies there, and what is sent, changes while it waits
      {"files changed, added and removed on the old machine between the cut and going on",
       %{moves: true}, &source_changes_between/0},
      {"files changed, added and removed in the arriving folder between the cut and going on",
       %{moves: true}, &arriving_changes_between/0},
      {"new machine's disk fills between the cut and going on", %{moves: false},
       &disk_full_between/0},

      # ---- 2. the mothership
      {"mothership stopped while sending, started again: it goes on", %{moves: true},
       fn -> mothership(fn -> m(:init, :stop, []) end) end},
      {"mothership killed (-9) while sending, its agent at work, started again: it goes on",
       %{moves: true}, fn -> mothership(fn -> kill("m") end, state: :working) end},

      # ---- 3. a runner killed
      {"old machine's runner killed (-9) while packing and sending, back at once", %{moves: true},
       fn -> runner_killed("one") end},
      {"new machine's runner killed (-9) while unpacking, back at once", %{moves: true},
       fn -> runner_killed("two") end},
      {"new machine's runner killed (-9) as it puts it in place, back at once", %{moves: true},
       fn -> placing(fn -> killed("two") end) end},
      {"new machine's runner killed and not back while a move waits", %{moves: false, kept: true},
       &runner_gone/0},
      {"new machine restarts (runner and keepers gone), the last file half written",
       %{moves: true}, &rebooted/0},

      # ---- 4. what arrives is not what was sent
      {"a byte changed on the way", %{moves: true}, fn -> damaged({:corrupt, 600_000}) end},
      {"the stream cut short", %{moves: true}, fn -> damaged({:cut, 600_000}) end},

      # ---- 5. the new machine's disk
      {"new machine's disk fills during the move", %{moves: false}, &disk_full/0},
      {"it would not fit: refused before anything is sent", %{moves: false, refused: true},
       &too_big/0},

      # ---- 6. the place it is going changes
      {"the path there is taken while it is sending",
       %{moves: false, target_kept: true, kept: true}, &path_appears/0},
      {"the folder it is going into is removed while it is sending", %{moves: false},
       &parent_removed/0},

      # ---- 7. the source changes
      {"a file changes while it is being packed", %{moves: false}, &source_changes/0},
      {"a file changes after it was listed, before it is sent",
       %{moves: false, kept: true, rest: 6_000_000}, &source_changes_after/0},

      # ---- 8. the person
      {"Cancel while it finishes up", %{moves: false}, fn -> cancel_at("finish") end},
      {"Cancel while it is sending", %{moves: false}, fn -> cancel_at("send") end},
      {"Cancel of 100,000 files nearly there, and the same move at once again", %{moves: true},
       &cancel_large/0},
      {"Cancel of 100,000 files, the new machine's runner killed as it takes them away",
       %{moves: false}, &cancel_killed/0},
      {"Move pressed twice, from two windows", %{moves: true}, &twice/0},
      {"the page reloaded throughout: the steps never go back", %{moves: true}, &reloads/0},

      # ---- 9. more than one
      {"two agents in one folder: one moves, the other stays and still works", %{moves: true},
       &shared/0},
      {"the same agent asked to move twice at once", %{moves: true}, &both/0},
      {"a batch of four idle agents: the second fails, the others move", %{moves: true},
       &batch/0},
      {"an archived agent and one never started, as a batch: both move, nothing is started",
       %{moves: true, no_steps: true, said: "moved (archived: no steps of its own)"},
       &archived/0},

      # ---- 10. a machine removed
      {"new machine removed from Loopyard while sending", %{moves: false, no_rerun: true},
       &target_removed/0},

      # ---- 12. the session record: part of the move like the rest
      {"the session record cannot be put in place there, the folder having arrived",
       %{moves: false, kept: true}, &record_blocked/0},
      {"the session record is gone from the old machine when it is packed",
       %{moves: false, no_rerun: true, kept: true}, &record_gone/0},
      {"link cut while the session record is sent: the folder, already there, is not sent again",
       %{moves: true}, &record_cut/0},

      # ---- 13. a worktree whose repository is on the new machine too
      {"idle, worktree whose repository is there: it joins it, the index byte for byte",
       %{moves: true}, &joins/0},
      {"joining worktree: its branch is checked out there while it is sent",
       %{moves: false, kept: true}, &join_branch_taken/0},
      {"joining worktree: link cut while it is sent, back after 3 s", %{moves: true},
       &join_cut/0},
      {"joining worktree: the repository there is taken away while it is sent",
       %{moves: false, kept: true}, &join_repo_gone/0},
      {"two worktrees of a repository that is not there: the second joins the first",
       %{moves: true}, &join_second/0},

      # ---- how fast (this computer to itself, through the proxy)
      {"200 MB in 20,000 small files", %{moves: true},
       fn ->
         timed(scene("many#{n()}", :plain, bytes: 200_000_000, files: 20_000, state: :never))
       end},
      {"300 MB in 3 large files", %{moves: true},
       fn -> timed(scene("large#{n()}", :plain, bytes: 300_000_000, files: 3, state: :never)) end},

      # ---- 11. slow
      {"100 KB/s the whole way, another agent answering meanwhile", %{moves: true}, &slow/0},

      # ---- 14. a machine, or the server, that is behind. From before packs
      # were listed the two do not pack alike, and say so before anything is
      # stopped. From since then they do, and the agent moves; what cannot be
      # checked on the one behind then stays there.
      {"from a runner from before packs were listed: not offered, and says why",
       %{moves: false, refused: true}, fn -> unlisted_refused(on: "unlisted", to: "two") end},
      {"to a runner from before packs were listed: not offered, and says why",
       %{moves: false, refused: true}, fn -> unlisted_refused(on: "one", to: "unlisted") end},
      {"from a runner that packs alike but is behind: it moves, and what it left stays",
       %{moves: true}, &from_behind/0},
      {"to a runner that packs alike but is behind: it moves, and what it left stays",
       %{moves: true}, &to_behind/0},
      {"a server from before packs were listed, runners on this: not offered; after its update it goes",
       %{moves: false, refused: true}, &unlisted_server_refuses/0},
      {"this server stopped mid-move, one from before packs were listed started in its place: put back",
       %{moves: false}, &server_put_back/0},

      # ---- the rest of what a link carries, while the two are updated apart
      {"besides moves, a server and a runner both on this code: turns, terminal, port, screen",
       %{moves: false, refused: true, no_rerun: true, said: "all of it worked"},
       fn -> across("one") end},
      {"besides moves, a runner from before packs were listed with this server: turns, terminal, port, screen",
       %{moves: false, refused: true, no_rerun: true, said: "all of it worked"},
       fn -> unlisted() && across("unlisted") end},
      {"besides moves, this runner with a server from before packs were listed: turns, terminal, port, screen",
       %{moves: false, refused: true, no_rerun: true, said: "all of it worked"},
       fn -> unlisted_server(fn -> across("one") end) end},

      # ---- 15. what a move leaves on the old machine
      {"Remove it now: the old folder goes, the new one is as it was", %{moves: true},
       fn -> left_behind(fn _scene, _id -> :ok end) end},
      {"Remove it now, the old machine's link cut meanwhile: it goes once it is back",
       %{moves: true},
       fn -> left_behind(fn _scene, _id -> pulled("one", 3_000) end, away: true) end},
      {"a file changed there since: it is not removed", %{moves: true}, &left_changed/0},
      {"moved back, a repository with work in it: nothing that is there is sent", %{moves: true},
       fn -> back(:repo) end},
      {"moved back, a worktree: nothing that is there is sent", %{moves: true},
       fn -> back(:worktree) end},
      {"moved back, cancelled on the way: both folders are as they were",
       %{moves: false, target_kept: true}, &back_cancelled/0},

      # ---- last, since the old machine does not come back
      {"old machine removed from Loopyard after the move", %{moves: true, no_rerun: true},
       &source_removed/0}
    ]
  end

  defp older_machine do
    old = older()
    scene = scene("o#{n()}", :plain)
    # It is attached and says what it can do; packing is not among it.
    true = attached?("old")
    true = m(Loopyard.Moves, :offered?, [old.id]) == false
    plan = m(@agents, :move_plan, [scene.id, old.id, %{}], 120_000)
    true = plan["ok"] == false
    true = plan["problem"] =~ "old cannot take it: It needs its update first."
    {:error, _} = m(@agents, :move_machine, [scene.id, plan])
    # The batch says the same for it, and begins nothing.
    batch = m(Loopyard.Moves.Queue, :plan, [[scene.id], old.id, nil], 120_000)
    true = batch["ok"] == false
    # Nothing was asked of it, and nothing is on it.
    true = attached?("old")
    true = Path.wildcard(dir("old/work/*"), match_dot: true) == []
    {scene, %{said: plan["problem"]}}
  end

  defp archived do
    queue = Loopyard.Moves.Queue
    shelved = scene("a#{n()}", :plain)
    never = scene("a#{n()}", :plain, state: :never)
    :ok = m(@agents, :archive, [shelved.id])
    wait(fn -> agent(shelved.id).archived end, "it archived", 20_000)
    shelved = Map.put(shelved, :before, snapshot(shelved))
    under = dir("two/work/shelf#{n()}")
    plan = m(queue, :plan, [[shelved.id, never.id], machine("two").id, under], 300_000)
    if plan["ok"] != true, do: throw({:plan, plan})
    :ok = m(queue, :start, [plan])
    wait(fn -> match?(%{"running" => false}, m(queue, :get)) end, "the batch over", 180_000)
    states = for item <- m(queue, :get)["items"], do: item["state"]
    if states != ["done", "done"], do: throw({:batch, states})
    m(queue, :clear)

    # Both are on the new machine, whole; nothing was started on either.
    for scene <- [shelved, never] do
      true = agent(scene.id).machine_id == machine("two").id
      true = Folders.hash(Path.join(under, scene.name)) == Folders.hash(scene.folder)
    end

    true = agent(shelved.id).archived
    true = m(Registry, :lookup, [Loopyard.Agents.Registry, shelved.id]) == []
    true = view(never.id).status.phase == :idle
    # Brought back, it is an agent again: the checks start it there.
    :ok = m(@agents, :unarchive, [shelved.id])
    {%{shelved | target: Path.join(under, shelved.name)}, %{}}
  end

  defp batch do
    queue = Loopyard.Moves.Queue
    [a, b, c, d] = scenes = for _ <- 1..4, do: scene("q#{n()}", :plain)
    under = dir("two/work/batch#{n()}")
    plan = m(queue, :plan, [Enum.map(scenes, & &1.id), machine("two").id, under], 300_000)
    if plan["ok"] != true, do: throw({:plan, plan})
    # Where the second goes is taken between the summary and its turn.
    File.mkdir_p!(Path.join(under, b.name))
    File.write!(Path.join([under, b.name, "mine"]), "here first")
    :ok = m(queue, :start, [plan])
    wait(fn -> match?(%{"running" => false}, m(queue, :get)) end, "the batch over", 180_000)
    states = for item <- m(queue, :get)["items"], do: item["state"]
    if states != ["done", "failed", "done", "done"], do: throw({:batch, states})
    true = agent(b.id).machine_id == machine("one").id
    true = File.ls!(Path.join(under, b.name)) == ["mine"]

    for scene <- [c, d] do
      true = agent(scene.id).machine_id == machine("two").id
      true = Folders.hash(Path.join(under, scene.name)) == Folders.hash(scene.folder)
      before = List.last(said(scene.id))
      true = session(talk(scene, "after the batch")) == session(before)
    end

    m(queue, :clear)
    {%{a | target: Path.join(under, a.name)}, %{}}
  end

  # ---- what a move leaves on the old machine

  defp left_of(scene) do
    wait(
      fn ->
        Enum.find(
          m(Loopyard.Moves.Sources, :for_agent, [scene.id]),
          &(&1["stage"] in ["kept", "stays"])
        )
      end,
      "what it left there looked at",
      30_000
    )
  end

  # Looked at once the checks that every move gets are made, since they
  # compare the two folders.
  defp left_behind(fault, opts \\ []) do
    scene = go(scene("l#{n()}", :repo))

    also = fn ->
      there = Folders.hash(scene.target)
      %{"id" => id} = left_of(scene)
      if opts[:away], do: Proxy.set("one", :down)
      :ok = m(Loopyard.Moves.Sources, :remove, [id])
      fault.(scene, id)
      wait(fn -> not File.exists?(scene.folder) end, "the old folder gone", 90_000)
      wait(fn -> arriving() == [] and ledgers() == [] end, "nothing left of it", 60_000)
      Folders.hash(scene.target) == there and talk(scene, "still here") != nil
    end

    {scene, %{also: also}}
  end

  defp left_changed do
    scene = go(scene("l#{n()}", :repo))

    also = fn ->
      %{"id" => id} = left_of(scene)
      File.write!(Path.join(scene.folder, "since.txt"), "written after the move\n")
      m(Loopyard.Moves.Sources, :remove, [id])

      stays =
        wait(
          fn ->
            Enum.find(
              m(Loopyard.Moves.Sources, :for_agent, [scene.id]),
              &(&1["stage"] == "stays")
            )
          end,
          "it staying",
          60_000
        )

      IO.puts("   #{m(Loopyard.Moves.Sources, :line, [stays])}")
      stays["why"] == "changed" and File.exists?(Path.join(scene.folder, "since.txt"))
    end

    {scene, %{also: also}}
  end

  # The scene of the way back: from where it was moved to, to where it was.
  defp returning(kind) do
    scene = go(scene("b#{n()}", kind, bytes: 20_000_000, files: 400))
    :done = outcome(scene.id)
    # Its day begins once it has started there.
    talk(scene, "there")
    left_of(scene)
    m(@agents, :move_seen, [scene.id])
    File.write!(Path.join(scene.target, "written-there.txt"), "new since the move\n")

    back = %{
      scene
      | from: scene.to,
        to: scene.from,
        folder: scene.target,
        target: scene.folder,
        watched: [scene.target]
    }

    Proxy.zero()
    back |> Map.put(:before, snapshot(back)) |> Map.put(:before_trees, trees(back))
  end

  defp back(kind) do
    scene = go(returning(kind))
    sent = Proxy.total(scene.from, :up)
    IO.puts("   20 MB there; #{mb(sent)} sent back")
    true = sent < 3_000_000
    scene
  end

  defp back_cancelled do
    scene = returning(:repo)
    # Enough that is new for the cancel to come while it is sent.
    File.write!(Path.join(scene.folder, "new.bin"), :crypto.strong_rand_bytes(30_000_000))
    scene = scene |> Map.put(:before, snapshot(scene)) |> Map.put(:before_trees, trees(scene))
    was = Folders.hash(scene.target)
    Proxy.set(scene.from, {:slow, 4_000_000})
    :ok = move(scene)
    at(scene, "send")
    wait(fn -> Proxy.passed(scene.from) > 4_000_000 end, "bytes on their way", 60_000)
    :ok = m(@agents, :move_cancel, [scene.id])
    {:failed, _} = settled(scene)
    {scene, %{also: fn -> Folders.hash(scene.target) == was end}}
  end

  defp source_removed do
    scene = go(scene("c#{n()}", :plain))
    m(Loopyard.Machines, :remove, [machine("one").id])
    Process.sleep(1_500)
    scene
  end

  defp timed(scene) do
    plan = plan(scene)
    if plan["ok"] != true, do: throw({:plan, plan["problem"] || first_problem(plan)})
    started = System.monotonic_time(:millisecond)
    :ok = m(@agents, :move_machine, [scene.id, plan])
    settled(scene, 900_000)
    ms = max(System.monotonic_time(:millisecond) - started, 1)
    sent = get_in(view(scene.id), [:move, :steps]) |> Enum.find(&(&1.id == "send"))

    IO.puts(
      "   #{div(plan["bytes"], 1_000_000)} MB in #{plan["files"]} files moved in #{Float.round(ms / 1000, 1)} s: " <>
        "#{Float.round(plan["bytes"] / 1_000_000 / (ms / 1000), 1)} MB/s (#{sent && sent.detail})"
    )

    scene
  end

  defp go(scene) do
    :ok = move(scene)
    settled(scene)
    scene
  end

  defp cut(side, how, back, opts \\ []) do
    scene = sending(:plain, opts)
    started = System.monotonic_time(:millisecond)
    Proxy.set(side, how)

    if back != :never do
      Process.sleep(back)
      Proxy.set(side, :pass)
    end

    outcome = settled(scene, 300_000)
    ms = System.monotonic_time(:millisecond) - started

    IO.puts(
      "   #{inspect(outcome, printable_limit: 120)} #{div(ms, 1000)} s after the fault, the link then #{inspect(Proxy.mode(side))}"
    )

    scene
  end

  # ---- a runner from before packs were listed, or a mothership on it

  # Said in the summary, by the batch, and to whoever asks all the same;
  # nothing was asked of either machine and the agent is as it was.
  defp refused(scene, line) do
    plan = plan(scene)
    true = plan["ok"] == false
    true = plan["problem"] =~ line
    {:error, _} = m(@agents, :move_machine, [scene.id, plan])
    batch = m(Loopyard.Moves.Queue, :plan, [[scene.id], machine(scene.to).id, nil], 120_000)
    true = batch["ok"] == false
    true = view(scene.id)[:move] == nil
    plan["problem"]
  end

  defp unlisted_refused(where) do
    unlisted()
    scene = scene("v#{n()}", :worktree, [bytes: 2_000_000] ++ where)
    said = refused(scene, "It needs its update first.")
    {scene, %{said: said, no_rerun: true}}
  end

  # It wrote no list and cannot look, so its copy is never removed, and a
  # move back to that place says whose it is and what is missing.
  defp from_behind do
    listed()
    scene = go(scene("v#{n()}", :plain, on: "listed", to: "two"))

    also = fn ->
      stays = removal_refused(scene, "old")
      m(@agents, :move_seen, [scene.id])

      back =
        plan(%{scene | from: "two", to: "listed", folder: scene.target, target: scene.folder})

      line = Enum.find(back["checks"], %{}, &(&1["ok"] == false))["text"] || ""
      IO.puts("   #{line}")

      stays and back["ok"] == false and line =~ "is this agent's own copy" and
        line =~ "listed needs its update"
    end

    {scene, %{also: also}}
  end

  # The one it went to cannot say that it has what was carried.
  defp to_behind do
    listed()
    scene = go(scene("v#{n()}", :plain, on: "one", to: "listed"))
    {scene, %{also: fn -> removal_refused(scene, "to_old") end}}
  end

  # Asked to be removed at once, it stays, for `why`, as it was.
  defp removal_refused(scene, why) do
    %{"id" => id} = left_of(scene)
    was = Folders.hash(scene.folder)
    m(Loopyard.Moves.Sources, :remove, [id])

    stays =
      wait(
        fn ->
          Enum.find(
            m(Loopyard.Moves.Sources, :for_agent, [scene.id]),
            &(&1["stage"] == "stays" and &1["why"] == why)
          )
        end,
        "it staying",
        60_000
      )

    IO.puts("   #{m(Loopyard.Moves.Sources, :line, [stays])}")
    Process.sleep(3_000)
    Folders.hash(scene.folder) == was
  end

  defp swap(from, stop \\ fn -> m(:init, :stop, []) end) do
    stop.()
    wait(fn -> not alive?("m") end, "the mothership gone", 30_000)
    Process.sleep(1_000)
    if from, do: start_mothership(from), else: start_mothership()
    wait(fn -> Enum.all?(names(), &attached?/1) end, "the machines back", 90_000)
  end

  # The case on a mothership from before packs were listed; checked, and made again,
  # on this one.
  defp unlisted_server(fun) do
    from = unlisted_mothership()
    swap(from)

    try do
      fun.()
    after
      swap(nil)
    end
  end

  # Judged there; made again on this one, which is its update.
  defp unlisted_server_refuses do
    unlisted_server(fn ->
      scene = scene("v#{n()}", :worktree, bytes: 2_000_000)
      {scene, %{said: refused(scene, "It needs its update first.")}}
    end)
  end

  defp across(name) do
    scene = scene("x#{n()}", :plain, on: name, to: if(name == "one", do: "two", else: "one"))
    :ok = Chaos.Across.all(name, scene)
    scene
  end

  defp put_back(scene) do
    wait(fn -> is_map(view(scene.id)) end, "the agent back", 30_000)
    wait(fn -> m(Loopyard.Moves, :kept, [scene.id]) == nil end, "the move put back", 60_000)
    scene
  end

  defp server_put_back do
    from = unlisted_mothership()
    scene = sending()
    swap(from)
    put_back(scene)
    swap(nil)
    scene
  end

  defp mothership(stop, opts \\ []) do
    scene = sending(:plain, @halfway ++ opts)
    stop.()
    wait(fn -> not alive?("m") end, "the mothership gone", 30_000)
    Process.sleep(1_000)
    Proxy.set("one", :pass)
    start_mothership()
    wait(fn -> is_map(view(scene.id)) end, "the agent back", 30_000)
    :done = settled(scene, 300_000)
    # It was at work, and is again, on the new machine.
    if opts[:state] == :working,
      do: wait(fn -> view(scene.id).status.phase in [:ready, :working] end, "it up", 60_000)

    only_rest(scene)
  end

  defp runner_killed(side) do
    scene = sending(:plain, @halfway)
    kill(side)
    waiting(scene)
    start_runner(side)
    wait(fn -> attached?(side) end, "#{side} back", 120_000)
    Proxy.set("one", :pass)
    :done = settled(scene, 300_000)
    only_rest(scene)
  end

  defp damaged(how) do
    scene = scene("c#{n()}", :plain, bytes: @mid)
    Proxy.set("one", how)
    :ok = move(scene)
    settled(scene, 200_000)
    scene
  end

  # A small disk of its own, mounted inside what the new machine allows.
  defp small_disk do
    image = dir("small.dmg")
    mount = dir("two/work/small")

    unless File.exists?(Path.join(mount, ".mounted")) do
      File.mkdir_p!(mount)

      {_, 0} =
        System.cmd(
          "hdiutil",
          ["create", "-size", "160m", "-fs", "APFS", "-volname", "lysmall", image],
          stderr_to_stdout: true
        )

      {_, 0} =
        System.cmd("hdiutil", ["attach", image, "-mountpoint", mount, "-nobrowse"],
          stderr_to_stdout: true
        )

      File.write!(Path.join(mount, ".mounted"), "")
      :persistent_term.put(:chaos_disk, mount)
    end

    File.rm(Path.join(mount, "filler"))
    mount
  end

  defp disk_full do
    mount = small_disk()
    scene = scene("d#{n()}", :plain, bytes: 12_000_000)
    scene = %{scene | target: Path.join(mount, scene.name)}
    plan = plan(scene)
    if plan["ok"] != true, do: throw({:plan, first_problem(plan)})
    # Room when it was looked at, none by the time it arrives.
    megabytes = max(div(plan["free"], 1_048_576) - 3, 1)

    System.cmd(
      "dd",
      ["if=/dev/zero", "of=#{Path.join(mount, "filler")}", "bs=1m", "count=#{megabytes}"],
      stderr_to_stdout: true
    )

    :ok = m(@agents, :move_machine, [scene.id, plan])
    settled(scene, 120_000)
    File.rm(Path.join(mount, "filler"))
    {scene, %{}}
  end

  defp too_big do
    mount = small_disk()
    scene = scene("b#{n()}", :plain, bytes: 150_000_000, files: 8, state: :never)
    scene = %{scene | target: Path.join(mount, scene.name)}
    plan = plan(scene)
    if plan["ok"] != false, do: throw({:plan, :fits})
    {:error, _} = m(@agents, :move_machine, [scene.id, plan])
    fits = %{scene | target: dir("two/work/#{scene.name}")}
    {scene, %{said: first_problem(plan), rerun_scene: fits}}
  end

  # Where a machine's stand-in for Claude Code keeps the sessions of a folder.
  defp records(name, folder),
    do: dir([name, "home/.claude/projects", String.replace(folder, ~r/[^A-Za-z0-9]/, "-")])

  defp record_blocked do
    scene = scene("s#{n()}", :plain)
    there = records(scene.to, scene.target)
    File.mkdir_p!(Path.dirname(there))
    # Something that is no folder sits where the record's folder goes.
    File.write!(there, "in the way\n")
    :ok = move(scene)
    settled(scene)
    true = File.read!(there) == "in the way\n"
    File.rm!(there)
    scene
  end

  defp record_gone do
    scene = scene("s#{n()}", :plain, bytes: @mid)
    kept = records(scene.from, scene.folder)
    [record] = Path.wildcard(Path.join(kept, "*.jsonl"))
    plan = plan(scene)
    true = plan["ok"]
    Proxy.set("one", @slow)
    :ok = m(@agents, :move_machine, [scene.id, plan])
    at(scene, "send")
    # Taken away while the folder is on its way: the record is the last part.
    File.rename!(record, record <> ".away")
    Proxy.set("one", :pass)
    settled(scene)
    # Put back for the check that it still answers where it stayed.
    File.rename!(record <> ".away", record)
    scene
  end

  defp record_cut do
    scene = scene("s#{n()}", :plain)
    kept = records(scene.from, scene.folder)
    [record] = Path.wildcard(Path.join(kept, "*.jsonl"))
    # A long session: random text does not pack small.
    line = fn ->
      ~s|{"type":"note","text":"#{Base.encode64(:crypto.strong_rand_bytes(60_000))}"}\n|
    end

    File.write!(record, Enum.map(1..300, fn _ -> line.() end), [:append])
    scene = Map.put(scene, :before, snapshot(scene))
    Proxy.set("one", @slow)
    :ok = move(scene)

    wait(
      fn ->
        # The first part, the folder, is there and being checked.
        Enum.any?(view(scene.id).move.steps, &(&1.id == "check" and &1.state == :live)) and
          Proxy.passed("one") > 1_500_000
      end,
      "the record on its way",
      120_000
    )

    # The folder is there, written and checked, and waits for the record.
    [folder] = Enum.filter(arriving(), &(Path.dirname(&1) == Path.dirname(scene.target)))
    written = fn -> File.stat!(Path.join(folder, "run.sh"), time: :posix) |> Map.get(:inode) end
    was = written.()
    Proxy.set("one", :down)
    waiting(scene)
    # The very file that lay there is still the one.
    true = written.() == was
    Proxy.set("one", :pass)
    :done = settled(scene, 300_000)
    true = File.stat!(Path.join(scene.target, "run.sh")).inode == was
    scene
  end

  # ---- a worktree joining the repository on the new machine

  defp registered(repo) do
    case File.ls(Path.join(repo, ".git/worktrees")) do
      {:ok, names} -> names
      _ -> []
    end
  end

  # Nothing of the worktree is known to the repository there.
  defp unjoined(scene, refs),
    do: registered(scene.there) == [] and Folders.git(scene.there, ["for-each-ref"]) == refs

  defp joins do
    scene = scene("j#{n()}", :joining)
    index = File.read!(Path.join(scene.watched |> hd(), ".git/worktrees/app-feature/index"))
    there = Folders.hash(scene.there, git: false)
    plan = plan(scene)
    true = Enum.any?(plan["checks"], &(&1["text"] =~ "the 1 commit that is not there yet"))
    :ok = m(@agents, :move_machine, [scene.id, plan])
    settled(scene)
    admin = Path.join(scene.there, ".git/worktrees/app-feature")
    # A worktree of the repository there, by one line; the index as it was sent.
    true = File.read!(Path.join(scene.target, ".git")) == "gitdir: #{admin}\n"
    true = File.read!(Path.join(admin, "index")) == index
    true = Folders.git(scene.there, ["worktree", "list"]) =~ scene.target
    # The repository's own checkout there is as it was.
    true = Folders.hash(scene.there, git: false) == there
    scene
  end

  defp join_sending do
    scene = scene("j#{n()}", :joining, bytes: @mid)
    refs = Folders.git(scene.there, ["for-each-ref"])
    Proxy.set("one", @slow)
    :ok = move(scene)
    at(scene, "send")
    wait(fn -> Proxy.passed("one") > 300_000 end, "bytes on their way", 30_000)
    {scene, refs}
  end

  defp join_branch_taken do
    {scene, _refs} = join_sending()
    # Someone checks the branch out there while the worktree is on its way.
    Folders.git(scene.there, ["checkout", "-q", "-b", "feature", "origin/feature"])
    refs = Folders.git(scene.there, ["for-each-ref"])
    Proxy.set("one", :pass)
    settled(scene)

    also = fn ->
      ok = unjoined(scene, refs)
      # Put right, for the move made again.
      Folders.git(scene.there, ["checkout", "-q", "main"])
      Folders.git(scene.there, ["branch", "-q", "-D", "feature"])
      ok
    end

    {scene, %{also: also}}
  end

  defp join_cut do
    {scene, refs} = join_sending()
    Proxy.set("one", :down)
    waiting(scene)
    true = unjoined(scene, refs)
    Process.sleep(3_000)
    Proxy.set("one", :pass)
    :done = settled(scene, 300_000)
    {scene, %{also: fn -> registered(scene.there) == ["app-feature"] end}}
  end

  defp join_repo_gone do
    {scene, refs} = join_sending()
    away = scene.there <> "-away"
    File.rename!(scene.there, away)
    Proxy.set("one", :pass)
    settled(scene)

    also = fn ->
      ok = registered(away) == [] and Folders.git(away, ["for-each-ref"]) == refs
      File.rename!(away, scene.there)
      ok
    end

    {scene, %{also: also}}
  end

  defp join_second do
    first = go(scene("j#{n()}", :worktree))
    true = moved?(first)
    org = Path.dirname(first.folder)
    other = Path.join(org, "app-other")
    Folders.git(Path.join(org, "app"), ["worktree", "add", "-q", "-b", "other", other])
    File.write!(Path.join(other, "wip.txt"), "not committed\n")

    {:ok, agent} =
      m(@agents, :create, [
        %{
          "folder" => other,
          "name" => first.name <> "-other",
          "machine_id" => machine(first.from).id,
          "account_id" => :persistent_term.get(:chaos_account).id
        }
      ])

    scene = %{
      first
      | id: agent.id,
        name: first.name <> "-other",
        folder: other,
        target: Path.join(Path.dirname(first.target), "app-other"),
        watched: [Path.join(org, "app"), other]
    }

    talk(scene, "hello")
    scene = Map.put(scene, :before, snapshot(scene))
    plan = plan(scene)
    true = Enum.any?(plan["checks"], &(&1["text"] =~ "it joins the same repository"))
    :ok = m(@agents, :move_machine, [scene.id, plan])
    settled(scene)
    # The history came once: the second is a worktree of the first.
    true = File.regular?(Path.join(scene.target, ".git"))
    true = Folders.git(first.target, ["worktree", "list"]) =~ scene.target
    scene
  end

  defp path_appears do
    scene = sending()
    File.mkdir_p!(scene.target)
    File.write!(Path.join(scene.target, "mine.txt"), "here first\n")
    Proxy.set("one", :pass)
    settled(scene)

    kept =
      File.read!(Path.join(scene.target, "mine.txt")) == "here first\n" and
        File.ls!(scene.target) == ["mine.txt"]

    true = kept
    again = %{scene | target: scene.target <> "-2"}
    {scene, %{rerun_scene: again}}
  end

  defp parent_removed do
    scene = scene("c#{n()}", :plain, bytes: @mid)
    scene = %{scene | target: dir("two/work/sub#{n()}/#{scene.name}")}
    File.mkdir_p!(Path.dirname(scene.target))
    Proxy.set("one", @slow)
    :ok = move(scene)
    at(scene, "send")
    wait(fn -> Proxy.passed("one") > 300_000 end, "bytes on their way", 30_000)
    File.rm_rf!(Path.dirname(scene.target))
    Proxy.set("one", :pass)
    settled(scene)
    scene
  end

  defp source_changes do
    scene = scene("c#{n()}", :plain, bytes: 200_000)
    big = Path.join(scene.folder, "big.bin")
    File.write!(big, :crypto.strong_rand_bytes(12_000_000))
    Proxy.set("one", @slow)

    writer =
      spawn(fn ->
        Stream.repeatedly(fn ->
          # Often enough that not even the list is made in between.
          File.write!(big, :crypto.strong_rand_bytes(64), [:append])
          Process.sleep(1)
        end)
        |> Stream.run()
      end)

    scene = Map.put(scene, :before, %{})
    :ok = move(scene)
    {:failed, line} = settled(scene, 120_000)
    true = line =~ "big.bin changed while it was being packed"
    Process.exit(writer, :kill)
    Process.sleep(100)
    # The source is the person's to change; what is checked is that the
    # move did not change it: it is as the writer left it.
    {Map.merge(scene, %{before: snapshot(scene)}), %{}}
  end

  # Listed as it was, and another file by the time its turn comes.
  defp source_changes_after do
    scene = sending(:plain, files: 400, upto: 2_000_000)
    last = scene.folder |> Path.join("lib/deep/er/d*/*.bin") |> Path.wildcard() |> List.last()
    File.write!(last, "changed since it was listed\n")
    Proxy.set("one", :pass)
    {:failed, line} = settled(scene)
    true = line =~ "#{Path.basename(last)} changed while it was being packed"
    {%{scene | before: snapshot(scene)}, %{}}
  end

  defp cancel_at("finish") do
    scene = scene("c#{n()}", :plain, state: :never)
    :ok = m(@agents, :send_message, [scene.id, "slow ignore once"])
    wait(fn -> view(scene.id).status.phase == :working end, "the agent working", 40_000)
    scene = Map.put(scene, :before, snapshot(scene))
    :ok = move(scene)
    at(scene, "finish")
    :ok = m(@agents, :move_cancel, [scene.id])
    # Nothing had been stopped or sent: the move is simply gone, and said.
    wait(fn -> view(scene.id)[:move] == nil end, "the move gone", 30_000)
    {scene, %{refused: true, said: Enum.find(notes(scene.id), &(&1 =~ "cancelled"))}}
  end

  defp cancel_at("send") do
    scene = sending()
    :ok = m(@agents, :move_cancel, [scene.id])
    settled(scene)
    scene
  end

  # 100,000 files, most of them written on the new machine, and cancelled:
  # more than a handler has time to take away.
  defp cancelled_large do
    scene = scene("big#{n()}", :plain, bytes: 100_000_000, files: 100_000, state: :never)
    plan = plan(scene)
    if plan["ok"] != true, do: throw({:plan, plan["problem"] || first_problem(plan)})
    :ok = m(@agents, :move_machine, [scene.id, plan])

    wait(
      fn ->
        detail = Enum.find(view(scene.id).move.steps, &(&1.id == "unpack")).detail
        [_, files] = Regex.run(~r/, ([\d,]+) files/, to_string(detail))
        String.to_integer(String.replace(files, ",", "")) > 70_000
      end,
      "most of it written",
      300_000
    )

    :ok = m(@agents, :move_cancel, [scene.id])
    settled(scene, 10_000)
    {scene, plan}
  end

  defp cancel_large do
    {scene, plan} = cancelled_large()
    # The same plan, so the same names on the new machine; with what the
    # first try left still being taken away.
    started = System.monotonic_time(:millisecond)
    :ok = m(@agents, :move_machine, [scene.id, plan])
    left = length(arriving())
    settled(scene, 300_000)
    ms = System.monotonic_time(:millisecond) - started

    IO.puts(
      "   made again with #{left} folders still being taken away: over in #{div(ms, 1000)} s"
    )

    scene
  end

  defp cancel_killed do
    {scene, _plan} = cancelled_large()
    kill("two")
    true = arriving() != []
    start_runner("two")
    wait(fn -> attached?("two") end, "two back", 120_000)
    scene
  end

  defp twice do
    scene = scene("c#{n()}", :plain, bytes: @mid)
    plan = plan(scene)
    Proxy.set("one", @slow)

    answers =
      [1, 2]
      |> Enum.map(fn _ -> Task.async(fn -> m(@agents, :move_machine, [scene.id, plan]) end) end)
      |> Task.await_many(30_000)

    # One of them begins it; the other is told it is under way.
    [:ok, {:error, _}] = Enum.sort_by(answers, &(&1 != :ok))
    Proxy.set("one", :pass)
    settled(scene)
    scene
  end

  @order ~w(finish stop pack send unpack check place start)

  defp reloads do
    scene = scene("c#{n()}", :plain, bytes: @mid)
    Proxy.set("one", {:slow, 800_000})
    :ok = move(scene)

    # Each look is a page opened afresh: it only has what the server says.
    looks =
      Stream.repeatedly(fn ->
        Process.sleep(100)
        view(scene.id)[:move]
      end)
      |> Enum.reduce_while([], fn move, seen ->
        if move == nil or move.outcome != :going, do: {:halt, seen}, else: {:cont, [move | seen]}
      end)
      |> Enum.reverse()

    done = fn move -> Enum.count(move.steps, &(&1.state == :done)) end
    counts = Enum.map(looks, done)
    true = looks != [] and counts == Enum.sort(counts)
    true = Enum.all?(looks, fn move -> Enum.map(move.steps, & &1.id) == @order end)
    settled(scene)
    scene
  end

  defp shared do
    scene = scene("c#{n()}", :repo)

    {:ok, other} =
      m(@agents, :create, [
        %{
          "folder" => scene.folder,
          "name" => "#{scene.name}-other",
          "machine_id" => machine("one").id,
          "account_id" => :persistent_term.get(:chaos_account).id
        }
      ])

    other = %{scene | id: other.id}
    work(other)
    plan = plan(scene)
    true = Enum.any?(plan["checks"], &(&1["text"] =~ "stays on one"))
    :ok = m(@agents, :move_machine, [scene.id, plan])
    settled(scene)
    # The one that stayed was not stopped: it is still at work, where it was.
    true = view(other.id).status.phase == :working
    true = agent(other.id).machine_id == machine("one").id
    m(@agents, :stop, [other.id])
    scene
  end

  defp both do
    scene = scene("c#{n()}", :plain, bytes: @mid)
    Proxy.set("one", @slow)
    :ok = move(scene)
    at(scene, "send")
    # Asked again while it moves, to another place: told it is under way.
    {:error, _} = move(%{scene | target: scene.target <> "-other"})
    Proxy.set("one", :pass)
    settled(scene)
    false = File.exists?(scene.target <> "-other")
    scene
  end

  defp target_removed do
    scene = sending()
    m(Loopyard.Machines, :remove, [machine("two").id])
    settled(scene, 120_000)
    Proxy.set("one", :pass)
    # Its runner was told to go. It joins again, as a new machine would,
    # in the same folders: nothing of the move may be in them.
    # Its runner is still running: what it had written goes as its stream ends.
    wait(fn -> arriving() == [] end, "the removed machine cleared what had arrived", 20_000)
    kill("two")
    # It joins again as a new machine would, with a new key.
    File.rm_rf!(dir("two/state"))
    join("two")
    {scene, %{}}
  end

  defp slow do
    scene = scene("c#{n()}", :plain, bytes: 2_500_000)
    other = scene("o#{n()}", :plain)
    Proxy.set("one", {:slow, 100_000})
    Proxy.set("two", {:slow, 100_000})
    :ok = move(scene)
    at(scene, "send")
    started = System.monotonic_time(:millisecond)
    talk(other, "meanwhile")
    took = System.monotonic_time(:millisecond) - started
    true = outcome(scene.id) == :going

    IO.puts(
      "   another agent on the old machine answered in #{took} ms while 100 KB/s was being sent"
    )

    settled(scene, 300_000)
    {scene, %{}}
  end
end

defmodule Chaos.Pages do
  @moduledoc """
  The move's pages in a real browser (WebKit, by Playwright), on this
  run's own server, with busy data: `test/chaos/run pages`. Each state is
  opened at 402x874 and 1440x900, light and dark, measured inside its own
  part (font sizes against the scale, anything past the window's edge,
  tap targets under 44 px on the phone), and saved to `LOOPYARD_SHOTS`
  (default /tmp/lymove-shots). The scripts are `test/chaos/pages/*.js`.

  Signed in with this server's own one-time link, which goes from the
  server to the browser through a private file and is never printed.
  """
  import Chaos
  import Chaos.World
  alias Chaos.Proxy

  @agents Loopyard.Agents
  @scripts Path.join(Chaos.World.here(), "test/chaos/pages")

  defp shots, do: System.get_env("LOOPYARD_SHOTS") || "/tmp/lymove-shots"

  defp pw do
    System.get_env("PW") ||
      "~/.npm/_npx/*/node_modules/playwright-core"
      |> Path.expand()
      |> Path.wildcard()
      |> List.first() ||
      throw("Playwright is not here: set PW to a playwright-core folder")
  end

  defp node(script, args) do
    System.cmd("node", [Path.join(@scripts, script) | args],
      env: [{"PW", pw()}],
      stderr_to_stdout: true
    )
  end

  defp sign_in do
    said = m(Loopyard.Application, :sign_in_link, [port()])
    [link] = Regex.run(~r{http://localhost:\d+/join/\S+}, said)
    file = dir("link")
    File.write!(file, String.replace(link, "localhost", "127.0.0.1"))
    File.chmod!(file, 0o600)
    {out, code} = node("signin.js", [file, dir("browser.json")])
    File.rm(file)
    IO.puts("   signed in to this run's server: #{String.trim(out)}")
    if code != 0, do: throw(:not_signed_in)
  end

  # One state: opened, measured and saved at each size.
  def shot(name, path, scope, actions \\ []) do
    File.mkdir_p!(shots())
    url = "http://127.0.0.1:#{port()}#{path}"
    out = Path.join(shots(), name)
    {text, _} = node("shot.js", [dir("browser.json"), url, out, scope, Jason.encode!(actions)])

    rows =
      case text
           |> String.split("\n", trim: true)
           |> List.last()
           |> to_string()
           |> Jason.decode() do
        {:ok, rows} when is_list(rows) -> rows
        _ -> [%{"error" => String.slice(text, 0, 300)}]
      end

    for row <- rows do
      problems =
        [
          row["error"] && "error #{row["error"]}",
          row["note"] && "note #{row["note"]}",
          row["found"] == false && "its part is not on the page",
          row["overflow"] not in [0, nil] && "overflow #{row["overflow"]}",
          row["off_scale"] not in [[], nil] && "off scale #{inspect(row["off_scale"])}",
          row["past"] not in [[], nil] && "past the edge #{inspect(row["past"])}",
          row["clipped"] not in [[], nil] && "clipped #{inspect(row["clipped"])}",
          row["taps"] not in [[], nil] && "small taps #{inspect(row["taps"])}",
          row["emdash"] == true && "an em dash"
        ]
        |> Enum.filter(&is_binary/1)

      verdict = if problems == [], do: "ok", else: "FIX " <> Enum.join(problems, "; ")
      sizes = row["sizes"] |> Kernel.||(%{}) |> Map.keys() |> Enum.sort() |> Enum.join(",")

      IO.puts("| #{name} | #{row["tag"]} | #{row["innerWidth"]} | #{sizes} | #{verdict} |")

      :ets.insert(
        :chaos_rows,
        {System.unique_integer([:monotonic]), {:page, name, row["tag"], problems}}
      )
    end
  end

  defp agent_page(scene), do: "/agents/#{scene.id}"

  defp source(id), do: Enum.find(m(Loopyard.Moves.Sources, :list, []), %{}, &(&1["id"] == id))

  # The stand-in takes its time to come up.
  defp slow_start(fun) do
    file = dir("claude-cmd")
    was = File.read!(file)
    File.write!(file, String.replace(was, "\n", "\nsleep 90\n", global: false))

    try do
      fun.()
    after
      File.write!(file, was)
    end
  end

  def run do
    one = machine("one").id
    two = machine("two").id
    # Names as long as people give machines.
    m(Loopyard.Machines, :rename, [one, "MacBook Pro 16 (studio, upstairs)"])
    m(Loopyard.Machines, :rename, [two, "mac-mini-build-farm-07.local"])
    sign_in()
    IO.puts("| state | size | width | font sizes | measured |")

    # 1. The summary: a worktree that joins its repository there.
    joining = scene("client-portal-redesign-2026-q4-experiments", :joining, bytes: 30_000_000)

    shot("1-summary-worktree", "/agents/#{joining.id}/move?to=#{two}", "#move-sheet", [
      %{wait: "#move-go", ms: 120_000}
    ])

    # 2. The summary with a check that fails: the path there is taken.
    taken =
      scene("billing-service-with-a-very-long-folder-name-indeed", :plain,
        bytes: 61_000_000,
        files: 3_217
      )

    File.mkdir_p!(taken.target)
    File.write!(Path.join(taken.target, "mine.txt"), "here first\n")

    shot("2-summary-failing-check", "/agents/#{taken.id}/move?to=#{two}", "#move-sheet", [
      %{wait: ~s|#move-summary [data-check="false"]|, ms: 120_000}
    ])

    # 3. The eight steps, mid-move: sending, slowly.
    moving =
      scene("warehouse-inventory-sync-and-reporting", :plain, bytes: 61_000_000, files: 3_217)

    Proxy.set("one", {:slow, 300_000})
    :ok = move(moving)
    at(moving, "send")
    wait(fn -> Proxy.passed("one") > 300_000 end, "bytes on their way", 30_000)
    shot("3-steps-mid-move", agent_page(moving), "#move-steps")

    # 3b. The new machine went away: waited for, with Cancel.
    Proxy.set("two", :down)

    wait(
      fn -> Enum.any?(view(moving.id).move.steps, &(to_string(&1.detail) =~ "Waiting for")) end,
      "it waiting",
      60_000
    )

    shot("3b-steps-waiting", agent_page(moving), "#move-steps")
    Proxy.set("two", :pass)
    wait(fn -> attached?("two") end, "two back", 60_000)

    wait(
      fn ->
        not Enum.any?(view(moving.id).move.steps, &(to_string(&1.detail) =~ "Waiting for"))
      end,
      "it going on",
      60_000
    )

    # 4. Cancelled.
    :ok = m(@agents, :move_cancel, [moving.id])
    settled(moving)
    Proxy.set("one", :pass)
    shot("4-steps-cancelled", agent_page(moving), "#move-steps")

    # 5. Failed: the new machine's link went while it was being sent, for
    # longer than a move waits.
    m(Application, :put_env, [:loopyard, :move_wait_ms, 5_000])
    failing = scene("marketing-site-and-blog", :plain, bytes: 40_000_000)
    Proxy.set("one", {:slow, 400_000})
    :ok = move(failing)
    at(failing, "send")
    wait(fn -> Proxy.passed("one") > 300_000 end, "bytes on their way", 30_000)
    Proxy.set("two", :down)
    settled(failing, 300_000)
    m(Application, :delete_env, [:loopyard, :move_wait_ms])
    for name <- ["one", "two"], do: Proxy.set(name, :pass)
    wait(fn -> attached?("one") and attached?("two") end, "both machines back", 60_000)
    shot("5-steps-failed", agent_page(failing), "#move-steps")

    # 6. Finishing up, with "Stop now".
    busy = scene("data-pipeline-nightly", :plain, state: :never)
    :ok = m(@agents, :send_message, [busy.id, "slow ignore once"])
    wait(fn -> view(busy.id).status.phase == :working end, "the agent working", 40_000)
    :ok = move(busy)
    at(busy, "finish")
    shot("6-steps-finishing-up", agent_page(busy), "#move-steps")
    :ok = m(@agents, :move_hurry, [busy.id])
    settled(busy)

    # 7. Done.
    shot("7-steps-done", agent_page(busy), "#move-steps")

    # 7b. What it left on the machine it came from: on its page, beside the
    # conversation, and the summary of moving it back.
    [left] = m(Loopyard.Moves.Sources, :for_agent, [busy.id])
    wait(fn -> source(left["id"])["stage"] == "kept" end, "what it left being kept", 30_000)
    shot("7b-left-behind", agent_page(busy), "#move-steps [data-source]")
    machine_view = [%{click: ~s|#details-sheet [phx-value-view="machine"]|}]
    shot("7c-left-behind-details", agent_page(busy) <> "/details", "[data-source]", machine_view)

    shot("7d-moving-back", "/agents/#{busy.id}/move?to=#{one}", "#move-sheet", [
      %{wait: "#move-go", ms: 120_000}
    ])

    # 7e. Changed since: it stays. And one asked away while its machine is
    # not there.
    File.write!(Path.join(busy.folder, "notes-written-since.txt"), "later\n")
    :ok = m(Loopyard.Moves.Sources, :remove, [left["id"]])
    wait(fn -> source(left["id"])["stage"] == "stays" end, "it staying", 60_000)
    gone = scene("press-kit", :plain)
    :ok = move(gone)
    settled(gone)
    talk(gone, "hello there")
    [away] = m(Loopyard.Moves.Sources, :for_agent, [gone.id])
    wait(fn -> source(away["id"])["stage"] == "kept" end, "it being kept", 30_000)
    Proxy.set("one", :down)
    wait(fn -> not attached?("one") end, "the old machine away", 60_000)
    :ok = m(Loopyard.Moves.Sources, :remove, [away["id"]])
    kept = scene("handbook", :plain, on: "two")
    Proxy.set("one", :pass)
    wait(fn -> attached?("one") end, "the old machine back", 60_000)
    :ok = move(kept)
    settled(kept)
    wait(fn -> source(away["id"])["stage"] == "gone" end, "it gone", 60_000)
    shot("7e-left-behind-all", "/moves", "#moves-sources")

    # 7f. In place there, and not up yet.
    starting = scene("release-notes", :plain, state: :working)

    slow_start(fn ->
      :ok = move(starting)
      :ok = m(@agents, :move_hurry, [starting.id])
      wait(fn -> view(starting.id).move[:stage] == :starting end, "it starting there", 120_000)
      shot("7f-steps-starting", agent_page(starting), "#move-steps")
      :ok = m(@agents, :move_cancel, [starting.id])
      settled(starting)
      shot("7g-steps-put-back", agent_page(starting), "#move-steps")
    end)

    # 8. Waiting for its machine's update.
    held = scene("ios-app-release-train", :plain)
    {:ok, _} = m(@agents, :pause, [held.id])
    wait(fn -> view(held.id).status.update == :held end, "the agent held", 30_000)
    :ok = move(held)
    shot("8-steps-waiting-for-update", agent_page(held), "#move-steps")
    :ok = m(@agents, :move_cancel, [held.id])
    :ok = m(@agents, :pick_up, [held.id])

    # 9. Several agents: choosing, with one archived and one working.
    shelved = scene("old-prototype-from-last-spring", :plain)
    :ok = m(@agents, :archive, [shelved.id])
    working = scene("search-indexer", :plain, state: :working)
    shot("9-batch-choose", "/moves?from=#{one}", "#moves-sheet", [%{wait: "#moves-pick"}])

    # 10. The one summary of them all, with one that cannot move.
    look = [
      %{wait: "#moves-pick"},
      %{check: ~s|#moves-pick [data-agent="#{shelved.id}"] input|},
      %{check: ~s|#moves-pick [data-machine="#{two}"] input|},
      %{click: "#moves-look"},
      %{wait: "#moves-total", ms: 240_000}
    ]

    shot("10-batch-summary", "/moves?from=#{one}", "#moves-sheet", look)

    # 11. Going, then how each ended.
    ids = [joining.id, taken.id, moving.id, failing.id, held.id, shelved.id]
    plan = m(Loopyard.Moves.Queue, :plan, [ids, two, nil], 300_000)
    if plan["ok"] != true, do: throw({:plan, plan})
    Proxy.set("one", {:slow, 2_000_000})
    :ok = m(Loopyard.Moves.Queue, :start, [plan])

    wait(
      fn -> Enum.any?(m(Loopyard.Moves.Queue, :get)["items"], &(&1["state"] == "done")) end,
      "the first moved",
      180_000
    )

    shot("11-batch-going", "/moves", "#moves-sheet", [%{wait: "#moves-queue"}])
    Proxy.set("one", :pass)

    wait(
      fn -> match?(%{"running" => false}, m(Loopyard.Moves.Queue, :get)) end,
      "the batch over",
      300_000
    )

    shot("12-batch-results", "/moves", "#moves-sheet", [%{wait: "#moves-queue"}])
    m(@agents, :stop, [working.id])
    :ok
  end
end

# ---- the run

:ets.new(:chaos, [:named_table, :public])
:ets.new(:chaos_socks, [:named_table, :public, :bag])
:ets.new(:chaos_rows, [:named_table, :public])

port = String.to_integer(System.get_env("LOOPYARD_TEST_PORT") || "5600")
if port in 4000..4199, do: raise("not a port for this")
root = "/private/tmp/lyc#{port}"
if File.exists?(root), do: raise("#{root} is there already: remove it first")
File.mkdir_p!(root)
:persistent_term.put(:chaos_root, root)
:persistent_term.put(:chaos_port, port)
:persistent_term.put({:chaos_proxy, "one"}, port + 11)
:persistent_term.put({:chaos_proxy, "two"}, port + 12)

# The stand-in for Claude Code, keeping its sessions under the home of the
# machine it runs on, as the real one does.
fake = Path.join(Chaos.World.here(), "test/support/fake_claude_sessions")

File.write!(
  Path.join(root, "claude-cmd"),
  "#!/bin/sh\nFAKE_CLAUDE_HOME=\"$HOME/.claude\" exec '#{fake}' \"$@\"\n"
)

File.chmod!(Path.join(root, "claude-cmd"), 0o755)

# What a machine's screen and its dev server are here: whatever is sent
# comes back.
:persistent_term.put(:chaos_echo, Chaos.Across.echo())

wanted = System.argv()
skipped = "LOOPYARD_CHAOS_SKIP" |> System.get_env("") |> String.split(",", trim: true)

code =
  try do
    Chaos.World.start_mothership()
    link = Chaos.World.m(Loopyard.RunnerLink, :link_port)
    Chaos.Proxy.start("one", port + 11, link)
    Chaos.Proxy.start("two", port + 12, link)
    Chaos.World.join("one")
    Chaos.World.join("two")

    {:ok, account} =
      Chaos.World.m(Loopyard.Accounts, :add, [
        "chaos",
        "sk-ant-tok-a-" <> String.duplicate("x", 40)
      ])

    :persistent_term.put(:chaos_account, account)
    IO.puts("A mothership on :#{port} and two machines, in #{root}.")

    if wanted == ["pages"] do
      # The pages in a real browser, instead of the cases.
      Chaos.Pages.run()

      bad =
        for {_, {:page, name, tag, [_ | _] = problems}} <- :ets.tab2list(:chaos_rows),
            do: {name, tag, problems}

      IO.puts("#{length(bad)} page states with something to fix.")
      if bad == [], do: 0, else: 1
    else
      for {name, expect, fun} <- Chaos.Cases.all(),
          wanted == [] or Enum.any?(wanted, &String.contains?(name, &1)),
          not Enum.any?(skipped, &String.contains?(name, &1)) do
        Chaos.row(name, expect, fun)
      end

      Chaos.table()
    end
  catch
    _kind, thrown ->
      IO.puts("The run stopped: #{inspect(thrown, limit: 10, printable_limit: 300)}")
      1
  after
    Chaos.World.stop_all()

    if mount = :persistent_term.get(:chaos_disk, nil),
      do: System.cmd("hdiutil", ["detach", mount, "-force"], stderr_to_stdout: true)

    left = Chaos.World.ours()
    IO.puts("Programs of this run still alive at the end: #{length(left)}")
  end

System.halt(if code == 0, do: 0, else: 1)
