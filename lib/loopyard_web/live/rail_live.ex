defmodule LoopyardWeb.RailLive do
  @moduledoc """
  The left column of every page: the places, and every agent with what it is
  doing. A LiveView of its own inside the page's (`UI.shell` and `UI.focus`
  render it), so no page has to know about the other agents to show them.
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
     |> assign(people: Presence.people())
     |> load(), layout: false}
  end

  defp load(socket) do
    agents = Agents.list()
    assign(socket, agents: agents, statuses: Map.new(agents, &{&1.id, Agents.status(&1)}))
  end

  # A change worth hearing is sent to the browser, which plays it if sound is
  # on there (the Sound hook). Nothing is played for what was already so.
  @impl true
  def handle_info({:agent_status, id, status}, socket) do
    socket =
      case chime(socket.assigns.statuses[id], status) do
        nil -> socket
        kind -> push_event(socket, "chime", %{kind: kind})
      end

    {:noreply, update(socket, :statuses, &Map.put(&1, id, status))}
  end

  def handle_info(%{event: "presence_diff"}, socket),
    do: {:noreply, assign(socket, people: Presence.people())}

  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  # "Ana · api, website": who, and the agents they have open.
  defp looking_at(ids, agents) do
    agents |> Enum.filter(&(&1.id in ids)) |> Enum.map_join(", ", & &1.name)
  end

  defp chime(nil, _now), do: nil
  defp chime(%{waiting: false}, %{waiting: true}), do: "ask"
  defp chime(%{online: true}, %{online: false}), do: "trouble"
  defp chime(%{phase: :working}, %{phase: :ready, waiting: false}), do: "done"
  defp chime(_was, _now), do: nil

  # Each place: its key, its name, where it is, and its drawing (20 by 20).
  @places [
    {"agents", "Overview", "/",
     "M3 4.5A1.5 1.5 0 0 1 4.5 3h3A1.5 1.5 0 0 1 9 4.5v3A1.5 1.5 0 0 1 7.5 9h-3A1.5 1.5 0 0 1 3 7.5v-3Zm8 0A1.5 1.5 0 0 1 12.5 3h3A1.5 1.5 0 0 1 17 4.5v3A1.5 1.5 0 0 1 15.5 9h-3A1.5 1.5 0 0 1 11 7.5v-3Zm-8 8A1.5 1.5 0 0 1 4.5 11h3A1.5 1.5 0 0 1 9 12.5v3A1.5 1.5 0 0 1 7.5 17h-3A1.5 1.5 0 0 1 3 15.5v-3Zm8 0a1.5 1.5 0 0 1 1.5-1.5h3a1.5 1.5 0 0 1 1.5 1.5v3a1.5 1.5 0 0 1-1.5 1.5h-3a1.5 1.5 0 0 1-1.5-1.5v-3Z"},
    {"fleet", "Fleet", "/fleet",
     "M3 11a1 1 0 0 1 1-1h2a1 1 0 0 1 1 1v5a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1v-5Zm5.5-4a1 1 0 0 1 1-1h1a1 1 0 0 1 1 1v9a1 1 0 0 1-1 1h-1a1 1 0 0 1-1-1V7ZM14 4a1 1 0 0 0-1 1v11a1 1 0 0 0 1 1h2a1 1 0 0 0 1-1V5a1 1 0 0 0-1-1h-2Z"},
    {"accounts", "Accounts", "/accounts",
     "M10 10a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7Zm-6.5 6.2c0-2.9 2.9-4.7 6.5-4.7s6.5 1.8 6.5 4.7c0 .4-.4.8-.8.8H4.3c-.4 0-.8-.4-.8-.8Z"},
    {"machines", "Machines", "/machines",
     "M3.5 4A1.5 1.5 0 0 0 2 5.5v7A1.5 1.5 0 0 0 3.5 14H8v1.5H6.5a.75.75 0 0 0 0 1.5h7a.75.75 0 0 0 0-1.5H12V14h4.5a1.5 1.5 0 0 0 1.5-1.5v-7A1.5 1.5 0 0 0 16.5 4h-13Z"}
  ]

  @impl true
  def render(assigns) do
    assigns = assign(assigns, places: @places)

    ~H"""
    <nav aria-label="Agents" class="flex flex-1 flex-col px-2 pb-4">
      <div class="flex h-14 flex-none items-center gap-1">
        <.link
          navigate="/"
          class="focus-ring inline-flex min-h-11 min-w-11 items-center justify-center"
          aria-label="Loopyard"
        >
          <Brand.mark class="h-6 w-6" />
        </.link>
        <.link navigate="/agents/new" class={[button_class(:plain), "ml-auto"]}>New agent</.link>
      </div>
      <div class="space-y-px">
        <.link
          :for={{key, label, to, drawing} <- @places}
          navigate={to}
          aria-current={@active == key && "page"}
          class={[row_class(@active == key), "gap-3"]}
        >
          <svg
            class={["h-4 w-4 flex-none", quiet_class()]}
            viewBox="0 0 20 20"
            fill="currentColor"
            fill-rule="evenodd"
            aria-hidden="true"
          >
            <path d={drawing} />
          </svg>
          {label}
        </.link>
      </div>
      <section :for={{group, agents} <- by_group(@agents)} class="pt-4">
        <.group_label label={if group == "", do: "Agents", else: group} />
        <ul class="space-y-px">
          <li :for={agent <- agents}>
            <.link
              navigate={"/agents/" <> agent.id}
              aria-current={agent.id == @current && "page"}
              class={[row_class(agent.id == @current), "gap-3 py-1.5"]}
            >
              <% {doing, tone} = status_words(@statuses[agent.id] || %{}) %>
              <%!-- The lamp holds the icons' column, so the names fall on one line down the page. --%>
              <span class={["flex w-4 flex-none justify-center", tone_class(tone)]} aria-hidden="true">
                <Brand.mark :if={tone == :live} class="h-4 w-4" animated />
                <span :if={tone != :live} class="h-2 w-2 rounded-full bg-current"></span>
              </span>
              <span class="min-w-0 flex-1">
                <span class="block truncate">{agent.name}</span>
                <span class={["block truncate text-meta font-normal", quiet_class()]}>{doing}</span>
              </span>
            </.link>
          </li>
        </ul>
      </section>
      <%!-- Sound is this browser's own choice, kept in it; the hook words the button. --%>
      <section :if={@people != []} class="mt-auto pt-6" id="people">
        <.group_label label="Here now" />
        <ul class="space-y-px">
          <li :for={{name, ids} <- @people}>
            <%!-- Your own name is the way to change it; anyone else's is only said. --%>
            <a
              href={if name == @me, do: "/hello"}
              title={if name == @me, do: "Change your name"}
              class={[row_class(false), "gap-2", name != @me && "hover:bg-transparent"]}
            >
              <span class="h-2 w-2 flex-none rounded-full bg-brand-moss dark:bg-brand-moss-bright"></span>
              <span class="min-w-0 truncate">{name}</span>
              <span
                :if={name == @me}
                class={["flex-none text-meta", quiet_class()]}
              >
                you
              </span>
              <span class={["min-w-0 flex-1 truncate text-right text-meta", quiet_class()]}>
                {looking_at(ids, @agents)}
              </span>
            </a>
          </li>
        </ul>
      </section>
      <div class={if @people == [], do: "mt-auto pt-6", else: "pt-4"}>
        <button
          type="button"
          id="sound"
          phx-hook="Sound"
          phx-update="ignore"
          aria-pressed="false"
          class={[row_class(false), "w-full gap-3", soft_class()]}
        >
          <svg class="h-4 w-4 flex-none" viewBox="0 0 20 20" fill="currentColor" aria-hidden="true">
            <path d="M9.4 3.3a.75.75 0 0 1 1.1.7v12a.75.75 0 0 1-1.2.6L5.4 13.5H3.5A1.5 1.5 0 0 1 2 12V8a1.5 1.5 0 0 1 1.5-1.5h1.9l4-3.2Zm3.9 3.4a.75.75 0 0 1 1 0 4.6 4.6 0 0 1 0 6.6.75.75 0 1 1-1-1.1 3.1 3.1 0 0 0 0-4.4.75.75 0 0 1 0-1.1Z" />
          </svg>
          <span data-word>Sound off</span>
        </button>
      </div>
    </nav>
    """
  end

  defp row_class(on) do
    [
      "focus-ring flex min-h-11 items-center rounded-lg px-3 py-1 text-left text-body md:min-h-8",
      if(on,
        do: "bg-black/10 font-medium dark:bg-white/15",
        else: hover_class()
      )
    ]
  end
end
