defmodule Loopyard.Ports do
  @moduledoc """
  Dev servers the agents registered, each given a port of Loopyard's own.

  An agent's Claude Code registers a port it serves through its Loopyard
  tools; its machine's runner says so over the link (`port_opened`,
  `port_closed`, and the whole list as `ports` after every `hello`). Each one
  is given a port from a small range (`--ports`, by default 4100 to 4199) on
  the address the web server listens on, and the runner is told the addresses
  (`port_ready`). Someone who connects there is carried over the link to that
  port on the agent's machine as a Tether stream (`Tether.Stream`,
  `LoopyardRunner.Forward` at both ends): the mothership opens one for
  `{:port, proc, port}` on the runner's own connection, inside its TLS, and
  the bytes go both ways on it, each direction ending by itself. Only a
  port of one of that machine's own agents is opened, on that machine's
  link only; the runner connects only to a port its process registered,
  on its loopback only (`LoopyardRunner.Ports.carry/2`).

  A forwarded port has the same door as Loopyard's own pages
  (`Loopyard.Ports.Door`): TLS for anyone not on this machine, a signed-in
  device, and Loopyard's cookie taken off before the request is passed on.
  So they are for web servers; a port that speaks something else is not
  carried.

  After a restart the runners say again what is open, and each agent's
  port is given the number it had (kept in `ports.json`), while that
  number is still in the range; one outside it is given a new one. An agent
  started again has its ports again at the same numbers, where the same
  server still listens (`LoopyardRunner.Ports.proc_started/1`). A
  runner from before ports says nothing, and its agents have none.
  """
  use GenServer
  use Loopyard.StateVersion, version: 2, keys: [:ports, :removed, :visits], converts: [1]
  require Logger

  alias Loopyard.{Agent, Agents, Machines}
  alias Loopyard.Ports.Grants
  alias LoopyardRunner.Forward

  @topic "ports"
  @max_ports 16
  # As its runner has it (`LoopyardRunner.Ports`).
  @max_conns 32
  @loopback ["localhost", "127.0.0.1", "[::1]"]

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  def subscribe, do: Loopyard.subscribe(@topic)

  # Requests are counted in stretches of two minutes, for the last hour.
  @stretch 2 * 60
  @stretches 30
  @visits "ports:visits"

  @doc """
  Hear of requests to the ports too (`{:ports, :visited}`), at most once a
  second: for a page that shows how busy each one is.
  """
  def subscribe_visits, do: Loopyard.subscribe(@visits)

  @doc """
  A request someone was let in with, on its way to the port at `listen`.
  Loopyard's own look at a port (`health/2`) is not one.
  """
  def visited(nil), do: :ok
  def visited(listen), do: GenServer.cast(__MODULE__, {:visited, listen})

  @doc """
  The requests each port had in the last hour, by its number: thirty counts
  of two minutes each, oldest first, the last one the two minutes going
  now. A port with none is not in it. Counted since Loopyard started.
  """
  def visits, do: GenServer.call(__MODULE__, :visits)

  @doc "The range Loopyard's own ports are taken from."
  def range, do: Application.get_env(:loopyard, :ports, 4100..4199)

  # Numbers every browser refuses to open, whatever serves them (the Fetch
  # standard's bad ports, from 1024 up): 4190 is a mail service's, and an
  # agent's page given it said "Not allowed to use restricted network port"
  # (Brad, 2026-12-31).
  @refused [1719, 1720, 1723, 2049, 3659, 4045, 4190, 5060, 5061, 6000, 6566] ++
             Enum.to_list(6665..6669) ++ [6679, 6697, 10080]

  defp numbers, do: Enum.reject(range(), &(&1 in @refused))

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
  `listen`: the same host at that port, wherever they are. Beyond this
  machine a port speaks TLS (`Loopyard.Ports.Door`), so only a page read
  on the machine itself gets plain http.

  At this server's name at the relay the relay carries a range of ports
  (`Loopyard.Remote.ports/0`), sealed to this server's key, to the same
  door (`entrance/1`). A port outside that range is not reachable there,
  and gets nil. The app (`app?`) knows the server by its key; a browser
  is only let in there while "Web browsers" is on, so until then a
  browser gets nil too.
  """
  def reach(host, listen, app? \\ reader_app?()) when is_binary(host) do
    cond do
      Loopyard.Remote.relayed?(host) ->
        carried = Loopyard.Remote.ports()

        if carried != nil and listen in carried and (app? or Loopyard.Remote.browsers?()),
          do: "https://#{String.downcase(host)}:#{listen}"

      host in @loopback ->
        "http://#{host}:#{listen}"

      true ->
        "https://#{host}:#{listen}"
    end
  end

  @doc """
  Whether the app opens the port at `listen` for someone who reached
  Loopyard at `host`: at the relay only while the relay carries its
  number (`Loopyard.Remote.ports/0`), as `reach/3` says for the app.
  """
  def in_app?(host, listen) when is_binary(host), do: reach(host, listen, true) != nil

  @doc """
  Where a system browser (Safari, Firefox: one not signed in to Loopyard)
  opens the port at `listen`, for someone who reached Loopyard at `host`,
  and what its certificate will be to that browser: `{url, :trusted}` or
  `{url, :own_key}` (the server's own key, which a browser does not know
  and will warn about). Nil when there is nowhere a browser can reach it.

  On this machine, plain http at `host`. Elsewhere the relay's address
  while "Web browsers" is on there (a certificate browsers trust), else
  this server's address on its network: the one the page was reached at,
  or, read through the relay, the first the port is served at.
  """
  def browser(host, listen) when is_binary(host) do
    cond do
      host in @loopback -> {"http://#{host}:#{listen}", :trusted}
      trusted = relay_for_browsers(listen) -> {trusted, :trusted}
      Loopyard.Remote.relayed?(host) -> on_network(listen)
      true -> {"https://#{host}:#{listen}", :own_key}
    end
  end

  @doc """
  The port's plain address to give someone else, with nothing in it that
  lets them in (`Loopyard.Ports.Grants`): the same as `browser/2`, but from
  this machine an address that works from another one.
  """
  def shared(host, listen) when is_binary(host) do
    cond do
      trusted = relay_for_browsers(listen) ->
        {trusted, :trusted}

      host in @loopback or Loopyard.Remote.relayed?(host) ->
        on_network(listen) || browser(host, listen)

      true ->
        browser(host, listen)
    end
  end

  @doc """
  The address that opens the port at `listen` in a system browser for the
  person `person_id`: `browser/2`'s, with a ticket (`Grants.ticket/4`),
  good once, for a few minutes from `now`, which lands on `to`.
  """
  def browser_link(host, listen, person_id, now \\ nil, to \\ "/") do
    with {url, _cert} <- browser(host, listen),
         ticket when is_binary(ticket) <-
           Grants.ticket(listen, person_id, to, if(now, do: [now: now], else: [])) do
      url <> Grants.path() <> "?ticket=" <> ticket
    end
  end

  @doc """
  `reach/3`'s address for the port at `listen`, with a ticket for the
  person `person_id`, so it opens wherever it ends up: in Loopyard's own
  view of the port, or a browser the app hands it to.
  """
  def open_link(host, listen, person_id, now \\ nil) do
    with url when is_binary(url) <- reach(host, listen),
         ticket when is_binary(ticket) <-
           Grants.ticket(listen, person_id, "/", if(now, do: [now: now], else: [])) do
      url <> Grants.path() <> "?ticket=" <> ticket
    end
  end

  defp relay_for_browsers(listen) do
    with host when is_binary(host) <- Loopyard.Remote.host(),
         true <- Loopyard.Remote.browsers?(),
         do: reach(host, listen, false)
  end

  defp on_network(listen) do
    with %{urls: urls} <- get(listen),
         "https://" <> _ = url <-
           Enum.find(urls, &(String.starts_with?(&1, "https://") and not relay_url?(&1))),
         do: {url, :own_key}
  end

  defp relay_url?(url), do: Loopyard.Remote.relayed?(URI.parse(url).host || "")

  @doc """
  Say that this process draws its pages for the app (`LoopyardWeb.Me`,
  as each page opens), so `reach/2` anywhere in a page answers for its
  reader without every part of the page being handed who that is.
  """
  def reader(app?), do: Process.put({__MODULE__, :app}, app? == true)

  defp reader_app?, do: Process.get({__MODULE__, :app}, false)

  @doc """
  Where a visitor the relay carried for the port at `listen` is taken: a
  second way in to that port, on this machine only, which always ends TLS
  with the server's key (the visitor comes from this machine, by the
  relay's client, but is not on it). Nil for a port that is not served.
  """
  def entrance(listen) do
    case get(listen) do
      %{entrance: port} when is_integer(port) -> {{127, 0, 0, 1}, port}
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
        {:ok, "HTTP/1.1 502" <> _ = page} ->
          if page =~ Loopyard.Ports.Door.said(), do: :down, else: :up

        {:error, :timeout} ->
          :up

        {:ok, _data} ->
          :up

        {:error, _closed} ->
          :down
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
  still holds is listed again. Its number is forgotten: registered again,
  it is given one as a new port is.
  """
  def remove(listen), do: GenServer.call(__MODULE__, {:remove, listen})

  @doc """
  Stop sharing the port at `listen` in browsers: every link and grant given
  for it ends, and it is no longer open to anyone (`Grants.revoke/1`).
  """
  def stop_sharing(listen), do: Grants.revoke(listen)

  @doc "Open the port at `listen` to anyone with its address, for a day, or `ttl` seconds."
  def open_to_anyone(listen, ttl \\ 24 * 60 * 60) do
    if get(listen), do: Grants.open_to_anyone(listen, ttl), else: :ok
  end

  @doc "Only those given a link may open the port at `listen` again."
  def close_to_anyone(listen), do: Grants.close_to_anyone(listen)

  @doc "A port message from the runner on `machine_id`."
  def from_runner(machine_id, message), do: GenServer.cast(__MODULE__, {machine_id, message})

  @doc "A process on `machine_id` ended: its ports close."
  def proc_ended(machine_id, proc), do: GenServer.cast(__MODULE__, {machine_id, {:ended, proc}})

  # --- server ---

  @impl true
  def init(nil) do
    # An acceptor is linked to this process; this one outlives them.
    Process.flag(:trap_exit, true)
    {:ok, %{ports: %{}, removed: MapSet.new(), visits: %{told: true, at: %{}}}}
  end

  @impl true
  def code_change(1, state, _extra), do: {:ok, Map.put(state, :visits, %{told: true, at: %{}})}
  def code_change({:down, 1}, state, _kept), do: {:ok, Map.delete(state, :visits)}

  @impl true
  def handle_call(:list, _from, state) do
    known = MapSet.new(Machines.list(), & &1.machine.id)

    ports =
      state.ports
      |> Map.values()
      |> Enum.filter(&MapSet.member?(known, &1.machine_id))
      |> Enum.map(&Map.drop(&1, [:acceptor, :sealed]))
      |> Enum.map(&Map.put(&1, :public_until, Grants.public_until(&1.listen)))
      |> Enum.sort_by(&{&1.machine_id, &1.listen})

    {:reply, ports, state}
  end

  def handle_call(:visits, _from, state) do
    now = stretch()

    counts =
      for {listen, at} <- state.visits.at,
          bars = for(s <- (now - @stretches + 1)..now, do: Map.get(at, s, 0)),
          Enum.any?(bars, &(&1 > 0)),
          into: %{},
          do: {listen, bars}

    {:reply, counts, state}
  end

  def handle_call({:remove, listen}, _from, state) do
    case Enum.find(state.ports, fn {_key, entry} -> entry.listen == listen end) do
      {{machine, _proc, port} = key, entry} ->
        state = drop(%{state | removed: MapSet.put(state.removed, key)}, key)
        # Its number is not kept for it either: registered again, it is
        # given one as a new port is.
        forget(kept_key(machine, entry.agent_id, port))
        {:reply, :ok, changed(forget_visits(state, listen))}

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
  def handle_cast({:visited, listen}, state) do
    now = stretch()
    # A page loads in dozens of requests: said once, a second later.
    if state.visits.told, do: Process.send_after(self(), :tell_visits, 1_000)

    at =
      Map.update(state.visits.at, listen, %{now => 1}, fn at ->
        at |> Map.update(now, 1, &(&1 + 1)) |> Map.filter(fn {s, _} -> s > now - @stretches end)
      end)

    {:noreply, %{state | visits: %{told: false, at: at}}}
  end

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
      {key, entry} ->
        Logger.warning("port #{elem(key, 2)} of #{elem(key, 1)} stopped: #{inspect(reason)}")
        # Not closed by anyone: registered again, it is the same port.
        Grants.forget(entry.listen, false)
        {:noreply, %{state | ports: Map.delete(state.ports, key)} |> changed()}

      nil ->
        {:noreply, state}
    end
  end

  def handle_info(:tell_visits, state) do
    Loopyard.broadcast(@visits, {:ports, :visited})
    {:noreply, put_in(state.visits.told, true)}
  end

  def handle_info(_other, state), do: {:noreply, state}

  # --- opening and closing ---

  defp open(state, machine, proc, port, info) do
    state = forget_removed(state)
    key = {machine, proc, port}

    case {state.ports[key], agent_of(machine, proc)} do
      {_, nil} ->
        refuse(state, key, "that process is not one of Loopyard's agents on this machine.")

      {%{} = entry, _agent} ->
        entry = Map.merge(entry, described(info))
        ready(entry)
        put_in(state.ports[key], entry)

      # An agent started again has the ports it had, but not one the person
      # took off the list since: that one's number was forgotten (`remove/1`).
      {nil, agent} when :erlang.map_get("again", info) == true ->
        if is_map_key(kept(), kept_key(machine, agent.id, port)),
          do: open(state, machine, proc, port, Map.delete(info, "again")),
          else: state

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
    # Only from the range Loopyard was started with now (`--ports`), and
    # only one a browser opens: any other kept is dropped, a new one given.
    mine = Enum.find([kept[kept_key(machine, agent.id, port)]], &(&1 in numbers()))
    others = MapSet.new(Map.values(kept))

    # The number it had before comes first, so an address an agent gave out
    # still opens the same thing after Loopyard starts again; then numbers
    # nobody is remembered at; then, with none of those left, any free one.
    order =
      Enum.uniq(
        List.wrap(mine) ++
          Enum.reject(numbers(), &MapSet.member?(others, &1)) ++ numbers()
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
        # Its registration: the one this agent's port had before Loopyard
        # started again, or a new one if it was closed since. Nothing given
        # for whatever else served this number is honoured.
        Grants.register(listen, kept_key(machine, agent.id, port))
        acceptor = acceptor(socket, key, listen)
        {entrance, sealed} = sealed_entrance(key, listen)

        entry =
          Map.merge(
            %{
              machine_id: machine,
              proc: proc,
              agent_id: agent.id,
              port: port,
              listen: listen,
              urls: everywhere(listen) ++ Loopyard.CLI.addresses(ip, listen),
              acceptor: acceptor,
              entrance: entrance,
              sealed: sealed,
              name: nil,
              pid: nil,
              command: nil
            },
            described(info)
          )

        ready(entry)

        # A number given to something else starts with no requests.
        state = if listen == mine, do: state, else: forget_visits(state, listen)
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

    write_kept(kept)
  end

  defp forget(key) do
    kept = kept()
    if Map.has_key?(kept, key), do: write_kept(Map.delete(kept, key)), else: :ok
  end

  defp write_kept(kept) do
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

  # The address at the relay, first: the one that works wherever the person
  # is, on the app (which knows this server by its key). The agent gives the
  # person the first address it is handed.
  defp everywhere(listen) do
    case Loopyard.Remote.host() do
      nil -> []
      host -> List.wrap(reach(host, listen, true))
    end
  end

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
        for pid <- [entry.acceptor, entry.sealed] do
          Process.unlink(pid)
          Process.exit(pid, :kill)
        end

        Grants.forget(entry.listen)

        %{state | ports: ports}
    end
  end

  # The ports of a machine that was removed are not listed, and nothing
  # carries them: their numbers go back to the range.
  defp forget_removed(state) do
    known = MapSet.new(Machines.list(), & &1.machine.id)

    state.ports
    |> Map.keys()
    |> Enum.reject(&MapSet.member?(known, elem(&1, 0)))
    |> Enum.reduce(state, &drop(&2, &1))
  end

  defp forget_visits(state, listen), do: update_in(state.visits.at, &Map.delete(&1, listen))

  defp stretch, do: div(System.os_time(:second), @stretch)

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

  # Owns the listening socket, so ending it closes the port; the doors it
  # started are linked to it and end with it.
  # The second way in to a port, for visitors the relay carried
  # (`entrance/1`): loopback, a port of the system's choosing.
  defp sealed_entrance(key, listen) do
    {:ok, socket} = :gen_tcp.listen(0, listen_options({127, 0, 0, 1}))
    {:ok, port} = :inet.port(socket)
    {port, acceptor(socket, key, listen, true)}
  end

  defp acceptor(socket, {machine, proc, port}, listen, sealed? \\ false) do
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
          listen: listen,
          sealed: sealed?,
          open: MapSet.new()
        })
      end)

    :ok = :gen_tcp.controlling_process(socket, pid)
    send(pid, :go)
    pid
  end

  @doc false
  def accept(socket, a) do
    case :gen_tcp.accept(socket, 1_000) do
      {:ok, client} ->
        a = reap(a)

        if Machines.runner(a.machine) == nil or MapSet.size(a.open) >= @max_conns do
          :gen_tcp.close(client)
          __MODULE__.accept(socket, a)
        else
          # Each visitor goes through the door in a process of its own: a
          # TLS handshake must not hold up the next one.
          door =
            spawn_link(fn ->
              receive do
                :go ->
                  forward = &carry(&1, a)

                  if a.sealed,
                    do: Loopyard.Ports.Door.run_sealed(client, forward, a.listen),
                    else: Loopyard.Ports.Door.run(client, forward, a.listen)
              end
            end)

          :gen_tcp.controlling_process(client, door)
          send(door, :go)
          __MODULE__.accept(socket, %{a | open: MapSet.put(a.open, door)})
        end

      {:error, :timeout} ->
        __MODULE__.accept(socket, reap(a))

      {:error, _closed} ->
        exit(:shutdown)
    end
  end

  # Doors that ended, and the parent if it has.
  defp reap(a) do
    receive do
      {:EXIT, pid, _reason} when pid == a.parent -> exit(:shutdown)
      {:EXIT, pid, _reason} -> reap(%{a | open: MapSet.delete(a.open, pid)})
    after
      0 -> a
    end
  end

  # How long the runner has to take a connection: it dials the dev server
  # on its loopback first, for at most five seconds.
  @open_ms 10_000

  # A visitor's connection, let in by the door, carried to the agent's port
  # on a stream of its machine's link. Said back to the door: `:ok`, or
  # what to tell the visitor instead.
  defp carry(far, a) do
    door = self()
    ref = make_ref()

    {pid, monitor} =
      spawn_monitor(fn ->
        receive do
          {^ref, :go} -> :ok
        end

        case open(a) do
          {:ok, stream} ->
            send(door, {ref, :ok})
            # The door's end goes with the door: a visitor gone, or let
            # out, ends the stream too, rather than leaving it half open.
            carrier = self()

            spawn(fn ->
              Loopyard.Deploy.Loop.mark()
              watch_over(stream, Process.monitor(door), Process.monitor(carrier))
            end)

            Forward.both(far, stream)

          {:error, why} ->
            :gen_tcp.close(far)
            send(door, {ref, said(why, a)})
        end
      end)

    :ok = :gen_tcp.controlling_process(far, pid)
    send(pid, {ref, :go})

    receive do
      {^ref, answer} ->
        Process.demonitor(monitor, [:flush])
        answer

      {:DOWN, ^monitor, _, _, _} ->
        said(:failed, a)
    after
      @open_ms + 2_000 -> said(:timeout, a)
    end
  end

  @doc false
  def watch_over(stream, door, carrier) do
    receive do
      :new_code -> __MODULE__.watch_over(stream, door, carrier)
      {:DOWN, ^door, _, _, _} -> Tether.Stream.reset(stream, :closed)
      {:DOWN, ^carrier, _, _, _} -> :ok
    end
  end

  # The machine's own link, for a port of one of its own agents.
  defp open(a) do
    with true <- agent_of(a.machine, a.proc) != nil || {:error, :not_open},
         do: stream(a.machine, {:port, a.proc, a.port})
  end

  @doc """
  A stream opened on machine `machine`'s own link for `open` (an agent's
  `{:port, proc, port}`, or a named machine port's `{:service, name, id,
  %{}}`, `Loopyard.Screens`): what `Tether.Stream.open/3` says, or
  `{:error, :disconnected}` when it is not linked. `timeout` is how long
  the machine may take to decide (a viewer waits for a person), and
  `window` how much of the stream this end holds unread, where that is not
  the link's own (`Loopyard.Wire.Shapes.stream_window_bytes/0`).
  """
  def stream(machine, open, timeout \\ @open_ms, window \\ nil) do
    opts = if window, do: [timeout: timeout, window: window], else: [timeout: timeout]

    case Loopyard.RunnerLink.peer(Machines.runner(machine)) do
      peer when is_pid(peer) -> Tether.Stream.open(peer, open, opts)
      _ -> {:error, :disconnected}
    end
  end

  # What the visitor is told when the connection could not be carried.
  # Nothing listening, or anything else that went wrong on the way, is the
  # door's "Nothing answered", as when the dev server closes before a word.
  defp said(:unsupported, a) do
    name = machine_name(a.machine)

    {:say, "502 Bad Gateway", "#{name} needs its update",
     "#{name} runs an older Loopyard, which cannot carry its agents' ports. Its page " <>
       "under Machines says how it gets this server's build, and where that stands."}
  end

  defp said(busy, a) when busy in [:busy, {:refused, :busy}] do
    {:say, "503 Service Unavailable", "This port is busy",
     "#{machine_name(a.machine)} is carrying as many connections as it takes at once. " <>
       "Try again in a moment."}
  end

  defp said(_other, _a), do: Loopyard.Ports.Door.nothing_answered()

  defp machine_name(id) do
    text =
      case Machines.get(id) do
        %{name: name} when is_binary(name) -> name
        _ -> "This machine"
      end

    text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
  end
end
