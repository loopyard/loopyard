defmodule Loopyard.Ports do
  @moduledoc """
  Dev servers the agents registered, each given a port of Loopyard's own.

  An agent's Claude Code registers a port it serves through its Loopyard
  tools; its machine's runner says so over the link (`port_opened`,
  `port_closed`, and the whole list as `ports` after every `hello`). Each one
  is given a port from a small range (`--ports`, by default 4100 to 4199) on
  the address the web server listens on, and the runner is told the addresses
  (`port_ready`). Someone who connects there is carried over the link to that
  port on the agent's machine (`LoopyardRunner.Tunnel` at both ends): the
  mothership says `tcp_open`, and the bytes go both ways as `tcp_data` until
  either end says `tcp_close`.

  A forwarded port has the same door as Loopyard's own pages
  (`Loopyard.Ports.Door`): TLS for anyone not on this machine, a signed-in
  device, and Loopyard's cookie taken off before the request is passed on.
  So they are for web servers; a port that speaks something else is not
  carried.

  Nothing is kept on disk. After a restart the runners say again what is
  open; the ports Loopyard gives may then be different ones. A runner from
  before ports says nothing, and its agents have none.
  """
  use GenServer
  require Logger

  alias Loopyard.{Agent, Agents, Machines}
  alias LoopyardRunner.Tunnel

  @topic "ports"
  @registry Loopyard.Ports.Registry
  @max_ports 16
  @max_conns 64

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  def subscribe, do: Loopyard.subscribe(@topic)

  @doc "The range Loopyard's own ports are taken from."
  def range, do: Application.get_env(:loopyard, :ports, 4100..4199)

  @doc """
  Every registered port, by machine then port: `listen` (Loopyard's port),
  `port` (the agent's, on its machine), `name`, `pid` and `command` of what
  listens there when the runner could tell, `machine_id`, `proc` and
  `agent_id`.
  """
  def list do
    GenServer.call(__MODULE__, :list)
  catch
    :exit, _ -> []
  end

  def for_agent(agent_id), do: Enum.filter(list(), &(&1.agent_id == agent_id))

  @doc """
  Where someone who opened Loopyard at `host` finds the port served at
  `listen`. On the server's own addresses it is the same host at that
  port: beyond this machine a port speaks TLS (`Loopyard.Ports.Door`), so
  only a page read on the machine itself gets plain http.

  At this server's name at the relay it is the port's own name there
  (`4123-name.relay`), which the relay carries, sealed to this server's
  key, to the same door (`entrance/1`). Only for the app (`app?`), which
  knows the server by its key at any name; a browser's certificate is for
  the server's one name, so a browser there gets nil.
  """
  def reach(host, listen, app? \\ reader_app?()) when is_binary(host) do
    cond do
      Loopyard.Remote.relayed?(host) ->
        if app?, do: "https://#{Relay.Protocol.port_label(listen, String.downcase(host))}"

      host in ["localhost", "127.0.0.1", "[::1]"] ->
        "http://#{host}:#{listen}"

      true ->
        "https://#{host}:#{listen}"
    end
  end

  @doc """
  Say that this process draws its pages for the app (`LoopyardWeb.Me`,
  as each page opens), so `reach/2` anywhere in a page answers for its
  reader without every part of the page being handed who that is.
  """
  def reader(app?), do: Process.put({__MODULE__, :app}, app? == true)

  defp reader_app?, do: Process.get({__MODULE__, :app}, false)

  @doc """
  Where a visitor the relay carried for the port at `listen` is taken: one
  listener on this machine for all of them, which ends TLS with the
  server's key and reads which port from the name asked for. Nil for a
  port that is not served.
  """
  def entrance(listen) do
    with port when is_integer(port) <- :persistent_term.get({__MODULE__, :entrance}, nil),
         %{} <- get(listen) do
      {{127, 0, 0, 1}, port}
    else
      _ -> nil
    end
  end

  @doc "The port Loopyard serves at `listen`, or nil."
  def get(listen), do: Enum.find(list(), &(&1.listen == listen))

  @doc """
  Whether anything answers at a port, found out the way a visitor would: by
  connecting to Loopyard's own port, which carries the connection to the
  agent's machine. `:up` when the far side took it, `:down` when it was
  closed at once (nothing listens there), `:away` when the machine is not
  attached, so nobody can tell. Takes up to `wait` ms; call it off the page.
  """
  def health(%{machine_id: machine, listen: listen}, wait \\ 1_500) do
    with true <- Machines.attached?(machine),
         {:ok, socket} <- :gen_tcp.connect(dial(ip()), listen, [:binary, active: false], wait) do
      # Through the door as Loopyard itself, from this machine.
      :gen_tcp.send(socket, Loopyard.Ports.Door.probe_request())
      answer = :gen_tcp.recv(socket, 0, wait)
      :gen_tcp.close(socket)

      # A server waiting for a request says nothing: that is one listening.
      case answer do
        {:error, :timeout} -> :up
        {:ok, _data} -> :up
        {:error, _closed} -> :down
      end
    else
      false -> :away
      {:error, _reason} -> :down
    end
  end

  # Where to reach a port of Loopyard's own from this machine.
  defp dial({0, 0, 0, 0}), do: {127, 0, 0, 1}
  defp dial({0, 0, 0, 0, 0, 0, 0, 0}), do: {0, 0, 0, 0, 0, 0, 0, 1}
  defp dial(ip), do: ip

  @doc """
  Take the port at `listen` off the list and stop serving it. The agent's
  process is not told and is not touched. It stays off until the agent
  registers the port again, which it does when it starts its server again;
  the runner saying its list again (after a reconnect) does not bring it
  back. Not kept on disk: after Loopyard starts again, a port the runner
  still holds is listed again.
  """
  def remove(listen), do: GenServer.call(__MODULE__, {:remove, listen})

  @doc "A port message from the runner on `machine_id`."
  def from_runner(machine_id, message), do: GenServer.cast(__MODULE__, {machine_id, message})

  @doc "A process on `machine_id` ended: its ports close."
  def proc_ended(machine_id, proc), do: GenServer.cast(__MODULE__, {machine_id, {:ended, proc}})

  @doc "What the runner on `machine_id` said about one of the connections it carries."
  def tunnel(machine_id, term) do
    conn = elem(term, 1)

    with :none <- Tunnel.deliver(@registry, conn, machine_id, Tunnel.message(term)),
         :tcp_data <- elem(term, 0) do
      Machines.send_to(machine_id, {:tcp_close, conn})
    end

    :ok
  end

  # --- server ---

  @impl true
  def init(nil) do
    # An acceptor is linked to this process; this one outlives them.
    Process.flag(:trap_exit, true)
    {:ok, %{ports: %{}, removed: MapSet.new(), entrance: entrance()}}
  end

  @impl true
  def handle_call(:list, _from, state) do
    known = MapSet.new(Machines.list(), & &1.machine.id)

    ports =
      state.ports
      |> Map.values()
      |> Enum.filter(&MapSet.member?(known, &1.machine_id))
      |> Enum.map(&Map.delete(&1, :acceptor))
      |> Enum.sort_by(&{&1.machine_id, &1.listen})

    {:reply, ports, state}
  end

  def handle_call({:remove, listen}, _from, state) do
    case Enum.find(state.ports, fn {_key, entry} -> entry.listen == listen end) do
      {key, _entry} ->
        state = drop(%{state | removed: MapSet.put(state.removed, key)}, key)
        {:reply, :ok, changed(state)}

      nil ->
        {:reply, :ok, state}
    end
  end

  @impl true
  def handle_cast({machine, {:ports, rows}}, state) do
    said = MapSet.new(rows, fn {proc, port, _info} -> {machine, proc, port} end)
    # What was taken off the list stays off while the runner only repeats
    # it; what the runner no longer holds need not be remembered.
    gone =
      MapSet.filter(state.removed, &(elem(&1, 0) == machine and not MapSet.member?(said, &1)))

    state = %{state | removed: MapSet.difference(state.removed, gone)}

    rows =
      Enum.reject(rows, fn {proc, port, _info} ->
        MapSet.member?(state.removed, {machine, proc, port})
      end)

    state =
      state.ports
      |> Map.keys()
      |> Enum.filter(&(elem(&1, 0) == machine and not MapSet.member?(said, &1)))
      |> Enum.reduce(state, &drop(&2, &1))

    {:noreply,
     Enum.reduce(rows, state, fn {proc, port, info}, state ->
       open(state, machine, proc, port, info)
     end)
     |> changed()}
  end

  # The agent registering a port again is it asking for one: a port taken
  # off the list comes back.
  def handle_cast({machine, {:port_opened, proc, port, info}}, state) do
    state = %{state | removed: MapSet.delete(state.removed, {machine, proc, port})}
    {:noreply, state |> open(machine, proc, port, info) |> changed()}
  end

  def handle_cast({machine, {:port_closed, proc, port}}, state) do
    state = %{state | removed: MapSet.delete(state.removed, {machine, proc, port})}
    {:noreply, state |> drop({machine, proc, port}) |> changed()}
  end

  def handle_cast({machine, {:ended, proc}}, state) do
    removed = MapSet.reject(state.removed, &match?({^machine, ^proc, _}, &1))
    state = %{state | removed: removed}

    state =
      state.ports
      |> Map.keys()
      |> Enum.filter(&match?({^machine, ^proc, _}, &1))
      |> Enum.reduce(state, &drop(&2, &1))

    {:noreply, changed(state)}
  end

  @impl true
  def handle_info({:EXIT, pid, reason}, state) do
    # An acceptor that ended by itself: its port no longer works, so it goes.
    case Enum.find(state.ports, fn {_key, entry} -> entry.acceptor == pid end) do
      {key, _} ->
        Logger.warning("port #{elem(key, 2)} of #{elem(key, 1)} stopped: #{inspect(reason)}")
        {:noreply, %{state | ports: Map.delete(state.ports, key)} |> changed()}

      nil ->
        {:noreply, state}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  # --- opening and closing ---

  defp open(state, machine, proc, port, info) do
    key = {machine, proc, port}

    case {state.ports[key], agent_of(machine, proc)} do
      {_, nil} ->
        refuse(state, key, "that process is not one of Loopyard's agents on this machine.")

      {%{} = entry, _agent} ->
        entry = Map.merge(entry, described(info))
        ready(entry)
        put_in(state.ports[key], entry)

      {nil, _agent} when port not in 1..65_535 ->
        refuse(state, key, "a port is a number from 1 to 65535.")

      {nil, agent} ->
        mine = Enum.count(state.ports, fn {{m, p, _}, _} -> m == machine and p == proc end)

        if mine >= @max_ports,
          do: refuse(state, key, "this agent already has #{@max_ports} ports open."),
          else: listen(state, key, agent, info)
    end
  end

  defp listen(state, {machine, proc, port} = key, agent, info) do
    taken = MapSet.new(state.ports, fn {_key, entry} -> entry.listen end)
    ip = ip()
    kept = kept()
    mine = kept[kept_key(machine, agent.id, port)]
    others = MapSet.new(Map.values(kept))

    # The number it had before comes first, so an address an agent gave out
    # still opens the same thing after Loopyard starts again; then numbers
    # nobody is remembered at; then, with none of those left, any free one.
    order =
      Enum.uniq(
        List.wrap(mine) ++
          Enum.reject(range(), &MapSet.member?(others, &1)) ++ Enum.to_list(range())
      )

    found =
      Enum.find_value(order, fn listen ->
        with false <- MapSet.member?(taken, listen),
             {:ok, socket} <- :gen_tcp.listen(listen, listen_options(ip)) do
          {listen, socket}
        else
          _ -> nil
        end
      end)

    case found do
      nil ->
        first..last//_ = range()
        refuse(state, key, "Loopyard has no free port left from #{first} to #{last}.")

      {listen, socket} ->
        keep(kept, kept_key(machine, agent.id, port), listen)
        acceptor = acceptor(socket, key)

        entry =
          Map.merge(
            %{
              machine_id: machine,
              proc: proc,
              agent_id: agent.id,
              port: port,
              listen: listen,
              urls: Loopyard.CLI.addresses(ip, listen),
              acceptor: acceptor,
              name: nil,
              pid: nil,
              command: nil
            },
            described(info)
          )

        ready(entry)
        put_in(state.ports[key], entry)
    end
  end

  # Which of Loopyard's numbers each agent's port was given, kept in the home
  # so the numbers outlive a restart. By agent, not by process: a process
  # started again is the same agent serving the same thing.
  defp kept_file, do: Loopyard.path("ports.json")
  defp kept_key(machine, agent_id, port), do: "#{machine}/#{agent_id}/#{port}"

  defp kept do
    with {:ok, text} <- File.read(kept_file()), {:ok, %{} = map} <- Jason.decode(text) do
      Map.filter(map, fn {_key, listen} -> is_integer(listen) end)
    else
      _ -> %{}
    end
  end

  defp keep(kept, key, listen) when :erlang.map_get(key, kept) == listen, do: :ok

  defp keep(kept, key, listen) do
    # A number goes to one port only; agents that are gone are forgotten.
    kept =
      kept
      |> Map.reject(fn {_key, was} -> was == listen end)
      |> Map.filter(fn {was, _listen} ->
        match?([_machine, id, _port] when is_binary(id), String.split(was, "/")) and
          match?(%Agent{archived: false}, Agents.get(Enum.at(String.split(was, "/"), 1)))
      end)
      |> Map.put(key, listen)

    Loopyard.write_private!(kept_file(), Jason.encode_to_iodata!(kept, pretty: true))
    :ok
  rescue
    error -> Logger.warning("ports: could not keep the numbers: #{Exception.message(error)}")
  end

  defp described(info) do
    %{
      name: text(info["name"]),
      pid: if(is_integer(info["pid"]), do: info["pid"]),
      command: text(info["command"])
    }
  end

  defp text(value) when is_binary(value) and value != "", do: String.slice(value, 0, 80)
  defp text(_), do: nil

  defp ready(entry),
    do: Machines.send_to(entry.machine_id, {:port_ready, entry.proc, entry.port, entry.urls})

  defp refuse(state, {machine, proc, port}, why) do
    Machines.send_to(machine, {:port_refused, proc, port, why})
    state
  end

  defp drop(state, key) do
    case Map.pop(state.ports, key) do
      {nil, _} ->
        state

      {entry, ports} ->
        Process.unlink(entry.acceptor)
        Process.exit(entry.acceptor, :kill)
        %{state | ports: ports}
    end
  end

  defp changed(state) do
    Loopyard.broadcast(@topic, {:ports, :changed})
    state
  end

  # The process is one of Loopyard's agents, on the machine that says so.
  defp agent_of(machine, proc) do
    with [id, _incarnation] <- String.split(proc, "."),
         %Agent{machine_id: ^machine, archived: false} = agent <- Agents.get(id) do
      agent
    else
      _ -> nil
    end
  end

  # The address the web server listens on: a forwarded port is reachable
  # exactly where Loopyard itself is, and nowhere else.
  defp ip do
    endpoint = Application.get_env(:loopyard, LoopyardWeb.Endpoint, [])
    # With TLS on, plain http is loopback only and `https` holds the address
    # the server was opened to.
    (endpoint[:https] || endpoint[:http] || [])[:ip] || {127, 0, 0, 1}
  end

  defp listen_options(ip) do
    family = if tuple_size(ip) == 8, do: [:inet6], else: []
    family ++ [:binary, ip: ip, active: false, reuseaddr: true, backlog: 128]
  end

  # --- one port's listener ---

  # Owns the listening socket, so ending it closes the port; the tunnels it
  # started are linked to it and end with it.
  defp acceptor(socket, {machine, proc, port}) do
    parent = self()

    pid =
      spawn_link(fn ->
        Process.flag(:trap_exit, true)

        receive do
          :go -> :ok
        end

        accept(socket, %{
          parent: parent,
          machine: machine,
          proc: proc,
          port: port,
          open: MapSet.new()
        })
      end)

    :ok = :gen_tcp.controlling_process(socket, pid)
    send(pid, :go)
    pid
  end

  defp accept(socket, a) do
    case :gen_tcp.accept(socket, 1_000) do
      {:ok, client} ->
        a = reap(a)
        runner = Machines.runner(a.machine)

        if runner == nil or MapSet.size(a.open) >= @max_conns do
          :gen_tcp.close(client)
          accept(socket, a)
        else
          # Each visitor goes through the door in a process of its own: a
          # TLS handshake must not hold up the next one.
          door =
            spawn_link(fn ->
              receive do
                :go -> Loopyard.Ports.Door.run(client, &carry(&1, runner, a))
              end
            end)

          :gen_tcp.controlling_process(client, door)
          send(door, :go)
          accept(socket, %{a | open: MapSet.put(a.open, door)})
        end

      {:error, :timeout} ->
        accept(socket, reap(a))

      {:error, _closed} ->
        exit(:shutdown)
    end
  end

  # --- the entrance for visitors the relay carried ---

  # They arrive from this machine (the relay's client dials it), so the
  # port they came in by says nothing: all come in here, always in TLS,
  # and the name each asked for says which port it is for.
  defp entrance do
    {:ok, socket} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, backlog: 128])
    {:ok, port} = :inet.port(socket)
    :persistent_term.put({__MODULE__, :entrance}, port)

    pid =
      spawn_link(fn ->
        receive do
          :go -> enter(socket)
        end
      end)

    :ok = :gen_tcp.controlling_process(socket, pid)
    send(pid, :go)
    pid
  end

  defp enter(socket) do
    case :gen_tcp.accept(socket) do
      {:ok, client} ->
        door =
          spawn(fn ->
            receive do
              :go -> Loopyard.Ports.Door.run_sealed(client, &named/1)
            end
          end)

        :gen_tcp.controlling_process(client, door)
        send(door, :go)
        enter(socket)

      {:error, _closed} ->
        exit(:shutdown)
    end
  end

  # The way on for a visitor who asked for `name`, or nil: one of the
  # ports served, by its name under this server's own at the relay.
  defp named(name) do
    with [label, rest] <- String.split(name, ".", parts: 2),
         {listen, server} <- Relay.Protocol.port_of(label),
         true <- Loopyard.Remote.relayed?(server <> "." <> rest),
         %{machine_id: machine, proc: proc, port: port} <- get(listen),
         runner when runner != nil <- Machines.runner(machine) do
      &carry(&1, runner, %{machine: machine, proc: proc, port: port})
    else
      _ -> nil
    end
  end

  # Tunnels that ended, and the parent if it has.
  defp reap(a) do
    receive do
      {:EXIT, pid, _reason} when pid == a.parent -> exit(:shutdown)
      {:EXIT, pid, _reason} -> reap(%{a | open: MapSet.delete(a.open, pid)})
    after
      0 -> a
    end
  end

  defp carry(client, runner, a) do
    conn = System.unique_integer([:positive, :monotonic])
    machine = a.machine

    {:ok, pid} =
      Tunnel.start(
        id: conn,
        registry: @registry,
        owner: machine,
        send: &Machines.send_to(machine, &1),
        watch: runner
      )

    Tunnel.give(pid, client)
    Machines.send_to(machine, {:tcp_open, conn, a.proc, a.port})
    pid
  end
end
