defmodule LoopyardWeb.RailLive do
  @moduledoc """
  The left column of every page: the places, and every agent with what it is
  doing. A LiveView of its own inside the page's (`UI.shell` and `UI.focus`
  render it), so no page has to know about the other agents to show them.
  With `"only" => "agents"` in its session it is the agents alone: the
  switcher an agent's name opens.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.Agents
  alias LoopyardWeb.Presence

  @impl true
  def mount(_params, session, socket) do
    me = session["me"]

    if connected?(socket) do
      Agents.subscribe()
      Presence.subscribe()
      if me, do: Presence.here(me, session["current"])
    end

    {:ok,
     socket
     |> assign(active: session["active"], current: session["current"], me: me)
     |> assign(only: session["only"] == "agents")
     |> assign(people: Presence.people(), level: nil, order: order(me))
     |> refresh()
     |> level(), layout: false}
  end

  defp refresh(socket) do
    agents = Agents.list()
    assign(socket, agents: agents, statuses: Map.new(agents, &{&1.id, Agents.status(&1)}))
  end

  # How many agents are working is told to the browser when it changes: the
  # Sound hook's hum follows it.
  defp level(socket) do
    working =
      Enum.count(socket.assigns.statuses, fn {_id, status} -> status[:phase] == :working end)

    if working == socket.assigns.level or not connected?(socket),
      do: socket,
      else: socket |> assign(level: working) |> push_event("level", %{working: working})
  end

  # A change worth hearing is sent to the browser, which plays it if sound is
  # on there (the Sound hook). Nothing is played for what was already so.
  @impl true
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

  @impl true
  def handle_info({:agent_status, id, status}, socket) do
    socket =
      case chime(socket.assigns.statuses[id], status) do
        nil -> socket
        kind -> push_event(socket, "chime", %{kind: kind})
      end

    {:noreply, socket |> update(:statuses, &Map.put(&1, id, status)) |> level()}
  end

  def handle_info(%{event: "presence_diff"}, socket),
    do: {:noreply, assign(socket, people: Presence.people())}

  def handle_info(_changed, socket), do: {:noreply, socket |> refresh() |> level()}

  defp chime(nil, _now), do: nil
  defp chime(%{waiting: false}, %{waiting: true}), do: "ask"
  # A machine that drops and is back in a moment is not trouble.
  defp chime(%{online: false, settling: true}, %{online: false, settling: false}), do: "trouble"
  defp chime(%{phase: :working}, %{phase: :ready, waiting: false}), do: "done"
  defp chime(_was, _now), do: nil

  @impl true
  def render(assigns) do
    ~H"""
    <nav aria-label="Agents" class="flex flex-1 flex-col px-2 pb-4">
      <%!-- What is true everywhere sits up top: sound, who you are, and anyone
      else who has this Loopyard open now. Then the places. The switcher has
      neither: it is the agents alone. --%>
      <.rail_top :if={!@only} me={@me} people={@people} agents={@agents} />
      <.place_list :if={!@only} active={@active} />
      <%!-- Two ways to list the agents: whoever needs a person first, or under
      the groups they were filed in. --%>
      <.segmented
        label="List agents by"
        event="order"
        name="by"
        value={@order}
        options={[{"attention", "Attention"}, {"groups", "Group"}]}
        class={!@only && "mt-4"}
      />
      <.agent_list
        sections={listed(@order, @agents, @statuses)}
        statuses={@statuses}
        current={@current}
        add={@order == "groups"}
      />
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
