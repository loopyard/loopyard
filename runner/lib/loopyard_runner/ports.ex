defmodule LoopyardRunner.Ports do
  @moduledoc """
  The ports this runner's processes serve, and the connections to them that
  the mothership carries over the link.

  A process registers a port through its Loopyard tools (`LoopyardRunner.MCP`),
  which ask this runner over a socket file in its home, `ports.sock`, that
  only its own user can open. The runner checks the asker is part of the
  process it names (a descendant of it, by the peer's process id), so one
  agent cannot register ports for another. It tells the mothership
  (`port_opened`, `port_closed`, and the whole list as `ports` after every
  `hello`), and the mothership answers with the addresses it serves the port
  at (`port_ready`).

  When someone connects to one of those, the mothership opens a Tether
  stream on the link for `{:port, proc, port}` (`carry/2`, from
  `LoopyardRunner.Link.Handler.handle_stream/2`), and this runner dials the
  port on its own loopback, never anywhere else, and only a port that
  process registered (`LoopyardRunner.Forward` carries it). A process has
  at most 16 ports, a port at most 32 connections at once, and a process's
  ports close when it ends, and their connections with them.

  A dev server often outlives the process that registered it: an agent
  started again (a new version of its CLI, a restart) is the same agent
  serving the same thing. So the ports a process had as it ended are
  remembered for its agent (`agent.N`, the same `agent`), and its next
  process has them again (`proc_started/1`) where the very same program
  still listens there; `"again"` in the port's info says so. One the agent
  closed, or whose server is gone or is another program, is not.

  The ports registered are kept on disk too (`ports.term` beside the
  socket file, 0600), so a process that outlives its runner in a keeper
  (`LoopyardRunner.Keeper`) still has them when the runner starts again
  and takes it back; one for a process not taken back is forgotten. The
  connections carried at that moment are cut, as a dropped link cuts them.

  The same socket carries a process's proposals (`propose`): something its
  Claude asks the person to allow, through the mothership (`Loopyard.Actions`).
  The asker waits, without limit, until the mothership answers (`proposed`);
  what is still unanswered is said again after every `hello`.
  """
  use GenServer
  require Logger

  alias LoopyardRunner.{Forward, OS, Proc}

  @max_ports 16
  # Half of what a link carries (`Loopyard.Wire.Shapes.max_streams/0`), so one
  # port cannot keep moves, terminals and the other ports from it.
  @max_conns 32
  # How long `open` waits for the mothership's addresses.
  @answer_ms 5_000

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "The socket file a runner with `home` listens on for its processes' Loopyard tools."
  def socket(home), do: Path.join(home, "ports.sock")

  @doc """
  Register `port` (with an optional `name`) for process `proc`, with what
  listens there as far as this machine can tell (looked up here, in the
  caller, so the runner is not held up by it). Answers `{:ok, text}` or
  `{:error, text}`, words for whoever asked.
  """
  def open(proc, port, name),
    do: call({:open, proc, port, name, OS.listener(port)}, @answer_ms + 5_000)

  def close(proc, port), do: call({:close, proc, port})

  @doc """
  Ask the mothership on behalf of process `proc` (a plain map), and wait for
  its answer, however long the person takes: `{:ok, text}` or `{:error, text}`.
  """
  def propose(proc, request), do: call({:propose, proc, request}, :infinity)

  @doc "The mothership's answer to a proposal."
  def proposed(proc, ref, reply), do: GenServer.cast(__MODULE__, {:proposed, proc, ref, reply})

  @doc "Every proposal not yet answered, as `propose` messages, for after `hello`."
  def proposals do
    GenServer.call(__MODULE__, :proposals, 2_000)
  catch
    :exit, _ -> []
  end

  def list(proc), do: call({:list, proc})

  @doc "`{proc, port, info}` for every port, for the mothership after `hello`."
  def rows do
    GenServer.call(__MODULE__, :rows, 2_000)
  catch
    :exit, _ -> []
  end

  @doc "Process `proc` ended: its ports close."
  def proc_ended(proc), do: GenServer.cast(__MODULE__, {:proc_ended, proc})

  @doc """
  Process `proc` started: the ports its agent's last process had are its
  own, where the same program still listens (looked up away from here, as
  it takes a moment).
  """
  def proc_started(proc), do: GenServer.cast(__MODULE__, {:proc_started, proc})

  @doc "The mothership serves a port at `urls`, or will not."
  def ready(proc, port, urls), do: GenServer.cast(__MODULE__, {:answer, proc, port, {:ok, urls}})

  def refused(proc, port, why),
    do: GenServer.cast(__MODULE__, {:answer, proc, port, {:error, why}})

  @doc """
  The mothership opened a stream for a connection to `port` of `proc`
  (`LoopyardRunner.Link.Handler.handle_stream/2`), in the process that is
  to carry it: what Tether is to answer. Accepted only for a port that
  process registered, below its share of connections, and only once the
  port answers on this machine's own loopback: `{:refuse, :not_open}`,
  `{:refuse, :busy}` or `{:refuse, :closed}` otherwise.
  """
  def carry(proc, port) do
    with :ok <- GenServer.call(__MODULE__, {:carry, proc, port}),
         {:ok, socket} <- dial(port) do
      {:accept, fn stream -> Forward.both(socket, stream) end}
    else
      {:error, :closed} -> {:refuse, :closed}
      {:error, why} -> {:refuse, why}
    end
  catch
    :exit, _ -> {:refuse, :not_open}
  end

  @doc """
  A connection to `port` on this machine's own loopback (127.0.0.1, then
  ::1), and nowhere else: `{:ok, socket}` opened as `Forward` carries one,
  or `{:error, :closed}`. Also how a named machine port is reached
  (`LoopyardRunner.MachinePort`).
  """
  def dial(port) do
    Enum.find_value([{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}], {:error, :closed}, fn ip ->
      family = if tuple_size(ip) == 8, do: [:inet6], else: []

      case :gen_tcp.connect(ip, port, family ++ Forward.options(), 5_000) do
        {:ok, socket} -> {:ok, socket}
        {:error, _} -> nil
      end
    end)
  end

  defp call(request, timeout \\ 5_000) do
    GenServer.call(__MODULE__, request, timeout)
  catch
    :exit, _ -> {:error, "This runner is not taking ports right now."}
  end

  # --- server ---

  @impl true
  def init(opts) do
    # The socket file's acceptor is linked to this process.
    Process.flag(:trap_exit, true)

    state = %{
      sink: Keyword.get(opts, :sink, &LoopyardRunner.Link.push/1),
      ports: %{},
      watched: %{},
      waiting: %{},
      # Proposals waiting for the mothership: ref => %{proc, request, from}.
      asks: %{},
      # The processes carrying a connection: pid => {proc, port}, each
      # monitored, so one that ends is forgotten.
      carrying: %{},
      # What each agent's last process had open as it ended: agent =>
      # %{port => info}.
      left: %{},
      listener: nil,
      kept: nil
    }

    path = Keyword.get(opts, :path, socket(LoopyardRunner.state_dir()))
    state = recall(%{state | kept: Path.join(Path.dirname(path), "ports.term")})
    owns? = Keyword.get(opts, :owns?, &owns?/2)

    case listen(path) do
      {:ok, listener} ->
        me = self()
        spawn_link(fn -> accept(listener, me, owns?) end)
        {:ok, %{state | listener: listener}}

      {:error, reason} ->
        # Ports are an extra: a runner that cannot offer them still runs agents.
        Logger.warning("runner: no Loopyard tools for agents (#{path}: #{inspect(reason)})")
        {:ok, state}
    end
  end

  @impl true
  def handle_call({:open, proc, port, name, info}, from, state) do
    mine = Map.get(state.ports, proc, %{})

    cond do
      Proc.os_pid(proc) == nil ->
        {:reply, {:error, "That process is not running here."}, state}

      not is_map_key(mine, port) and map_size(mine) >= @max_ports ->
        {:reply,
         {:error,
          "This agent already has #{@max_ports} ports open. Close one it no longer needs first."},
         state}

      true ->
        info = if name, do: Map.put(info, "name", name), else: info
        entry = %{info: info, urls: Map.get(mine, port, %{urls: nil}).urls}

        state =
          state |> put_in([:ports, proc], Map.put(mine, port, entry)) |> watch(proc) |> keep()

        state.sink.({:port_opened, proc, port, info})
        Process.send_after(self(), {:no_answer, proc, port}, @answer_ms)

        {:noreply,
         %{state | waiting: Map.update(state.waiting, {proc, port}, [from], &[from | &1])}}
    end
  end

  def handle_call({:close, proc, port}, _from, state) do
    if get_in(state.ports, [proc, port]),
      do: {:reply, {:ok, "Port #{port} is closed in Loopyard."}, drop(state, proc, port)},
      else: {:reply, {:error, "Port #{port} was not open in Loopyard."}, state}
  end

  def handle_call({:list, proc}, _from, state) do
    text =
      case Map.get(state.ports, proc, %{}) |> Enum.sort() do
        [] ->
          "No ports are open in Loopyard for this agent."

        ports ->
          Enum.map_join(ports, "\n", fn {port, entry} ->
            "#{port}#{named(entry.info)}: #{served(entry.urls)}"
          end)
      end

    {:reply, {:ok, text}, state}
  end

  def handle_call({:propose, proc, request}, from, state) do
    if Proc.os_pid(proc) == nil do
      {:reply, {:error, "That process is not running here."}, state}
    else
      ref = Base.url_encode64(:crypto.strong_rand_bytes(12), padding: false)
      state.sink.({:propose, proc, ref, request})
      state = watch(state, proc)
      # A disconnected server may outlive the client. Read-only lookups
      # have no human deadline and must not accumulate in the replay list.
      if request["kind"] in ["agents", "list", "health"] do
        Process.send_after(self(), {:lookup_expired, ref}, 25_000)
      end

      # Whoever asked (the tools' connection) may go first: its ask goes
      # with it, so a switch never waits on an answer nobody can take.
      mon = Process.monitor(elem(from, 0))

      {:noreply, put_in(state.asks[ref], %{proc: proc, request: request, from: from, mon: mon})}
    end
  end

  def handle_call(:proposals, _from, state) do
    {:reply, for({ref, a} <- state.asks, do: {:propose, a.proc, ref, a.request}), state}
  end

  def handle_call(:rows, _from, state) do
    rows = for {proc, ports} <- state.ports, {port, entry} <- ports, do: {proc, port, entry.info}
    {:reply, rows, state}
  end

  def handle_call({:carry, proc, port}, {pid, _tag}, state) do
    open = Enum.count(state.carrying, fn {_, held} -> held == {proc, port} end)

    cond do
      get_in(state.ports, [proc, port]) == nil ->
        {:reply, {:error, :not_open}, state}

      open >= @max_conns ->
        {:reply, {:error, :busy}, state}

      true ->
        Process.monitor(pid)
        {:reply, :ok, put_in(state.carrying[pid], {proc, port})}
    end
  end

  @impl true
  def handle_cast({:proc_ended, proc}, state), do: {:noreply, drop_proc(state, proc)}

  def handle_cast({:proc_started, proc}, state) do
    {left, rest} = Map.pop(state.left, agent(proc), %{})

    for {port, info} <- left do
      spawn(fn ->
        if same_server?(info, OS.listener(port)),
          do: GenServer.cast(__MODULE__, {:again, proc, port, info})
      end)
    end

    {:noreply, %{state | left: rest}}
  end

  def handle_cast({:again, proc, port, info}, state) do
    mine = Map.get(state.ports, proc, %{})

    # Not one registered since by the new process itself, which said more.
    if Proc.os_pid(proc) != nil and not is_map_key(mine, port) and map_size(mine) < @max_ports do
      info = Map.put(info, "again", true)
      mine = Map.put(mine, port, %{info: info, urls: nil})
      state = state |> put_in([:ports, proc], mine) |> watch(proc) |> keep()
      state.sink.({:port_opened, proc, port, info})
      {:noreply, state}
    else
      {:noreply, state}
    end
  end

  def handle_cast({:answer, proc, port, answer}, state) do
    state =
      case {answer, get_in(state.ports, [proc, port])} do
        {{:ok, urls}, %{} = entry} -> keep(put_in(state.ports[proc][port], %{entry | urls: urls}))
        _ -> state
      end

    {:noreply, answer(state, proc, port, words(port, answer))}
  end

  def handle_cast({:proposed, proc, ref, reply}, state) do
    case state.asks[ref] do
      %{proc: ^proc, from: from} ->
        GenServer.reply(from, reply)
        {:noreply, %{state | asks: Map.delete(state.asks, ref)}}

      _ ->
        {:noreply, state}
    end
  end

  @impl true
  def handle_info({:lookup_expired, ref}, state) do
    case Map.pop(state.asks, ref) do
      {nil, _} ->
        {:noreply, state}

      {%{from: from}, asks} ->
        GenServer.reply(from, {:error, "Loopyard is reconnecting. Try the lookup again."})
        {:noreply, %{state | asks: asks}}
    end
  end

  def handle_info({:no_answer, proc, port}, state) do
    text =
      "Port #{port} is registered with Loopyard and listed on its Ports page. " <>
        "Loopyard has not said its address yet; list_ports will show it once it has."

    {:noreply, answer(state, proc, port, {:ok, text})}
  end

  def handle_info({:DOWN, ref, :process, pid, reason}, state) do
    case Enum.find(state.asks, fn {_ref, a} -> a[:mon] == ref end) do
      {ask, _} -> {:noreply, %{state | asks: Map.delete(state.asks, ask)}}
      nil -> down(ref, pid, reason, state)
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp down(ref, pid, _reason, state) do
    case Enum.find(state.watched, fn {_proc, watched} -> watched == ref end) do
      {proc, _} -> {:noreply, drop_proc(state, proc)}
      nil -> {:noreply, %{state | carrying: Map.delete(state.carrying, pid)}}
    end
  end

  # --- keeping track ---

  # A process's ports also go if its server ends some other way than through
  # `proc_ended` (its exit is what usually says so).
  defp watch(state, proc) do
    case {state.watched[proc], Registry.lookup(LoopyardRunner.Registry, proc)} do
      {nil, [{pid, _}]} -> put_in(state.watched[proc], Process.monitor(pid))
      _ -> state
    end
  end

  defp drop_proc(state, proc) do
    if ref = state.watched[proc], do: Process.demonitor(ref, [:flush])
    {gone, asks} = Enum.split_with(state.asks, fn {_ref, a} -> a.proc == proc end)
    for {_ref, a} <- gone, do: GenServer.reply(a.from, {:error, "The process ended."})
    state = %{state | watched: Map.delete(state.watched, proc), asks: Map.new(asks)}
    state = leave(state, proc)

    state.ports
    |> Map.get(proc, %{})
    |> Map.keys()
    |> Enum.reduce(state, &drop(&2, proc, &1))
  end

  defp leave(state, proc) do
    case Map.get(state.ports, proc, %{}) do
      none when none == %{} -> state
      mine -> put_in(state.left[agent(proc)], Map.new(mine, fn {p, e} -> {p, e.info} end))
    end
  end

  defp agent(proc), do: proc |> String.split(".") |> hd()

  # Only when both looks could tell, and by its process id: another program
  # that took the port since is not what the agent registered.
  defp same_server?(%{"pid" => pid}, %{"pid" => pid}) when is_integer(pid), do: true
  defp same_server?(_was, _now), do: false

  defp drop(state, proc, port) do
    # Its connections end with it: each carrier's stream is reset as its
    # owner goes.
    {gone, kept} = Enum.split_with(state.carrying, fn {_, held} -> held == {proc, port} end)
    for {pid, _} <- gone, do: Process.exit(pid, :kill)

    state.sink.({:port_closed, proc, port})
    mine = state.ports |> Map.get(proc, %{}) |> Map.delete(port)

    ports =
      if mine == %{}, do: Map.delete(state.ports, proc), else: Map.put(state.ports, proc, mine)

    keep(%{state | ports: ports, carrying: Map.new(kept)})
  end

  # The ports, on disk, for the next start of this runner.
  defp keep(%{kept: nil} = state), do: state

  defp keep(state) do
    part = state.kept <> ".part"
    File.rm(part)

    with :ok <- File.write(part, :erlang.term_to_binary(state.ports), [:exclusive]),
         :ok <- File.chmod(part, 0o600),
         do: File.rename(part, state.kept)

    state
  end

  # Those of processes running here now: taken back from their keepers
  # before this started (`LoopyardRunner.Procs.adopt/1`).
  defp recall(state) do
    ports =
      with {:ok, %File.Stat{type: :regular}} <- File.lstat(state.kept),
           {:ok, bytes} <- File.read(state.kept),
           %{} = ports <- :erlang.binary_to_term(bytes, [:safe]) do
        for {proc, mine} when is_binary(proc) and is_map(mine) <- ports,
            Proc.os_pid(proc) != nil,
            into: %{},
            do: {proc, mine}
      else
        _ -> %{}
      end

    Enum.reduce(Map.keys(ports), %{state | ports: ports}, &watch(&2, &1))
  rescue
    _ -> state
  end

  defp answer(state, proc, port, reply) do
    {waiting, rest} = Map.pop(state.waiting, {proc, port}, [])
    for from <- waiting, do: GenServer.reply(from, reply)
    %{state | waiting: rest}
  end

  defp words(port, {:ok, []}), do: {:ok, "Port #{port} is registered with Loopyard."}

  defp words(port, {:ok, urls}),
    do:
      {:ok,
       "Loopyard serves port #{port} at #{Enum.join(urls, " or ")}, behind its sign-in: " <>
         "the address opens it only for people signed in to Loopyard. The person opens it " <>
         "from Loopyard, on this agent's page or the Ports page, in Loopyard or in their own " <>
         "browser. Tell them it is there and what it is."}

  defp words(port, {:error, why}), do: {:error, "Loopyard will not serve port #{port}: #{why}"}

  defp named(%{"name" => name}) when is_binary(name), do: " (#{name})"
  defp named(_), do: ""

  defp served(nil), do: "registered, address not known yet"
  defp served([]), do: "registered"
  defp served(urls), do: Enum.join(urls, " or ")

  # --- the socket the Loopyard tools ask on ---

  defp listen(path) do
    File.mkdir_p!(Path.dirname(path))
    File.chmod(Path.dirname(path), 0o700)
    File.rm(path)

    with {:ok, listener} <-
           :gen_tcp.listen(0, [:binary, ifaddr: {:local, path}, active: false, packet: 4]),
         :ok <- File.chmod(path, 0o600) do
      {:ok, listener}
    end
  end

  defp accept(listener, ports, owns?) do
    case :gen_tcp.accept(listener) do
      {:ok, client} ->
        pid = spawn(fn -> serve(client, owns?) end)
        :gen_tcp.controlling_process(client, pid)
        send(pid, :go)
        accept(listener, ports, owns?)

      {:error, _closed} ->
        :ok
    end
  end

  defp serve(client, owns?) do
    receive do
      :go -> :ok
    after
      1_000 -> :ok
    end

    with {:ok, bin} <- :gen_tcp.recv(client, 0, 5_000),
         {:ok, request} <- request(bin) do
      reply =
        case OS.peer_pid(client) do
          {:ok, peer} -> handle(request, peer, owns?)
          :error -> {:error, "This runner cannot tell which process is asking on this system."}
        end

      reply =
        case reply do
          {:propose_wait, proc, request} -> await_answer(client, proc, request)
          other -> other
        end

      case reply do
        :closed ->
          :ok

        :watch_tools ->
          # The socket worker ends on EOF, even if the helper crashed.
          :inet.setopts(client, packet: :raw)
          :gen_tcp.recv(client, 1, :infinity)

        _ ->
          :gen_tcp.send(client, :erlang.term_to_binary(reply))
      end
    end

    :gen_tcp.close(client)
  end

  # A proposal waits for a person, maybe for hours. Its tools' connection
  # closing meanwhile (the agent's process gone, its tools restarted) ends
  # the wait, and with it the ask (`handle_info/2`'s monitor): a runner
  # switch never waits on an answer nobody can take.
  defp await_answer(client, proc, request) do
    me = self()
    {pid, mref} = spawn_monitor(fn -> send(me, {:answer, self(), propose(proc, request)}) end)
    :inet.setopts(client, active: :once)
    awaiting(client, pid, mref)
  end

  defp awaiting(client, pid, mref) do
    receive do
      {:answer, ^pid, reply} ->
        Process.demonitor(mref, [:flush])
        :inet.setopts(client, active: false)
        reply

      {:tcp_closed, ^client} ->
        Process.exit(pid, :kill)
        :closed

      {:tcp, ^client, _} ->
        :inet.setopts(client, active: :once)
        awaiting(client, pid, mref)

      {:DOWN, ^mref, :process, ^pid, _} ->
        {:error, "This runner is not taking ports right now."}
    end
  end

  @doc false
  def request(bin) do
    case :erlang.binary_to_term(bin, [:safe]) do
      {:open, proc, port, name} = r
      when is_binary(proc) and is_integer(port) and (is_binary(name) or is_nil(name)) ->
        {:ok, r}

      {:close, proc, port} = r when is_binary(proc) and is_integer(port) ->
        {:ok, r}

      {:watch_tools, proc} = r when is_binary(proc) ->
        {:ok, r}

      {:list, proc} = r when is_binary(proc) ->
        {:ok, r}

      {:propose, proc, request} = r when is_binary(proc) and is_map(request) ->
        {:ok, r}

      _ ->
        :error
    end
  rescue
    ArgumentError -> :error
  end

  defp handle(request, peer, owns?) do
    cond do
      not owns?.(elem(request, 1), peer) ->
        {:error, "Only the agent's own process can use its Loopyard tools."}

      elem(request, 0) in [:open, :close] and elem(request, 2) not in 1..65_535 ->
        {:error, "A port is a number from 1 to 65535."}

      true ->
        case request do
          {:open, proc, port, name} -> open(proc, port, clean(name))
          {:close, proc, port} -> close(proc, port)
          {:watch_tools, proc} -> Proc.watch_tools(proc)
          {:list, proc} -> list(proc)
          {:propose, proc, request} -> {:propose_wait, proc, request}
        end
    end
  end

  defp clean(nil), do: nil

  defp clean(name) do
    case name |> String.replace(~r/[[:cntrl:]]/u, " ") |> String.trim() |> String.slice(0, 60) do
      "" -> nil
      name -> name
    end
  end

  @doc """
  Whether the process with OS pid `peer` is part of process `proc`: that
  process itself or one it started.
  """
  def owns?(proc, peer) do
    case Proc.os_pid(proc) do
      nil ->
        false

      root ->
        # A slow OS listing can straddle an exit. Check that the same port
        # still owns this agent before accepting a descendant.
        peer == root or (peer in OS.descendants(root) and Proc.os_pid(proc) == root)
    end
  end
end
