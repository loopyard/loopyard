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
    me = session["me"]

    if connected?(socket) do
      Agents.subscribe()
      Loopyard.Accounts.subscribe()
      Presence.subscribe()
      Loopyard.Vitals.subscribe()
      if me, do: Presence.here(me, session["current"])
    end

    {:ok,
     socket
     |> assign(active: session["active"], current: session["current"], me: me)
     |> assign(switcher: session["switcher"] == true, pane: false)
     |> assign(people: Presence.people(), order: order(me), activity: nil)
     |> refresh()
     |> activity(), layout: false}
  end

  defp refresh(socket) do
    agents = Agents.list()

    socket
    |> assign(agents: agents, statuses: Map.new(agents, &{&1.id, Agents.status(&1)}))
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

    assign(socket, machine: machine)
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

  # How the agents are listed is this person's choice, kept between visits.
  def handle_event("order", %{"by" => by}, socket) when by in ["attention", "groups"] do
    if socket.assigns.me, do: Loopyard.Settings.put(order_key(socket.assigns.me), by)
    {:noreply, assign(socket, order: by)}
  end

  defp order_key(me), do: "agents_order:" <> String.downcase(me)

  defp order(me) when is_binary(me) do
    case Loopyard.Settings.get(order_key(me)) do
      "groups" -> "groups"
      _ -> "attention"
    end
  end

  defp order(_me), do: "attention"

  # The week's inference by account, for the stacked spark: read off the
  # page's way, and again whenever a turn ends (that is when it changes).
  defp activity(socket) do
    if connected?(socket) do
      start_async(socket, :activity, fn ->
        rows = Loopyard.Fleet.snapshot().accounts

        %{
          series: Enum.map(rows, fn row -> Enum.map(row.trend, & &1.usd) end),
          names: Enum.map(rows, & &1.account.name)
        }
      end)
    else
      socket
    end
  end

  @impl true
  def handle_async(:activity, {:ok, activity}, socket),
    do: {:noreply, assign(socket, activity: activity)}

  def handle_async(:activity, _failed, socket), do: {:noreply, socket}

  @impl true
  def handle_info({:agent_status, id, status}, socket) do
    socket =
      case chime(socket.assigns.statuses[id], status) do
        nil -> socket
        kind -> push_event(socket, "chime", %{kind: kind})
      end

    socket =
      if turn_ended?(socket.assigns.statuses[id], status), do: activity(socket), else: socket

    {:noreply, update(socket, :statuses, &Map.put(&1, id, status))}
  end

  def handle_info(%{event: "presence_diff"}, socket),
    do: {:noreply, assign(socket, people: Presence.people())}

  def handle_info({:vitals, _id}, socket), do: {:noreply, machine(socket)}

  def handle_info(_changed, socket), do: {:noreply, refresh(socket)}

  defp turn_ended?(%{phase: :working}, %{phase: phase}) when phase != :working, do: true
  defp turn_ended?(_was, _now), do: false

  defp chime(nil, _now), do: nil
  defp chime(%{waiting: false}, %{waiting: true}), do: "ask"
  # A machine that drops and is back in a moment is not trouble.
  defp chime(%{online: false, settling: true}, %{online: false, settling: false}), do: "trouble"
  defp chime(%{phase: :working}, %{phase: :ready, waiting: false}), do: "done"
  defp chime(_was, _now), do: nil

  @impl true
  def render(assigns) do
    ~H"""
    <%!-- As the app's sidebar beside the main screen (the switcher's page
    in the split), the app says where that screen is (`MainPane`), and the
    row for it is lit. --%>
    <nav
      aria-label="Agents"
      class="flex flex-1 flex-col px-2"
      id={if @switcher, do: "switcher-nav"}
      phx-hook={if @switcher, do: "MainPane"}
    >
      <%!-- You and the server up top, then the agents, always: how they
      are listed and a new one, then whoever needs a person first or the
      groups they were filed in. --%>
      <.rail_badge
        me={@me}
        statuses={@statuses}
        accounts={@accounts}
        activity={@activity}
        name={@name}
        on={@current == nil and @active not in [nil, "new"]}
        beside={@current != nil and not @pane}
      />
      <.rail_head switcher={@switcher}>
        <.segmented
          label="List agents by"
          event="order"
          name="by"
          value={@order}
          options={[{"attention", "Status"}, {"groups", "Group"}]}
        />
      </.rail_head>
      <.agent_list
        sections={listed(@order, @agents, @statuses)}
        statuses={@statuses}
        current={@current}
        beside={@current != nil and not @pane}
        add={@order == "groups"}
      />
      <.rail_foot me={@me} people={@people} agents={@agents} />
    </nav>
    """
  end

  defp listed("groups", agents, _statuses), do: groups(agents)
  defp listed(_attention, [], _statuses), do: groups([])

  # Whoever needs a person first: asking or stuck, then working, then done
  # and waiting for the next word, then not running. By name within each.
  defp listed(_attention, agents, statuses) do
    ranked =
      Enum.group_by(agents, fn agent ->
        case status_words(statuses[agent.id] || %{}) do
          {_word, tone} when tone in [:ask, :bad, :warn] -> 0
          {_word, :live} -> 1
          {_word, :good} -> 2
          _ -> 3
        end
      end)

    for {rank, label} <- [{0, "Needs you"}, {1, "Working"}, {2, "Ready"}, {3, "Idle"}],
        is_map_key(ranked, rank),
        do: {label, Enum.sort_by(ranked[rank], &String.downcase(&1.name))}
  end

  defp groups([]), do: [{"", []}]
  defp groups(agents), do: by_group(agents)
end
