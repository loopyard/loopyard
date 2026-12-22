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
  """
  use GenServer, restart: :temporary

  alias LoopyardRunner.OS

  # How the port chunks lines; longer lines arrive as `:noeol` pieces.
  @chunk 1_048_576
  # A single line larger than this is dropped and replaced by a marker.
  @max_line 48_000_000
  # Unacknowledged output kept in memory; past it the oldest lines go.
  @max_buffer 128_000_000
  # Between the polite signal and the kill.
  @grace_ms 5_000
  # How long an exited process waits for its exit to be acknowledged.
  @linger_ms :timer.minutes(60)
  # How often the process tree is looked at, and how often while stopping.
  @tree_ms 3_000
  @stopping_ms 200
  # Looks after the root is gone before giving up on the port saying so.
  @orphan_looks 5

  # The base environment a process starts from. Everything else the runner
  # itself holds is unset, so a stray ANTHROPIC_API_KEY on the machine can't
  # change who pays, and nothing of the runner's own leaks in.
  @passthrough ~w(HOME USER LOGNAME LANG LC_ALL SHELL TMPDIR TERM)

  def start_link({id, spec, opts}),
    do: GenServer.start_link(__MODULE__, {id, spec, opts}, name: via(id))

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
      last_output_at: nil
    }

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

  defp start_failed(stderr, reason) do
    File.rm(stderr)
    {:stop, {:shutdown, {:start_failed, reason}}}
  end

  defp open(state, exe) do
    spec = state.spec

    # Which version of a coding agent this is, first, so an agent that
    # ends before saying so is still known by it.
    with {program, version} <- LoopyardRunner.Tools.version_of(exe),
         do: File.write(state.stderr, "Running #{program} #{version}.\n", [:append])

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
              nil -> LoopyardRunner.Tools.ensure(tool.program, nil, say)
              {_version, path} -> {:ok, path}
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
      "children" => length(state.tree)
    }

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
    {:noreply, state}
  end

  def handle_cast(:stop, %{exited: true} = state), do: {:noreply, state}
  def handle_cast(:stop, %{stopping: true} = state), do: {:noreply, state}

  # Stopped before it ran: the install is let go and the end is said, as
  # for any process.
  def handle_cast(:stop, %{installing: %{task: task}} = state) do
    Task.shutdown(task, :brutal_kill)
    {:noreply, finish(%{state | installing: nil}, 143)}
  end

  def handle_cast(:stop, state) do
    tree = Enum.uniq(OS.descendants(state.os_pid) ++ state.tree)
    OS.signal("TERM", [state.os_pid])
    Process.send_after(self(), :kill, @grace_ms)
    Process.send_after(self(), :watch, @stopping_ms)
    if state.sample, do: Process.cancel_timer(state.sample)
    {:noreply, %{state | stopping: true, tree: tree, sample: nil}}
  end

  def handle_cast({:ack, seq}, state) do
    state = drop_through(state, seq)

    if state.exited and state.acked >= state.seq,
      do: {:stop, :normal, state},
      else: {:noreply, state}
  end

  def handle_cast({:resume, seq}, state) do
    state = drop_through(state, seq)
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
        if Port.info(state.port), do: Port.close(state.port)
        {:noreply, finish(state, -1)}

      true ->
        # The root is gone but the port is silent: what it started still holds
        # its output pipe. Ending those closes the pipe and the exit arrives.
        OS.signal("KILL", OS.alive(state.tree))
        {:noreply, %{state | orphan_looks: state.orphan_looks + 1}}
    end
  end

  def handle_info(:linger_over, state), do: {:stop, :normal, state}
  def handle_info(_other, state), do: {:noreply, state}

  defp fail(state, reason) do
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

  def terminate(_reason, %{exited: false} = state) do
    # The runner itself is going down: don't leave the tree behind.
    OS.signal("KILL", OS.remaining(OS.tree_snapshot(), state.os_pid, [state.os_pid | state.tree]))
    :ok
  end

  def terminate(_reason, _state), do: :ok

  # The process is over: whatever it started and left behind goes with it
  # (scoped to its own tree; nothing else on the machine is touched), and its
  # exit becomes the last numbered item.
  defp finish(state, status) do
    Registry.update_value(LoopyardRunner.Registry, state.id, fn _ -> :ended end)
    OS.signal("KILL", OS.remaining(OS.tree_snapshot(), state.os_pid, state.tree))

    state = emit(state, {:exit, status, stderr_tail(state.stderr)})
    File.rm(state.stderr)
    LoopyardRunner.Ports.proc_ended(state.id)
    Process.send_after(self(), :linger_over, @linger_ms)
    %{state | exited: true, tree: []}
  end

  # --- output bookkeeping ---

  defp emit(state, body) do
    seq = state.seq + 1
    item = {seq, body}
    state.sink.(wire(state.id, item))

    %{
      state
      | seq: seq,
        buffer: :queue.in(item, state.buffer),
        buffered: state.buffered + size(body)
    }
    |> trim()
  end

  defp wire(id, {seq, {:line, line}}), do: {:output, id, seq, line}
  defp wire(id, {seq, {:exit, status, tail}}), do: {:exited, id, seq, status, tail}

  defp size({:line, line}), do: byte_size(line)
  defp size({:exit, _status, tail}), do: byte_size(tail)

  defp drop_through(state, seq) do
    {buffer, freed} = drop(state.buffer, seq, 0)
    %{state | buffer: buffer, buffered: state.buffered - freed, acked: max(state.acked, seq)}
  end

  defp drop(queue, seq, freed) do
    case :queue.peek(queue) do
      {:value, {s, body}} when s <= seq -> drop(:queue.drop(queue), seq, freed + size(body))
      _ -> {queue, freed}
    end
  end

  # Nobody acknowledged for a very long time and the buffer is full: let the
  # oldest lines go. The mothership sees the gap as a jump in `seq`.
  defp trim(%{buffered: buffered} = state) when buffered > @max_buffer do
    case :queue.out(state.buffer) do
      {{:value, {_seq, {:exit, _, _}} = item}, rest} ->
        %{state | buffer: :queue.in_r(item, rest)}

      {{:value, {_seq, body}}, rest} ->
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
