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
     |> assign(people: Presence.people(), level: nil)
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

  # "Ana · api, website": who, and the agents they have open.
  defp looking_at(ids, agents) do
    case agents |> Enum.filter(&(&1.id in ids)) |> Enum.map_join(", ", & &1.name) do
      "" -> "Looking around"
      names -> "On " <> names
    end
  end

  defp chime(nil, _now), do: nil
  defp chime(%{waiting: false}, %{waiting: true}), do: "ask"
  # A machine that drops and is back in a moment is not trouble.
  defp chime(%{online: false, settling: true}, %{online: false, settling: false}), do: "trouble"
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
     "M3.5 4A1.5 1.5 0 0 0 2 5.5v7A1.5 1.5 0 0 0 3.5 14H8v1.5H6.5a.75.75 0 0 0 0 1.5h7a.75.75 0 0 0 0-1.5H12V14h4.5a1.5 1.5 0 0 0 1.5-1.5v-7A1.5 1.5 0 0 0 16.5 4h-13Z"},
    {"ports", "Ports", "/ports",
     "M8.5 2.75a.75.75 0 0 0-1.5 0V5h-.5A1.5 1.5 0 0 0 5 6.5V9a5 5 0 0 0 4.25 4.94v3.31a.75.75 0 0 0 1.5 0v-3.31A5 5 0 0 0 15 9V6.5A1.5 1.5 0 0 0 13.5 5H13V2.75a.75.75 0 0 0-1.5 0V5h-3V2.75Z"}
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
        <%!-- What is true everywhere sits up here: sound, who you are, and anyone
        else who has this Loopyard open now. --%>
        <div class="ml-auto flex items-center gap-1">
          <button
            type="button"
            id="sound"
            phx-hook="Sound"
            phx-update="ignore"
            aria-pressed="false"
            title="Sound: a low hum while agents work, rising as more do, and a chime when one finishes or needs you"
            class={[
              "focus-ring tap-target inline-flex h-8 w-8 items-center justify-center rounded-lg aria-pressed:text-brand-iris dark:aria-pressed:text-brand-iris-bright",
              quiet_class(),
              hover_class()
            ]}
          >
            <svg class="h-4 w-4" viewBox="0 0 20 20" fill="currentColor" aria-hidden="true">
              <path d="M9.4 3.3a.75.75 0 0 1 1.1.7v12a.75.75 0 0 1-1.2.6L5.4 13.5H3.5A1.5 1.5 0 0 1 2 12V8a1.5 1.5 0 0 1 1.5-1.5h1.9l4-3.2Zm3.9 3.4a.75.75 0 0 1 1 0 4.6 4.6 0 0 1 0 6.6.75.75 0 1 1-1-1.1 3.1 3.1 0 0 0 0-4.4.75.75 0 0 1 0-1.1Z" />
            </svg>
            <span data-word class="sr-only">Sound off</span>
          </button>
          <%!-- Anyone else here is named in full: a letter alone says nothing. --%>
          <span id="people" class="flex min-w-0 items-center gap-1">
            <span
              :for={{name, ids} <- @people}
              :if={not Presence.same?(name, @me)}
              title={name <> " · " <> looking_at(ids, @agents)}
              class={[
                "inline-flex h-7 max-w-24 items-center rounded-full px-2 text-meta",
                inset_class()
              ]}
            >
              <span class="truncate">{name}</span>
              <span class="sr-only">, {looking_at(ids, @agents)}</span>
            </span>
          </span>
          <a
            :if={@me}
            href="/hello"
            title={"You are " <> @me <> ". Change your name"}
            class={[face_class(), "focus-ring tap-target", tone_class(:live)]}
          >
            <span aria-hidden="true">{String.first(@me)}</span>
            <span class="sr-only">You are {@me}. Change your name</span>
          </a>
        </div>
      </div>
      <div class="space-y-px">
        <.link
          :for={{key, label, to, drawing} <- @places}
          navigate={to}
          aria-current={@active == key && "page"}
          class={[row_class(@active == key), "gap-3"]}
        >
          <svg
            class={["h-5 w-5 flex-none p-0.5", quiet_class()]}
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
      <%!-- With no agent yet there is still the heading, and its plus. --%>
      <section :for={{group, agents} <- groups(@agents)} class="pt-4">
        <.group_head group={group} />
        <ul class="space-y-px">
          <li :for={agent <- agents}>
            <.link
              navigate={"/agents/" <> agent.id}
              aria-current={agent.id == @current && "page"}
              class={[row_class(agent.id == @current), "gap-3 py-1.5"]}
            >
              <% {doing, tone} = status_words(@statuses[agent.id] || %{}) %>
              <%!-- The mark holds the icons' column, so the names fall on one line down the page. --%>
              <.mark tone={tone} />
              <span class="min-w-0 flex-1">
                <span class="block truncate leading-5">{agent.name}</span>
                <span class={["block truncate text-meta leading-4", quiet_class()]}>
                  {doing}
                </span>
              </span>
            </.link>
          </li>
        </ul>
      </section>
    </nav>
    """
  end

  defp groups([]), do: [{"", []}]
  defp groups(agents), do: by_group(agents)

  attr :group, :string, required: true

  # A group's heading, and the plus that makes an agent in it.
  defp group_head(assigns) do
    assigns = assign(assigns, label: if(assigns.group == "", do: "Agents", else: assigns.group))

    ~H"""
    <div class="flex items-center pb-1.5 pl-3 pr-1">
      <h2 class="placard min-w-0 flex-1 truncate">{@label}</h2>
      <.link
        navigate={if @group == "", do: ~p"/agents/new", else: ~p"/agents/new?#{[group: @group]}"}
        title={if @group == "", do: "New agent", else: "New agent in " <> @group}
        aria-label={if @group == "", do: "New agent", else: "New agent in " <> @group}
        class={[
          "focus-ring tap-target inline-flex h-6 w-6 flex-none items-center justify-center rounded-md",
          quiet_class(),
          hover_class()
        ]}
      >
        <svg
          class="h-3.5 w-3.5"
          viewBox="0 0 14 14"
          fill="none"
          stroke="currentColor"
          stroke-width="1.6"
          stroke-linecap="round"
          aria-hidden="true"
        >
          <path d="M7 2.5v9M2.5 7h9" />
        </svg>
      </.link>
    </div>
    """
  end

  # A person as a round tile with their initial.
  defp face_class do
    [
      "inline-flex h-7 w-7 flex-none items-center justify-center rounded-full text-meta font-semibold uppercase ring-2 ring-brand-paper-shade dark:ring-brand-ink-raised",
      inset_class()
    ]
  end

  attr :tone, :atom, required: true

  # An agent's state as a mark the size of the places' icons: Loopyard's own
  # mark turning while it works, otherwise a tile in the state's colour with a
  # sign in it, so the state reads without the colour too.
  defp mark(%{tone: :live} = assigns) do
    ~H"""
    <span class={["flex h-5 w-5 flex-none items-center justify-center", tone_class(:live)]}>
      <Brand.mark class="h-5 w-5" animated />
    </span>
    """
  end

  defp mark(assigns) do
    ~H"""
    <span
      class={[
        "relative flex h-5 w-5 flex-none items-center justify-center overflow-hidden rounded-md",
        tone_class(@tone)
      ]}
      aria-hidden="true"
    >
      <span class="absolute inset-0 bg-current opacity-15"></span>
      <svg
        class="relative h-3 w-3"
        viewBox="0 0 12 12"
        fill="none"
        stroke="currentColor"
        stroke-width="1.8"
        stroke-linecap="round"
        stroke-linejoin="round"
      >
        <path d={sign(@tone)} />
      </svg>
    </span>
    """
  end

  # Ready: a tick. Waiting for a person: a question. Trouble or caution: a
  # stroke and a point. At rest: two bars.
  defp sign(:good), do: "M2.5 6.5 5 9l4.5-6"
  defp sign(:ask), do: "M4 4.2a2 2 0 1 1 3 1.8c-.7.4-1 .8-1 1.5M6 10v.1"
  defp sign(:quiet), do: "M4.2 3.5v5M7.8 3.5v5"
  defp sign(_), do: "M6 2.5v4.5M6 9.8v.1"

  defp row_class(on) do
    [
      "focus-ring flex min-h-11 items-center rounded-lg px-3 py-1 text-left text-body md:min-h-8",
      if(on,
        do: "bg-black/10 font-semibold dark:bg-white/15",
        else: hover_class()
      )
    ]
  end
end
