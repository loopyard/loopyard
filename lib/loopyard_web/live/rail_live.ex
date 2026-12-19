defmodule LoopyardWeb.RailLive do
  @moduledoc """
  The left column of every page: the places, and every agent with what it is
  doing. Beside an agent (`"current"` in its session) the places are left
  out: the column is for getting between agents, and the mark leads home. A LiveView of its own inside the page's (`UI.shell` and `UI.focus`
  render it), so no page has to know about the other agents to show them.
  With `"switcher" => true` in its session it is the switcher an agent's
  name opens (`/agents`): the column as it is beside an agent, with a new
  agent at its top, and no sound of its own, which the page beneath has.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.Agents
  alias LoopyardWeb.Presence

  @impl true
  def mount(_params, session, socket) do
    # The person this page is for, by id (`LoopyardWeb.Me`).
    me = session["me"]

    if connected?(socket) do
      Agents.subscribe()
      Loopyard.Accounts.subscribe()
      Presence.subscribe()
      Loopyard.Vitals.subscribe()
      if me, do: Presence.here(me, session["current"])
      # A device asking to be let in is said here, on every page of
      # everyone signed in: nobody has to know where to look for it.
      Loopyard.subscribe(LoopyardWeb.Asking.topic())
      if me, do: Loopyard.subscribe(LoopyardWeb.Asking.topic(me))
      # So is a machine asking to join, to the owners who can allow it.
      Loopyard.Machines.subscribe()
    end

    {:ok,
     socket
     |> assign(active: session["active"], current: session["current"], me: me)
     |> assign(home: session["home"] || "/")
     |> assign(switcher: session["switcher"] == true, pane: false)
     |> assign(people: Presence.people(), order: order(me))
     |> asking()
     |> refresh(), layout: false}
  end

  # The devices waiting to be let in, as they are now (`Loopyard.Pairing`):
  # read again whenever one asks or goes, and every few seconds while any
  # waits, since a code that runs out is told only to its own page.
  defp asking(socket) do
    waiting =
      if connected?(socket) do
        for {digits, info, pid} <- Loopyard.Pairing.from_app(socket.assigns.me) do
          if pid, do: Process.monitor(pid)
          %{digits: digits, name: info[:name] || "A device", relayed: info[:ip] == "relay"}
        end
      else
        []
      end

    # Machines asking to join, for whoever can allow them: the owners.
    machines =
      if connected?(socket) and owner?(socket.assigns.me) do
        for request <- Loopyard.Machines.requests() do
          %{id: request.id, name: request.name, tail: Loopyard.Pin.tail(request.key)}
        end
      else
        []
      end

    waiting = waiting ++ machines
    if waiting != [] and connected?(socket), do: Process.send_after(self(), :asking, 5_000)
    assign(socket, asking: waiting)
  end

  defp owner?(nil), do: false
  defp owner?(id), do: Loopyard.People.owner?(Loopyard.People.get(id))

  defp refresh(socket) do
    agents = Agents.list()
    statuses = Map.new(agents, &{&1.id, Agents.status(&1)})

    socket
    |> assign(agents: agents, statuses: statuses, sorted: sorted(socket, statuses))
    |> assign(accounts: Loopyard.Accounts.list())
    |> assign(name: loopyard_name())
    |> machine()
  end

  # This Loopyard's own name, "Loopyard" until it is given one (Settings).
  # Not the machine's: it may have several. Shown to people signed in only.
  defp loopyard_name do
    case Loopyard.Settings.get("loopyard_name") do
      name when is_binary(name) and name != "" -> name
      _ -> "Loopyard"
    end
  end

  # The machine the open agent is on, else this one: what it has left.
  defp machine(socket) do
    id =
      case socket.assigns[:current] &&
             Enum.find(socket.assigns.agents, &(&1.id == socket.assigns.current)) do
        %{machine_id: id} when is_binary(id) -> id
        _ -> "local"
      end

    # A runner from before its reports said its cores said them when it came.
    cores =
      case Loopyard.Machines.facts(id) do
        %{"cores" => n} when is_integer(n) -> n
        _ -> nil
      end

    machine =
      case Loopyard.Vitals.machine(id) do
        %{cpus: nil} = m -> %{m | cpus: cores}
        m -> m
      end

    assign(socket, machine: machine, disk: short_disk())
  end

  # The machine whose disk is lowest, when it is low: `{name, disk}`. A full
  # disk stops every agent on it, so the column says so.
  defp short_disk do
    Loopyard.Vitals.machines()
    |> Enum.map(fn v -> {v.id, LoopyardWeb.UI.Home.disk(v)} end)
    |> Enum.filter(fn {_, d} -> d && d.tone end)
    |> Enum.sort_by(fn {_, d} -> d.free_kb end)
    |> Enum.map(fn {id, d} ->
      name =
        case Loopyard.Machines.get(id) do
          %{name: name} when is_binary(name) and name != "" -> name
          _ -> id
        end

      {name, d}
    end)
    |> List.first()
  end

  # A change worth hearing is sent to the browser, which plays it if sound is
  # on there (the Sound hook). Nothing is played for what was already so.
  @impl true
  # The switcher as the app's sidebar: where the main screen beside it is.
  # Its rows keep opening there (`pane`), never in the sidebar itself.
  def handle_event("main_at", %{"path" => path}, socket) when is_binary(path) do
    {current, active} =
      case String.split(path, "/", trim: true) do
        ["agents", "new" | _] -> {nil, "new"}
        ["agents", id | _] -> {id, nil}
        [] -> {nil, "agents"}
        [place | _] -> {nil, place}
      end

    {:noreply, socket |> assign(pane: true, current: current, active: active) |> machine()}
  end

  # How the agents are listed is this person's choice, kept between visits:
  # what they are sorted by (status, name), and what they are grouped by
  # (nothing, their group, their machine, their account). The two are apart:
  # grouped or not, the rows keep the order chosen.
  @sorts ~w(status name)
  @groupings ~w(none group machine account)

  def handle_event("sort_by", %{"by" => by}, socket) when by in @sorts,
    do: {:noreply, keep(socket, {by, elem(socket.assigns.order, 1)})}

  def handle_event("group_by", %{"by" => by}, socket) when by in @groupings,
    do: {:noreply, keep(socket, {elem(socket.assigns.order, 0), by})}

  defp keep(socket, {sort, group} = order) do
    if socket.assigns.me,
      do: Loopyard.Settings.put(order_key(socket.assigns.me), sort <> "/" <> group)

    assign(socket, order: order)
  end

  defp order_key(me), do: "agents_order:" <> me

  defp order(me) when is_binary(me), do: read_order(Loopyard.Settings.get(order_key(me)))
  defp order(_me), do: {"status", "none"}

  # What was kept before the two were apart: "groups" was the groups, each
  # by name; "attention" one list by status.
  defp read_order("groups"), do: {"status", "group"}

  defp read_order(kept) when is_binary(kept) do
    case String.split(kept, "/") do
      [sort, group] when sort in @sorts and group in @groupings -> {sort, group}
      _ -> {"status", "none"}
    end
  end

  defp read_order(_), do: {"status", "none"}

  @impl true
  def handle_info({:agent_status, id, status}, socket) do
    socket =
      case chime(socket.assigns.statuses[id], status) do
        nil -> socket
        kind -> push_event(socket, "chime", %{kind: kind})
      end

    {:noreply, socket |> update(:statuses, &Map.put(&1, id, status)) |> resort(id, status)}
  end

  # The rest wait was over: what changed meanwhile is sorted in, and the
  # next wait begins; nothing changed, and the next change sorts at once.
  def handle_info(:resort, socket) do
    socket = assign(socket, resort: nil)

    if socket.assigns[:owed],
      do: {:noreply, socket |> assign(sorted: socket.assigns.statuses, owed: false) |> rest()},
      else: {:noreply, socket}
  end

  def handle_info(%{event: "presence_diff"}, socket),
    do: {:noreply, assign(socket, people: Presence.people())}

  def handle_info({:vitals, _id}, socket), do: {:noreply, machine(socket)}

  def handle_info({:asking, _digits, _info, _pid}, socket), do: {:noreply, asking(socket)}
  def handle_info(:asking, socket), do: {:noreply, asking(socket)}

  def handle_info({:machines, event}, socket)
      when is_tuple(event) and elem(event, 0) in [:asking, :answered],
      do: {:noreply, asking(socket)}

  def handle_info({:machines, _changed}, socket), do: {:noreply, socket}
  def handle_info({:asking_ready, _digits, _mark}, socket), do: {:noreply, socket}
  def handle_info({:DOWN, _ref, :process, _pid, _why}, socket), do: {:noreply, asking(socket)}

  def handle_info(_changed, socket), do: {:noreply, refresh(socket)}

  # The order the rows are in moves at once, then rests a few seconds
  # (a little more or less each time, so two pages do not move in step)
  # before it moves again for activity alone: two agents both busy would
  # otherwise swap places at every step either takes. What changes an
  # agent's place in a bigger way (it needs the person, it finished, it
  # went to rest) moves it at once, rest or not.
  @rest_ms 8_000
  @jitter_ms 4_000

  defp resort(socket, id, status) do
    was = socket.assigns.sorted[id]

    cond do
      was == nil or bay(was) != bay(status) ->
        assign(socket, sorted: Map.put(socket.assigns.sorted, id, status))

      socket.assigns[:resort] ->
        assign(socket, owed: true)

      true ->
        socket |> assign(sorted: socket.assigns.statuses) |> rest()
    end
  end

  defp rest(socket) do
    ms = @rest_ms + :rand.uniform(@jitter_ms)
    assign(socket, resort: Process.send_after(self(), :resort, ms))
  end

  # Read afresh, an agent keeps the place it was sorted at while it is in
  # the same bay: a refresh is not a reason to move rows.
  defp sorted(socket, statuses) do
    was = socket.assigns[:sorted] || %{}

    Map.new(statuses, fn {id, status} ->
      case was[id] do
        %{} = old -> if bay(old) == bay(status), do: {id, old}, else: {id, status}
        _ -> {id, status}
      end
    end)
  end

  defp chime(nil, _now), do: nil
  defp chime(%{waiting: false}, %{waiting: true}), do: "ask"
  # A machine that drops and is back in a moment is not trouble.
  defp chime(%{online: false, settling: true}, %{online: false, settling: false}), do: "trouble"
  defp chime(%{phase: :working}, %{phase: :ready, waiting: false}), do: "done"
  defp chime(_was, _now), do: nil

  @impl true
  def render(assigns) do
    # Apply account-wide blocks to the displayed counts, order and rows
    # together. Keep the runner's status intact for chimes and transitions.
    accounts = Map.new(assigns.accounts, &{&1.id, &1})

    blocks =
      for agent <- assigns.agents,
          {label, _tone} <- [account_block(accounts[agent.account_id])],
          into: %{},
          do: {agent.id, label}

    assigns =
      assign(assigns,
        displayed: with_blocks(assigns.statuses, blocks),
        ordered: with_blocks(assigns.sorted, blocks)
      )

    ~H"""
    <%!-- As the app's sidebar beside the main screen (the switcher's page
    in the split), the app says where that screen is (`MainPane`), and the
    row for it is lit. There it is a column of a wide window
    (`data-pane-page`), so its menus hang under what opened them and are
    not a phone's sheet. --%>
    <nav
      aria-label="Agents"
      class="flex flex-1 flex-col px-near"
      id={if @switcher, do: "switcher-nav"}
      phx-hook={if @switcher, do: "MainPane"}
      data-pane-page={@pane}
    >
      <%!-- In the app's sidebar a new agent is the app's own button, in
      the toolbar over the column (`Frame.pane_add`). The foot's
      button goes then (`shell-pane-items` in app.css). --%>
      <LoopyardWeb.UI.Frame.pane_add
        :if={@pane}
        to={if @accounts == [], do: "/accounts/new", else: "/agents/new"}
        label={if @accounts == [], do: "Add an account", else: "New agent"}
      />
      <%!-- You and the server up top, then the agents, always: how they
      are listed and a new one, then whoever needs a person first or the
      groups they were filed in. --%>
      <.rail_badge
        statuses={@displayed}
        accounts={@accounts}
        agents={@agents}
        name={@name}
        disk={assigns[:disk]}
        on={@current == nil and @active not in [nil, "new"]}
        to={@home}
        beside={@current != nil and not @pane}
      />
      <.rail_asking :for={device <- @asking} device={device} />
      <.rail_head switcher={@switcher}>
        <.rail_order sort={elem(@order, 0)} group={elem(@order, 1)} />
      </.rail_head>
      <.rail_empty :if={@agents == []} need={if @accounts == [], do: :account, else: :agent} />
      <.agent_list
        :if={@agents != []}
        sections={listed(@order, @agents, @ordered, names(@agents, @accounts))}
        statuses={@displayed}
        current={@current}
        beside={@current != nil and not @pane}
        add={elem(@order, 1) == "group"}
        tags={elem(@order, 1) != "group"}
      />
      <.rail_foot me={@me} people={@people} agents={@agents} switcher={@switcher} />
    </nav>
    """
  end

  defp with_blocks(statuses, blocks) do
    Map.new(statuses, fn {id, status} -> {id, Map.put(status, :account_block, blocks[id])} end)
  end

  @doc false
  # The sections the list shows, in order (public for its test): the agents
  # under what they are grouped by, or one list with no heading; in each,
  # sorted as chosen.
  #
  # By status: a decision waiting on the person first, then trouble. Then
  # those working, by when each last did something, newest first. Then those
  # done, the one that finished last first: a finished agent never sits above
  # one still working, and sinks as others finish after it. Then those at
  # rest, by the same time. Starting, stopping and going to rest do not count
  # as doing something (`Log.activity?/1`), so an agent going idle is not
  # thrown back to the top. Never heard from, by name, last.
  #
  # With nothing to group by it is one list with no headings, a strip
  # board's order: each row already says its state twice (its mark and its
  # word), so a heading over it said it a third time.
  def listed(order, agents, statuses, names \\ %{})

  def listed("attention", agents, statuses, names),
    do: listed({"status", "none"}, agents, statuses, names)

  def listed("groups", agents, statuses, names),
    do: listed({"status", "group"}, agents, statuses, names)

  def listed({sort, group}, agents, statuses, names) do
    in_order =
      case sort do
        "name" -> &Enum.sort_by(&1, fn a -> String.downcase(a.name) end)
        _ -> &Enum.sort_by(&1, fn a -> {bay(statuses[a.id] || %{}), recency(a, statuses)} end)
      end

    case group do
      "none" ->
        [{"", in_order.(agents)}]

      "group" ->
        for {heading, members} <- groups(agents), do: {heading, in_order.(members)}

      by ->
        # By machine or account: under each one's name, those with none last.
        agents
        |> Enum.group_by(&heading(by, &1, names))
        |> Enum.sort_by(fn {heading, _} -> {heading == nil, String.downcase(heading || "")} end)
        |> Enum.map(fn {heading, members} ->
          {heading || if(by == "machine", do: "No machine", else: "No account"),
           in_order.(members)}
        end)
    end
  end

  defp heading("machine", agent, names), do: names[{:machine, Map.get(agent, :machine_id)}]
  defp heading("account", agent, names), do: names[{:account, Map.get(agent, :account_id)}]

  # The names the agents are grouped under: each machine's and account's.
  defp names(agents, accounts) do
    machines =
      for id <- agents |> Enum.map(& &1.machine_id) |> Enum.uniq(),
          %{name: name} <- [Loopyard.Machines.get(id)],
          into: %{},
          do: {{:machine, id}, name}

    Enum.into(accounts, machines, &{{:account, &1.id}, &1.name})
  end

  # Which bay a status is in: a decision waiting on the person, trouble
  # (offline, stuck, moving), working,
  # done and waiting for the next word, at rest. One that finished does not
  # go above those still working: it sinks under them, then among the done
  # by when each finished.
  defp bay(status) do
    case status_words(status) do
      # A decision first, above everything: the agent has stopped and waits
      # on the person.
      {_word, :ask} -> 0
      {_word, tone} when tone in [:bad, :warn] -> 1
      {_word, :live} -> 2
      {_word, :good} -> 3
      _ -> 4
    end
  end

  defp recency(agent, statuses) do
    at = (statuses[agent.id] || %{})[:at]
    {if(is_integer(at), do: -at, else: 0), String.downcase(agent.name)}
  end

  defp groups([]), do: [{"", []}]
  defp groups(agents), do: by_group(agents)
end
