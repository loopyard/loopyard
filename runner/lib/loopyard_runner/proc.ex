defmodule LoopyardRunner.Proc do
  @moduledoc """
  One OS process the mothership asked for.

  Owns the port, numbers every line the process prints, and keeps those lines
  until the mothership acknowledges them, so a dropped connection or a
  mothership restart loses nothing. It never looks inside a line. Input is
  numbered by the mothership; a number is written to the process once however
  often it arrives, and the mothership is told how far the writing has got.

  Four measured facts shape this module (docs/loopyard-v2.md):

    * commands an agent starts in the background run in their OWN process
      groups and survive the CLI being killed, so stopping means walking the
      process tree, not signalling a group;
    * the CLI does not exit on stdin close while such a command runs, so a stop
      is a signal with a deadline, never "close the input and wait";
    * a single line can be megabytes (a screenshot rides in one), so partial
      lines are accumulated with a ceiling;
    * an Erlang port reports a process's exit only once its output pipe is
      closed by EVERY holder, so a child that inherited the pipe hides its
      parent's death. The process is therefore watched by pid as well, and
      whatever it left behind is ended so the pipe closes.

  The process's exit is the last numbered item in its output, so it is
  replayed like a line and the mothership cannot miss it.

  **Held by a keeper.** Where this system has one (`LoopyardRunner.Systems.keeper/0`)
  the process is started by `loopyard-keeper` (`LoopyardRunner.Keeper`) and
  is the keeper's child, not this VM's: it outlives the runner. Output then
  arrives by byte offset and is cut into lines here (a line is everything up
  to a newline; one longer than `@max_line` becomes the marker), and a line
  the mothership acknowledges is released in the keeper with its number, so
  a runner started again (`adopt/2`) cuts the same bytes into the same
  numbered lines. When the runner stops it lets go of the keeper rather
  than ending the process; only a process that ended, a stop, or this
  server crashing ends it. Elsewhere the process is a port, as it was.
  """
  use GenServer, restart: :temporary

  require Logger

  alias LoopyardRunner.OS

  # How the port chunks lines; longer lines arrive as `:noeol` pieces.
  @chunk 1_048_576
  # A single line larger than this is dropped and replaced by a marker.
  @max_line 48_000_000
  # Unacknowledged output kept in memory; past it the oldest lines go.
  @max_buffer 128_000_000
  # Between the polite signal and the kill.
  @grace_ms 5_000
  # How long an exited process waits for its exit to be acknowledged: what
  # it said last is only here until then, and the mothership may be away for
  # days (the network there, a Mac waiting for its password).
  @linger_ms :timer.hours(24 * 7)
  # How often the process tree is looked at, and how often while stopping.
  @tree_ms 3_000
  @stopping_ms 200
  # Looks after the root is gone before giving up on the port saying so.
  @orphan_looks 5
  # Minutes, linked, that a process taken back from a keeper may go
  # without the mothership speaking of it before it is ended.
  @claim_minutes 10

  # The base environment a process starts from. Everything else the runner
  # itself holds is unset, so a stray ANTHROPIC_API_KEY on the machine can't
  # change who pays, and nothing of the runner's own leaks in.
  @passthrough ~w(HOME USER LOGNAME LANG LC_ALL SHELL TMPDIR TERM)

  def start_link({:adopt, socket, opts}),
    do: GenServer.start_link(__MODULE__, {:adopt, socket, opts})

  def start_link({id, spec, opts}),
    do: GenServer.start_link(__MODULE__, {id, spec, opts}, name: via(id))

  @doc """
  Take back the process a keeper holds at `socket` (`LoopyardRunner.Procs.adopt/1`):
  `{:ok, pid}`, or `{:error, reason}` when it is not a process's keeper, is
  gone, or another runner holds it.
  """
  def adopt(socket, opts \\ []),
    do:
      DynamicSupervisor.start_child(
        LoopyardRunner.ProcSupervisor,
        Supervisor.child_spec({__MODULE__, {:adopt, socket, opts}}, id: socket)
      )

  def via(id), do: {:via, Registry, {LoopyardRunner.Registry, id}}

  @doc "Line `n` for the process's stdin."
  def input(id, n, data), do: cast(id, {:input, n, data})
  @doc "End the process and everything it started."
  def stop(id), do: cast(id, :stop)
  @doc "Output up to `seq` is stored upstream; drop it."
  def ack(id, seq), do: cast(id, {:ack, seq})
  @doc "Send again everything after `seq`."
  def resume(id, seq), do: cast(id, {:resume, seq})

  @doc "Whether this runner has the process."
  def here?(id) do
    case Registry.lookup(LoopyardRunner.Registry, id) do
      [{pid, _}] -> Process.alive?(pid)
      _ -> false
    end
  end

  @doc "Whether process `id` is held by a keeper, so it outlives this runner."
  def kept?(id) do
    match?([{_, {:kept, _}}], Registry.lookup(LoopyardRunner.Registry, id))
  end

  @doc "`{id, last_seq, os_pid}` for the hello message, or nil."
  def row(pid) do
    GenServer.call(pid, :row, 2_000)
  catch
    :exit, _ -> nil
  end

  @doc "The OS pid of process `id` while it runs; nil when it is not here or has ended."
  def os_pid(id) do
    # Read the live port directly. A process flooded with output may take
    # seconds to answer a call, which used to look like an ownership refusal.
    # A closed port cannot return a stale PID while its exit is buffered.
    case Registry.lookup(LoopyardRunner.Registry, id) do
      [{pid, port}] when is_port(port) ->
        with {:connected, ^pid} <- Port.info(port, :connected),
             {:os_pid, root} when root > 1 <- Port.info(port, :os_pid) do
          root
        else
          _ -> nil
        end

      [{_pid, {:kept, root}}] ->
        root

      # A helper can arrive during init, before the port is registered.
      [{pid, nil}] ->
        GenServer.call(pid, :os_pid, 2_000)

      _ ->
        nil
    end
  catch
    :exit, _ -> nil
  end

  @doc "Watch the authenticated socket worker for this process only."
  def watch_tools(id) do
    case cast(id, {:watch_tools, self()}) do
      :ok -> :watch_tools
      _ -> {:error, "Process ended."}
    end
  end

  @doc "A vitals row, or nil."
  def vitals(pid) do
    GenServer.call(pid, :vitals, 2_000)
  catch
    :exit, _ -> nil
  end

  # The registry forgets a process a moment after it ends, so a name it still
  # has is checked: the mothership must hear `gone`, not silence.
  defp cast(id, msg) do
    with [{pid, _}] <- Registry.lookup(LoopyardRunner.Registry, id),
         true <- Process.alive?(pid) do
      GenServer.cast(pid, msg)
    else
      _ -> :gone
    end
  end

  # --- server ---

  @impl true
  # A process a keeper holds, taken back after this runner started again.
  def init({:adopt, socket, opts}) do
    Process.flag(:trap_exit, true)
    keeper = Keyword.get(opts, :keeper, LoopyardRunner.Keeper)

    with {:ok, conn, hello} <- attach(keeper, socket, 50),
         {:ok, id, label} <- proc_label(conn, hello),
         {:ok, _} <- register(conn, id, hello) do
      {seq, dropping} = uncookie(hello.cookie)

      if is_binary(label["cwd"]) and not hello.exited,
        do: Registry.register(LoopyardRunner.Registry, {:in, id}, label["cwd"])

      state = %{
        id: id,
        spec: %{cmd: "", args: [], cwd: "", env: %{}},
        env: %{},
        state_dir: Keyword.get(opts, :state_dir, LoopyardRunner.state_dir()),
        tree_ms: Keyword.get(opts, :tree_ms, @tree_ms),
        tree_watch: Keyword.get(opts, :tree_watch, LoopyardRunner.TreeWatch),
        sample: nil,
        port: nil,
        os_pid: hello.child,
        sink: Keyword.get(opts, :sink, &LoopyardRunner.Link.push/1),
        stderr: label["stderr"],
        seq: seq,
        acked: seq,
        taken: hello.taken,
        buffer: :queue.new(),
        buffered: 0,
        partial: [],
        partial_size: 0,
        dropping: dropping,
        tool_helpers: MapSet.new(),
        tools: nil,
        tree: [],
        orphan_looks: 0,
        stopping: false,
        exited: false,
        installing: nil,
        started_at: label["started_at"],
        last_output_at: nil,
        keeper: keeper,
        keeper_version: hello.version,
        conn: conn,
        read_off: hello.base,
        released: hello.base,
        claimed: false,
        unclaimed: 0,
        claim_ms: Keyword.get(opts, :claim_ms, 60_000),
        linked?: Keyword.get(opts, :linked?, &linked?/0)
      }

      # Its Loopyard tools find this runner again by themselves; until
      # they do, the minute they are given at a start.
      state =
        if label["tools"] == true do
          ref = make_ref()
          Process.send_after(self(), {:tools_lost, ref}, 60_000)
          %{state | tools: ref}
        else
          state
        end

      :ok = keeper.from(conn, hello.base)
      keeper.active(conn)
      schedule_watch(state.tree_ms)
      Process.send_after(self(), :claim, state.claim_ms)
      {:ok, state}
    else
      {:error, reason} -> {:stop, {:shutdown, reason}}
      :ignore -> :ignore
    end
  end

  def init({id, spec, opts}) do
    # So `terminate/2` runs when the runner shuts down and the tree is cleaned up.
    Process.flag(:trap_exit, true)
    sink = Keyword.get(opts, :sink, &LoopyardRunner.Link.push/1)
    dir = Keyword.get(opts, :state_dir, LoopyardRunner.state_dir())
    File.mkdir_p!(dir)
    File.chmod(dir, 0o700)
    stderr = Path.join(dir, safe_name(id) <> ".stderr")
    File.write!(stderr, "")
    env = child_env(Map.delete(spec.env, "LOOPYARD_EXPECT_TOOLS"), stderr)

    base = %{
      id: id,
      spec: spec,
      env: env,
      state_dir: dir,
      tree_ms: Keyword.get(opts, :tree_ms, @tree_ms),
      tree_watch: Keyword.get(opts, :tree_watch, LoopyardRunner.TreeWatch),
      sample: nil,
      port: nil,
      os_pid: 0,
      sink: sink,
      stderr: stderr,
      seq: 0,
      acked: 0,
      # How many lines of input have been written to the process.
      taken: 0,
      buffer: :queue.new(),
      buffered: 0,
      partial: [],
      partial_size: 0,
      dropping: false,
      tool_helpers: MapSet.new(),
      tools: if(spec.env["LOOPYARD_EXPECT_TOOLS"] == "1", do: :expected),
      tree: [],
      orphan_looks: 0,
      stopping: false,
      exited: false,
      # While the coding agent it runs is being installed first: the
      # installer's task, its last line, and input held until it runs.
      installing: nil,
      started_at: System.system_time(:second),
      last_output_at: nil,
      # Held by a keeper: its connection, the offset of the next byte it
      # sends, how far it has been released, and whether the mothership
      # has spoken of this process since it was taken back (`adopt/2`).
      keeper: nil,
      # The version of the protocol its keeper speaks: a mothership whose
      # runner no longer speaks it knows this process must start again.
      keeper_version: nil,
      conn: nil,
      read_off: 0,
      released: 0,
      claimed: true,
      unclaimed: 0
    }

    # Before the folder is there, which is made if it is not: whoever is about
    # to take a folder away sees that something runs in it (`Procs.folders/0`).
    {:ok, _} = Registry.register(LoopyardRunner.Registry, {:in, id}, spec.cwd)

    with :ok <- folder(spec.cwd) do
      case missing_tool(spec, env) do
        nil ->
          roll_forward(spec, sink)

          case resolve(spec.cmd, env) do
            {:ok, exe} -> {:ok, open(base, exe)}
            {:error, reason} -> start_failed(stderr, reason)
          end

        tool ->
          {:ok, install(base, tool)}
      end
    else
      {:error, reason} -> start_failed(stderr, reason)
    end
  end

  # Another runner may still be letting go of it (a bundle switch closes
  # its connections a moment before the new runner looks).
  defp attach(keeper, socket, tries) do
    case keeper.attach(socket) do
      {:error, :taken} when tries > 0 ->
        Process.sleep(200)
        attach(keeper, socket, tries - 1)

      other ->
        other
    end
  end

  defp proc_label(conn, %{mode: :pipes, label: %{"kind" => "proc", "id" => id} = label})
       when is_binary(id) and byte_size(id) in 1..200 do
    if is_binary(label["stderr"]) and is_integer(label["started_at"]),
      do: {:ok, id, label},
      else: ignore(conn)
  end

  defp proc_label(conn, _hello), do: ignore(conn)

  defp register(conn, id, hello) do
    value = if hello.exited, do: :ended, else: {:kept, hello.child}

    case Registry.register(LoopyardRunner.Registry, id, value) do
      {:ok, _} = ok -> ok
      _ -> ignore(conn)
    end
  end

  defp ignore(conn) do
    :gen_tcp.close(conn)
    :ignore
  end

  defp start_failed(stderr, reason) do
    File.rm(stderr)
    {:stop, {:shutdown, {:start_failed, reason}}}
  end

  defp open(state, exe) do
    # Which version of a coding agent this is, first, so an agent that
    # ends before saying so is still known by it.
    with {program, version} <- LoopyardRunner.Tools.version_of(exe),
         do: File.write(state.stderr, "Running #{program} #{version}.\n", [:append])

    state =
      case LoopyardRunner.Systems.keeper() do
        nil -> open_port(state, exe)
        keeper -> open_kept(state, exe, keeper)
      end

    LoopyardRunner.Ports.proc_started(state.id)
    state
  end

  # Through a keeper, so it outlives this runner. A keeper that cannot be
  # started leaves the process a port, as on a system without one: it
  # runs all the same, and a switch waits for it.
  defp open_kept(state, exe, keeper) do
    spec = state.spec

    label = %{
      "kind" => "proc",
      "id" => state.id,
      "stderr" => state.stderr,
      "started_at" => state.started_at,
      "tools" => state.tools == :expected,
      "cwd" => spec.cwd
    }

    held = %{exe: exe, args: spec.args, cwd: spec.cwd, stderr: state.stderr, env: state.env}

    with {:ok, dir} <- keeper.dir(state.state_dir),
         {:ok, socket, _keeper_pid, child} <-
           keeper.start_pipes(dir, state.id, label, held, state_dir: state.state_dir),
         {:ok, conn, hello} <- keeper.attach(socket) do
      :ok = keeper.from(conn, 0)
      keeper.active(conn)
      Registry.update_value(LoopyardRunner.Registry, state.id, fn _ -> {:kept, child} end)
      schedule_watch(state.tree_ms)
      %{state | keeper: keeper, keeper_version: hello.version, conn: conn, os_pid: child}
    else
      {:error, why} ->
        Logger.warning("runner: #{state.id} runs without a keeper: #{inspect(why)}")
        open_port(state, exe)
    end
  end

  defp open_port(state, exe) do
    spec = state.spec

    port =
      Port.open({:spawn_executable, ~c"/bin/sh"}, [
        :binary,
        :exit_status,
        {:line, @chunk},
        {:cd, String.to_charlist(spec.cwd)},
        {:env, port_env(state.env)},
        # stderr goes to a file so it can never interleave with the stream.
        {:args, ["-c", ~s(exec "$0" "$@" 2>>"$LOOPYARD_STDERR"), exe | spec.args]}
      ])

    Registry.update_value(LoopyardRunner.Registry, state.id, fn _ -> port end)

    os_pid =
      case Port.info(port, :os_pid) do
        {:os_pid, pid} -> pid
        _ -> 0
      end

    schedule_watch(state.tree_ms)
    %{state | port: port, os_pid: os_pid}
  end

  # --- a coding agent installed first ---

  # The coding agent this process runs (`LoopyardRunner.Tools`), when it is
  # not on this machine: the program itself (`claude`), or the one after
  # `--` when the runner's own `acp` bridge starts it (`codex-acp`). Only a
  # bare name is looked for; a path is the person's own choice.
  #
  # Loopyard's own builds are what agents run; one on the PATH (the
  # person's own install) only when none could be fetched.
  defp missing_tool(spec, _env) do
    with %{} = tool <- tool_of(spec),
         nil <- LoopyardRunner.Tools.current(tool.program) do
      tool
    else
      _ -> nil
    end
  end

  defp tool_of(spec) do
    after_dashes = spec.args |> Enum.drop_while(&(&1 != "--")) |> Enum.drop(1) |> Enum.take(1)

    Enum.find_value([spec.cmd | after_dashes], fn name ->
      not String.contains?(name, "/") && LoopyardRunner.Tools.program(name)
    end)
  end

  # The coding agent this process runs is looked at for a newer release
  # (not while it is installed first: that fetches the newest anyway),
  # once a day at most, in the background (`LoopyardRunner.Tools.roll_forward/2`);
  # the mothership hears what the machine has after.
  defp roll_forward(spec, sink) do
    with %{} = tool <- tool_of(spec) do
      LoopyardRunner.Tools.roll_forward(tool.program, fn ->
        sink.({:tools, LoopyardRunner.Tools.report()})
      end)
    end
  end

  # Installed by the tool's own installer, as `loopyard install NAME`
  # would, in the background: each line it says goes to the mothership as
  # `installing`, and the process starts when it is there.
  defp install(state, tool) do
    proc = self()
    id = state.id
    sink = state.sink

    say = fn line ->
      line = line |> String.replace_invalid("?") |> String.slice(0, 2_000)
      send(proc, {:installing_line, line})
      sink.({:installing, id, line})
    end

    first = "Installing #{tool.kind} on this machine."
    say.(first)

    # One install of a tool at a time on this machine: a second agent
    # starting meanwhile waits for the first, then finds it there.
    task =
      Task.async(fn ->
        :global.trans(
          {{__MODULE__, :install, tool.program}, self()},
          fn ->
            case LoopyardRunner.Tools.current(tool.program) do
              # The version the mothership names, else the newest.
              nil ->
                LoopyardRunner.Tools.ensure(
                  tool.program,
                  LoopyardRunner.Tools.named(tool.program),
                  say
                )

              {_version, path} ->
                {:ok, path}
            end
          end,
          [node()],
          :infinity
        )
      end)

    %{state | installing: %{task: task, line: first, inputs: %{}, tool: tool}}
  end

  @doc "The installer's last line while the program is installed first, or nil."
  def installing(pid) do
    GenServer.call(pid, :installing, 2_000)
  catch
    :exit, _ -> nil
  end

  @impl true
  def handle_call(:installing, _from, state),
    do: {:reply, state.installing && state.installing.line, state}

  def handle_call(:row, _from, state), do: {:reply, {state.id, state.seq, state.os_pid}, state}

  def handle_call(:end_kept, _from, %{conn: conn} = state) when conn != nil do
    state.keeper.quit(conn)
    _ = :gen_tcp.recv(conn, 0, 5_000)
    {:stop, :normal, :ok, %{state | conn: nil, exited: true}}
  end

  def handle_call(:end_kept, _from, state), do: {:reply, :ok, state}

  def handle_call(:os_pid, _from, state),
    do: {:reply, if(state.exited or state.os_pid == 0, do: nil, else: state.os_pid), state}

  def handle_call(:vitals, _from, state) do
    row = %{
      "id" => state.id,
      "os_pid" => state.os_pid,
      "seq" => state.seq,
      "taken" => state.taken,
      "unacked_bytes" => state.buffered,
      "started_at" => state.started_at,
      "last_output_at" => state.last_output_at,
      "exited" => state.exited,
      "children" => length(state.tree),
      "kept" => state.conn != nil
    }

    row = if state.conn, do: Map.put(row, "keeper", state.keeper_version), else: row

    row =
      if is_boolean(state.tools) and not state.stopping and not state.exited,
        do: Map.put(row, "tools_connected", state.tools),
        else: row

    {:reply, row, state}
  end

  @impl true
  def handle_cast({:watch_tools, pid}, state) do
    ref = Process.monitor(pid)
    {:noreply, %{state | tool_helpers: MapSet.put(state.tool_helpers, ref), tools: true}}
  end

  def handle_cast({:input, _n, _data}, %{exited: true} = state), do: {:noreply, state}

  # Held until the program runs, then written in order.
  def handle_cast({:input, n, data}, %{installing: %{} = installing} = state)
      when n > state.taken,
      do: {:noreply, %{state | installing: put_in(installing.inputs[n], data)}}

  def handle_cast({:input, _n, _data}, %{installing: %{}} = state) do
    state.sink.({:taken, state.id, state.taken})
    {:noreply, state}
  end

  # The keeper writes it and says so (`{:taken, n}`).
  def handle_cast({:input, n, data}, %{taken: taken, conn: conn} = state)
      when n == taken + 1 and conn != nil do
    state.keeper.input(conn, n, [data, "\n"])
    {:noreply, claim(%{state | taken: n})}
  end

  def handle_cast({:input, n, data}, %{taken: taken} = state) when n == taken + 1 do
    Port.command(state.port, [data, "\n"])
    state.sink.({:taken, state.id, n})
    {:noreply, %{state | taken: n}}
  rescue
    # The port closed under it: the exit that follows says so.
    ArgumentError -> {:noreply, state}
  end

  # Written before (the word that it was never arrived), or ahead of a line
  # that has not come yet. Either way nothing is written: the mothership is
  # told where things stand and sends what is missing, in order.
  def handle_cast({:input, _n, _data}, state) do
    state.sink.({:taken, state.id, state.taken})
    {:noreply, claim(state)}
  end

  def handle_cast(:stop, %{exited: true} = state), do: {:noreply, claim(state)}
  def handle_cast(:stop, %{stopping: true} = state), do: {:noreply, state}

  # Stopped before it ran: the install is let go and the end is said, as
  # for any process.
  def handle_cast(:stop, %{installing: %{task: task}} = state) do
    Task.shutdown(task, :brutal_kill)
    {:noreply, finish(%{state | installing: nil}, 143)}
  end

  def handle_cast(:stop, state) do
    state = claim(state)
    tree = Enum.uniq(OS.descendants(state.os_pid) ++ state.tree)
    OS.signal("TERM", [state.os_pid])
    Process.send_after(self(), :kill, @grace_ms)
    Process.send_after(self(), :watch, @stopping_ms)
    if state.sample, do: Process.cancel_timer(state.sample)
    {:noreply, %{state | stopping: true, tree: tree, sample: nil}}
  end

  def handle_cast({:ack, seq}, state) do
    state = state |> claim() |> drop_through(seq)

    if state.exited and state.acked >= state.seq do
      collected(state)
      {:stop, :normal, state}
    else
      {:noreply, state}
    end
  end

  def handle_cast({:resume, seq}, state) do
    state = state |> claim() |> drop_through(seq)
    for item <- :queue.to_list(state.buffer), do: state.sink.(wire(state.id, item))

    {:noreply, state}
  end

  @impl true
  def handle_info({:installing_line, line}, %{installing: %{} = installing} = state),
    do: {:noreply, %{state | installing: %{installing | line: line}}}

  def handle_info({ref, result}, %{installing: %{task: %{ref: ref}} = installing} = state) do
    Process.demonitor(ref, [:flush])
    state = %{state | installing: nil}

    # Nothing could be fetched: the person's own install, when there is one.
    result =
      with {:error, _} <- result,
           true <- installing.tool.program == state.spec.cmd,
           {:ok, path} <- find_executable(state.spec.cmd, state.env) do
        {:ok, path}
      else
        _ -> result
      end

    with {:ok, installed} <- result,
         {:ok, exe} <- resolve(state.spec.cmd, state.env, installing.tool, installed) do
      state = open(state, exe)
      state.sink.({:started, state.id, state.os_pid})
      state.sink.({:tools, LoopyardRunner.Tools.report()})
      {:noreply, write_held(state, installing.inputs)}
    else
      {:error, reason} -> {:stop, :normal, fail(state, reason)}
    end
  end

  def handle_info({:DOWN, ref, :process, _, reason}, %{installing: %{task: %{ref: ref}}} = state),
    do:
      {:stop, :normal,
       fail(%{state | installing: nil}, "the install stopped: #{inspect(reason)}")}

  def handle_info({:DOWN, ref, :process, _, _}, state) do
    helpers = MapSet.delete(state.tool_helpers, ref)

    if MapSet.member?(state.tool_helpers, ref) and MapSet.size(helpers) == 0 do
      # Allow normal replacement and shutdown to finish before warning.
      Process.send_after(self(), {:tools_lost, ref}, 3_000)
      {:noreply, %{state | tool_helpers: helpers, tools: ref}}
    else
      {:noreply, %{state | tool_helpers: helpers}}
    end
  end

  def handle_info({:tools_lost, ref}, %{tools: ref} = state),
    do: {:noreply, %{state | tools: false}}

  def handle_info({:tools_lost, _}, state), do: {:noreply, state}

  # --- from a keeper ---

  def handle_info({:tcp, conn, frame}, %{conn: conn} = state) do
    case state.keeper.decode(frame) do
      {:output, at, bytes} -> {:noreply, output(state, at, bytes)}
      {:taken, n} -> {:noreply, taken(state, n)}
      {:ended, status} -> {:noreply, if(state.exited, do: state, else: finish(state, status))}
      _ -> {:noreply, state}
    end
  end

  # The keeper is gone: so is the process (its guard ends it). Said as a
  # kill from outside, which it was.
  def handle_info({:tcp_closed, conn}, %{conn: conn} = state) do
    state = %{state | conn: nil}
    {:noreply, if(state.exited, do: state, else: finish(state, 137))}
  end

  def handle_info({:tcp_error, conn, _}, %{conn: conn} = state),
    do: handle_info({:tcp_closed, conn}, state)

  # Taken back and not yet spoken of by the mothership: counted each
  # minute the link is up; ten, and nobody wants it (an agent archived
  # while the runner was away), so it is ended.
  def handle_info(:claim, %{claimed: false, exited: false} = state) do
    unclaimed = if state.linked?.(), do: state.unclaimed + 1, else: state.unclaimed

    if unclaimed >= @claim_minutes do
      Logger.warning("runner: #{state.id} was kept, and nothing has asked for it; ending it")
      handle_cast(:stop, %{state | unclaimed: unclaimed})
    else
      Process.send_after(self(), :claim, state.claim_ms)
      {:noreply, %{state | unclaimed: unclaimed}}
    end
  end

  def handle_info(:claim, state), do: {:noreply, state}

  def handle_info({port, {:data, {:eol, _}}} = line, %{port: port, tools: :expected} = state) do
    # Start the grace period only after the CLI starts speaking. Installation
    # and startup can take much longer than the MCP handshake.
    ref = make_ref()
    Process.send_after(self(), {:tools_lost, ref}, 60_000)
    handle_info(line, %{state | tools: ref})
  end

  def handle_info({port, {:data, {:eol, chunk}}}, %{port: port} = state) do
    state =
      cond do
        state.dropping ->
          emit(%{state | dropping: false, partial: [], partial_size: 0}, {:line, too_long()})

        true ->
          line = IO.iodata_to_binary(Enum.reverse([chunk | state.partial]))
          emit(%{state | partial: [], partial_size: 0}, {:line, line})
      end

    {:noreply, %{state | last_output_at: System.system_time(:second)}}
  end

  def handle_info({port, {:data, {:noeol, _chunk}}}, %{port: port, dropping: true} = state),
    do: {:noreply, state}

  def handle_info({port, {:data, {:noeol, chunk}}}, %{port: port} = state) do
    size = state.partial_size + byte_size(chunk)

    if size > @max_line,
      do: {:noreply, %{state | dropping: true, partial: [], partial_size: 0}},
      else: {:noreply, %{state | partial: [chunk | state.partial], partial_size: size}}
  end

  def handle_info({port, {:exit_status, status}}, %{port: port, exited: false} = state),
    do: {:noreply, finish(state, status)}

  def handle_info(:kill, %{exited: false} = state) do
    OS.signal("KILL", OS.alive([state.os_pid | state.tree]))
    {:noreply, state}
  end

  def handle_info(:watch, %{exited: false, sample: nil} = state) do
    # A worker restart or a failed listing is not evidence the agent died.
    ref = :erlang.start_timer(30_000, self(), :sample)
    LoopyardRunner.TreeWatch.check(state.tree_watch, state.os_pid, state.tree, ref)
    {:noreply, %{state | sample: ref}}
  end

  def handle_info({:timeout, ref, :sample}, %{sample: ref, exited: false} = state) do
    handle_info({:tree, ref, :unavailable}, state)
  end

  def handle_info({:tree, ref, result}, %{sample: ref, exited: false} = state)
      when is_reference(ref) do
    Process.cancel_timer(ref)
    state = %{state | sample: nil}
    schedule_watch(if(state.stopping, do: @stopping_ms, else: state.tree_ms))

    cond do
      result == :unavailable ->
        {:noreply, state}

      match?({:running, _}, result) ->
        {:running, tree} = result
        {:noreply, %{state | tree: tree, orphan_looks: 0}}

      state.orphan_looks >= @orphan_looks ->
        # The root is long gone and the port still has not said so: something
        # outside the tree we know holds the pipe. Stop waiting for it.
        cond do
          state.conn -> state.keeper.quit(state.conn)
          Port.info(state.port) -> Port.close(state.port)
          true -> :ok
        end

        {:noreply, finish(state, -1)}

      true ->
        # The root is gone but the port is silent: what it started still holds
        # its output pipe. Ending those closes the pipe and the exit arrives.
        OS.signal("KILL", OS.alive(state.tree))
        {:noreply, %{state | orphan_looks: state.orphan_looks + 1}}
    end
  end

  def handle_info(:linger_over, state) do
    collected(state)
    {:stop, :normal, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp collected(%{conn: nil}), do: :ok

  defp collected(state) do
    File.rm(state.stderr)
    state.keeper.collected(state.conn)
  end

  # --- output from a keeper, by offset ---

  # Bytes from offset `at`: what was read already is passed over, and the
  # rest is cut into lines exactly as a runner before this one cut them.
  defp output(state, at, bytes) do
    size = byte_size(bytes)

    {state, bytes} =
      cond do
        at == state.read_off ->
          {state, bytes}

        at < state.read_off and at + size > state.read_off ->
          {state, binary_part(bytes, state.read_off - at, at + size - state.read_off)}

        at < state.read_off ->
          {state, ""}

        # Let go of in the keeper before this runner read it: cannot happen
        # while releases follow the mothership's acknowledgements. Said, and
        # the line in progress is not finished from the wrong bytes.
        true ->
          Logger.warning("runner: #{state.id} lost output #{state.read_off}..#{at}")
          {%{state | read_off: at, partial: [], partial_size: 0, dropping: true}, bytes}
      end

    seq = state.seq
    state = cut(state, bytes)

    state =
      if state.seq > seq do
        state = %{state | last_output_at: System.system_time(:second)}

        # As for a port: the minute for the Loopyard tools to connect
        # starts once the process has said something.
        if state.tools == :expected do
          ref = make_ref()
          Process.send_after(self(), {:tools_lost, ref}, 60_000)
          %{state | tools: ref}
        else
          state
        end
      else
        state
      end

    release(state, nil)
  end

  defp cut(state, ""), do: state

  defp cut(state, bytes) do
    case :binary.split(bytes, "\n") do
      [rest] ->
        read_off = state.read_off + byte_size(rest)
        size = state.partial_size + byte_size(rest)

        cond do
          state.dropping ->
            %{state | read_off: read_off}

          size > @max_line ->
            %{state | read_off: read_off, dropping: true, partial: [], partial_size: 0}

          true ->
            %{state | read_off: read_off, partial: [rest | state.partial], partial_size: size}
        end

      [line, rest] ->
        upto = state.read_off + byte_size(line) + 1
        long? = state.dropping or state.partial_size + byte_size(line) > @max_line

        whole =
          if long?,
            do: too_long(),
            else: IO.iodata_to_binary(Enum.reverse([line | state.partial]))

        state = %{state | read_off: upto, dropping: false, partial: [], partial_size: 0}
        cut(emit(state, {:line, whole}, upto), rest)
    end
  end

  defp taken(state, n) do
    state.sink.({:taken, state.id, n})
    %{state | taken: max(state.taken, n)}
  end

  defp linked? do
    LoopyardRunner.Link.up?()
  catch
    :exit, _ -> false
  end

  @doc """
  End the process `pid` holds through its keeper, now: the machine was
  removed, or its runner is being taken off. A port is left to the
  runner's own stop.
  """
  def end_kept(pid) do
    GenServer.call(pid, :end_kept, 10_000)
  catch
    :exit, _ -> :ok
  end

  defp claim(%{claimed: true} = state), do: state
  defp claim(state), do: %{state | claimed: true}

  defp fail(state, reason) do
    Registry.unregister(LoopyardRunner.Registry, {:in, state.id})
    Registry.update_value(LoopyardRunner.Registry, state.id, fn _ -> :ended end)
    File.rm(state.stderr)
    state.sink.({:start_failed, state.id, String.replace_invalid(reason, "?")})
    %{state | exited: true}
  end

  defp write_held(state, inputs) do
    inputs
    |> Enum.sort()
    |> Enum.reduce(state, fn {n, data}, state ->
      {:noreply, state} = handle_cast({:input, n, data}, state)
      state
    end)
  end

  # Align periodic scans across agents. One listing covers all agents
  # on the same cadence, including those started minutes apart.
  defp schedule_watch(@tree_ms) do
    delay = @tree_ms - Integer.mod(System.monotonic_time(:millisecond), @tree_ms)
    Process.send_after(self(), :watch, max(100, delay))
  end

  defp schedule_watch(ms), do: Process.send_after(self(), :watch, ms)

  @impl true
  def terminate(_reason, %{installing: %{task: task}}) do
    Task.shutdown(task, :brutal_kill)
    :ok
  end

  # The runner is stopping (a switch, a restart): a keeper is let go of,
  # and keeps the process for the next runner. Anything else (this server
  # crashed) ends it, as the runner always did.
  def terminate(reason, %{exited: false, conn: conn} = state) when conn != nil do
    if reason in [:normal, :shutdown] or match?({:shutdown, _}, reason),
      do: :gen_tcp.close(conn),
      else: state.keeper.quit(conn)

    :ok
  end

  def terminate(_reason, %{exited: false} = state) do
    # The runner itself is going down: don't leave the tree behind.
    OS.signal("KILL", OS.remaining(OS.tree_snapshot(), state.os_pid, [state.os_pid | state.tree]))
    :ok
  end

  def terminate(_reason, %{conn: conn}) when conn != nil do
    :gen_tcp.close(conn)
    :ok
  end

  def terminate(_reason, _state), do: :ok

  # The process is over: whatever it started and left behind goes with it
  # (scoped to its own tree; nothing else on the machine is touched), and its
  # exit becomes the last numbered item.
  defp finish(state, status) do
    Registry.update_value(LoopyardRunner.Registry, state.id, fn _ -> :ended end)
    OS.signal("KILL", OS.remaining(OS.tree_snapshot(), state.os_pid, state.tree))
    Registry.unregister(LoopyardRunner.Registry, {:in, state.id})

    state = emit(state, {:exit, status, stderr_tail(state.stderr)})
    # A runner that starts again before this end is passed on reads its
    # tail again: the file goes with the keeper's end.
    unless state.conn, do: File.rm(state.stderr)
    LoopyardRunner.Ports.proc_ended(state.id)
    Process.send_after(self(), :linger_over, @linger_ms)
    %{state | exited: true, tree: []}
  end

  # --- output bookkeeping ---

  # `upto`: the offset just past the bytes this item was cut from, for a
  # process a keeper holds (nil for an exit, and for a port).
  defp emit(state, body, upto \\ nil) do
    seq = state.seq + 1
    item = {seq, body, upto}
    state.sink.(wire(state.id, item))

    %{
      state
      | seq: seq,
        buffer: :queue.in(item, state.buffer),
        buffered: state.buffered + size(body)
    }
    |> trim()
  end

  defp wire(id, {seq, {:line, line}, _upto}), do: {:output, id, seq, line}
  defp wire(id, {seq, {:exit, status, tail}, _upto}), do: {:exited, id, seq, status, tail}

  defp size({:line, line}), do: byte_size(line)
  defp size({:exit, _status, tail}), do: byte_size(tail)

  defp drop_through(state, seq) do
    {buffer, freed, upto} = drop(state.buffer, seq, 0, nil)

    %{state | buffer: buffer, buffered: state.buffered - freed, acked: max(state.acked, seq)}
    |> release(upto)
  end

  defp drop(queue, seq, freed, upto) do
    case :queue.peek(queue) do
      {:value, {s, body, at}} when s <= seq ->
        drop(:queue.drop(queue), seq, freed + size(body), at || upto)

      _ ->
        {queue, freed, upto}
    end
  end

  # What the mothership has stored is let go of in the keeper too, with
  # the number of the last line it holds: the next runner starts there.
  # While a line too long to keep is being passed over and nothing waits,
  # what was passed over is let go of as well, so the keeper never holds
  # more of it than it must.
  defp release(%{conn: nil} = state, _upto), do: state

  defp release(state, upto) do
    upto =
      if state.dropping and :queue.is_empty(state.buffer) and state.acked >= state.seq,
        do: state.read_off,
        else: upto

    if is_integer(upto) and upto > state.released do
      state.keeper.release(state.conn, upto, cookie(state, upto))
      %{state | released: upto}
    else
      state
    end
  end

  # Version 1: the number of the last line before the offset, and whether
  # the bytes from there on belong to a line being passed over.
  defp cookie(state, upto) do
    dropping = if state.dropping and upto == state.read_off, do: 1, else: 0
    <<1, last_line(state, upto)::64, dropping>>
  end

  defp last_line(state, upto) do
    if upto == state.read_off and :queue.is_empty(state.buffer),
      do: state.seq,
      else: state.acked
  end

  defp uncookie(<<1, seq::64, dropping, _::binary>>), do: {seq, dropping == 1}
  defp uncookie(_), do: {0, false}

  # Nobody acknowledged for a very long time and the buffer is full: let the
  # oldest lines go. The mothership sees the gap as a jump in `seq`.
  defp trim(%{buffered: buffered} = state) when buffered > @max_buffer do
    case :queue.out(state.buffer) do
      {{:value, {_seq, {:exit, _, _}, _} = item}, rest} ->
        %{state | buffer: :queue.in_r(item, rest)}

      {{:value, {_seq, body, _}}, rest} ->
        trim(%{state | buffer: rest, buffered: buffered - size(body)})

      {:empty, _} ->
        state
    end
  end

  defp trim(state), do: state

  @doc "What stands for a line too long to send."
  def too_long,
    do:
      ~s({"type":"loopyard","subtype":"line_dropped","reason":"line exceeded #{@max_line} bytes"})

  # Text, as the mothership shows it: the last 4,000 bytes, starting on a
  # character, with anything that is not UTF-8 replaced.
  @doc false
  def stderr_tail(path) do
    case File.read(path) do
      {:ok, data} when byte_size(data) > 4_000 ->
        data |> binary_part(byte_size(data) - 4_000, 4_000) |> whole_char() |> text()

      {:ok, data} ->
        text(data)

      _ ->
        ""
    end
  end

  # Up to three bytes that continue a character cut in two.
  defp whole_char(<<0b10::2, _::6, rest::binary>> = data) when byte_size(data) > 4_000 - 3,
    do: whole_char(rest)

  defp whole_char(data), do: data

  defp text(data), do: String.replace_invalid(data, "?")

  # A folder that is not there yet is a new project: it is made.
  defp folder(cwd) do
    case File.mkdir_p(cwd) do
      :ok -> :ok
      {:error, reason} -> {:error, "cannot use #{cwd}: #{:file.format_error(reason)}"}
    end
  end

  # --- environment ---

  defp child_env(spec_env, stderr) do
    System.get_env()
    |> Map.take(@passthrough)
    |> Map.put("PATH", OS.path())
    |> Map.merge(spec_env)
    |> Map.put("LOOPYARD_STDERR", stderr)
  end

  defp port_env(env) do
    unset =
      for {key, _} <- System.get_env(),
          not Map.has_key?(env, key),
          do: {String.to_charlist(key), false}

    unset ++ for {key, value} <- env, do: {String.to_charlist(key), String.to_charlist(value)}
  end

  defp find_executable(cmd, env) do
    found =
      if String.contains?(cmd, "/"),
        do: if(File.regular?(cmd), do: cmd),
        else:
          env["PATH"]
          |> String.split(":", trim: true)
          |> Enum.map(&Path.join(&1, cmd))
          |> Enum.find(&File.regular?/1)

    if found, do: {:ok, found}, else: {:error, "#{cmd} is not installed on this machine"}
  end

  # A coding agent Loopyard installs may be where its installer put it
  # rather than on the PATH (a version kept in Loopyard's own folder).
  # A coding agent by its bare name is the newest of Loopyard's own builds
  # that has not failed here (`LoopyardRunner.Tools.find/2`), before the PATH.
  defp resolve(cmd, env, tool \\ nil, installed \\ nil) do
    cond do
      tool && tool.program == cmd && is_binary(installed) ->
        {:ok, installed}

      not String.contains?(cmd, "/") and LoopyardRunner.Tools.program(cmd) != nil ->
        case LoopyardRunner.Tools.find(cmd) do
          nil -> find_executable(cmd, env)
          exe -> {:ok, exe}
        end

      true ->
        find_executable(cmd, env)
    end
  end

  defp safe_name(id), do: String.replace(id, ~r/[^A-Za-z0-9_.-]/, "_")
end
