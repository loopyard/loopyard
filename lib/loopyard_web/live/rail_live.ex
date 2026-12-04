defmodule LoopyardWeb.RailLive do
  @moduledoc """
  The left column of every page: the places, and every agent with what it is
  doing. A LiveView of its own inside the page's (`UI.shell` and `UI.focus`
  render it), so no page has to know about the other agents to show them.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.Agents

  @impl true
  def mount(_params, session, socket) do
    if connected?(socket), do: Agents.subscribe()

    {:ok, socket |> assign(active: session["active"], current: session["current"]) |> load(),
     layout: false}
  end

  defp load(socket) do
    agents = Agents.list()
    assign(socket, agents: agents, statuses: Map.new(agents, &{&1.id, Agents.status(&1)}))
  end

  @impl true
  def handle_info({:agent_status, id, status}, socket),
    do: {:noreply, update(socket, :statuses, &Map.put(&1, id, status))}

  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  @places [
    {"agents", "Overview", "/"},
    {"fleet", "Fleet", "/fleet"},
    {"accounts", "Accounts", "/accounts"},
    {"machines", "Machines", "/machines"}
  ]

  @impl true
  def render(assigns) do
    assigns = assign(assigns, places: @places)

    ~H"""
    <nav aria-label="Agents" class="flex min-h-full flex-col px-2 pb-4">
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
          :for={{key, label, to} <- @places}
          navigate={to}
          aria-current={@active == key && "page"}
          class={row_class(@active == key)}
        >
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
              class={[row_class(agent.id == @current), "gap-2"]}
            >
              <span class="min-w-0 flex-1 truncate">{agent.name}</span>
              <.status :if={@statuses[agent.id]} status={@statuses[agent.id]} />
            </.link>
          </li>
        </ul>
      </section>
    </nav>
    """
  end

  defp row_class(on) do
    [
      "focus-ring flex min-h-11 items-center rounded-lg px-3 py-1 text-body md:min-h-9",
      if(on,
        do: "bg-black/10 font-medium dark:bg-white/15",
        else: "hover:bg-black/5 dark:hover:bg-white/10"
      )
    ]
  end
end
