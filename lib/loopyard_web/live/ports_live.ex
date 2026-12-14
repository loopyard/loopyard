defmodule LoopyardWeb.PortsLive do
  @moduledoc """
  The dev servers agents registered, each at a port of Loopyard's own that
  opens it from wherever this page was opened (`Loopyard.Ports`). Each says
  where it opens, what listens on the far side, its agent and its machine,
  a row each in the one list every set of things is drawn as
  (`LoopyardWeb.UI.Listing`). It keeps itself current.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Agents, Machines, Ports}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Ports.subscribe()
      Machines.subscribe()
      Agents.subscribe()
    end

    {:ok, socket |> assign(page_title: "Ports", host: "localhost") |> load() |> tick()}
  end

  # The ports' links carry a ticket good for a few minutes: made again
  # every two, so one on the page is never close to running out.
  defp tick(socket) do
    if connected?(socket), do: Process.send_after(self(), :tick, 120_000)
    assign(socket, tick: System.os_time(:second))
  end

  # A port opens on the host this page was reached at: the same machine
  # Loopyard answers on, by the name the reader used for it.
  @impl true
  def handle_params(_params, uri, socket),
    do: {:noreply, assign(socket, host: LoopyardWeb.PortsLive.host(uri))}

  @doc "The host of `uri` as it goes in a link's address (an IPv6 one in brackets)."
  def host(uri) do
    case URI.parse(uri).host do
      nil -> "localhost"
      host -> if String.contains?(host, ":"), do: "[#{host}]", else: host
    end
  end

  defp load(socket) do
    agents = Map.new(Agents.list(), &{&1.id, &1})

    assign(socket,
      ports: Ports.list(),
      agents: agents,
      statuses: Map.new(agents, fn {id, agent} -> {id, Agents.status(agent)} end),
      machines: Map.new(Machines.list(), &{&1.machine.id, &1})
    )
  end

  @impl true
  def handle_info(:tick, socket), do: {:noreply, tick(socket)}
  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:ports}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title="Ports"
      tabs
    >
      <:sub :if={@ports != []}>
        <.note class="pt-minor">
          Each opens an agent's dev server through Loopyard, from wherever this page opens.
          Only people signed in here can open one, or a browser you open it in from here.
          Its address alone opens nothing.
        </.note>
      </:sub>
      <.empty :if={@ports == []} id="ports-empty" title="No ports open yet">
        An agent's dev server shows up here, to open from any device.
        <%!-- What one will be, drawn as the tile it becomes, an agent's dev
        server on the way to any screen. --%>
        <:picture>
          <div class="flex w-full items-center justify-center gap-mid">
            <span class={[
              "flex h-14 w-14 flex-none items-center justify-center rounded-2xl",
              inset_class(),
              tone_class(:live)
            ]}>
              <.line_icon name={:terminal} class="h-7 w-7" weight="1.5" />
            </span>
            <span class="h-0.5 w-4 flex-none rounded-full bg-black/15 sm:w-6 dark:bg-white/20"></span>
            <span class="min-w-0 flex-1 rounded-2xl border border-dashed border-black/20 p-mid text-left dark:border-white/20">
              <span class="flex items-center gap-near">
                <.line_icon
                  name={:plug}
                  class={["h-4 w-4 flex-none", tone_class(:live)]}
                  weight="1.8"
                />
                <span class="literal truncate text-meta font-semibold">:4240</span>
              </span>
              <span class={["block truncate pt-minor text-meta", quiet_class()]}>npm run dev</span>
            </span>
            <span class="h-0.5 w-4 flex-none rounded-full bg-black/15 sm:w-6 dark:bg-white/20"></span>
            <span class={[
              "flex h-14 w-14 flex-none items-center justify-center rounded-2xl",
              inset_class(),
              tone_class(:live)
            ]}>
              <.line_icon name={:phone} class="h-7 w-7" weight="1.5" />
            </span>
          </div>
        </:picture>
        <:action>
          <.link navigate={~p"/agents/new"} data-shell="sheet" class={button_class(:primary)}>
            New agent
          </.link>
        </:action>
      </.empty>
      <.listing
        :if={@ports != []}
        id="ports"
        lead="Port"
        cols={["Opens at", "Serving", "Agent", "Machine"]}
      >
        <.port_row
          :for={port <- @ports}
          port={port}
          host={@host}
          agent={@agents[port.agent_id]}
          status={@statuses[port.agent_id] || %{}}
          m={@machines[port.machine_id]}
          person={@person.id}
          tick={@tick}
        />
      </.listing>
    </.shell>
    """
  end

  attr :port, :map, required: true
  attr :host, :string, required: true
  attr :agent, :map, default: nil
  attr :status, :map, required: true
  attr :m, :map, default: nil
  attr :person, :string, required: true
  attr :tick, :integer, required: true

  # A port in the list of them: its name, which opens its own page, and the
  # port it leads to on its machine; then where it opens from here, what
  # serves it, and the agent and machine it is with. Only what keeps it from
  # being reached has colour: its machine away, its agent in trouble.
  defp port_row(assigns) do
    {word, tone} = status_words(assigns.status)
    away = assigns.m == nil or not assigns.m.attached

    assigns =
      assign(assigns,
        word: word,
        tone: exceptional(tone),
        away: away,
        at: Loopyard.Ports.reach(assigns.host, assigns.port.listen)
      )

    ~H"""
    <.listing_row id={"port-#{@port.listen}"}>
      <:mark>
        <.line_icon
          name={:plug}
          class={["h-6 w-6 flex-none", if(@away, do: tone_class(:bad), else: quiet_class())]}
          weight="1.5"
        />
      </:mark>
      <:title>
        <.link
          navigate={~p"/ports/#{@port.listen}"}
          data-shell="push"
          class="focus-ring rounded hover:underline"
        >
          {@port.name || "Port #{@port.port}"}
        </.link>
      </:title>
      <:sub>
        <span :if={@away} class={tone_class(:bad)}>Unreachable · </span>Port {@port.port} on its machine
      </:sub>
      <:cell label="Opens at">
        <span :if={@at} class="literal block truncate">{URI.parse(@at).authority}</span>
        <div class="pt-near">
          <.browser_actions
            id={"port-#{@port.listen}-browser"}
            host={@host}
            listen={@port.listen}
            person={@person}
            tick={@tick}
            public_until={@port.public_until}
          />
        </div>
        <span :if={!@at} class={["block truncate", quiet_class()]}>In the Loopyard app</span>
      </:cell>
      <:cell label="Serving">
        <span :if={@port.command} class="literal block truncate">{@port.command}</span>
        <span :if={!@port.command} class={["block truncate", quiet_class()]}>Not known</span>
        <.listing_note :if={@port.pid}>pid <span class="literal">{@port.pid}</span></.listing_note>
      </:cell>
      <:cell label="Agent" blank={!@agent}>
        <.link
          :if={@agent}
          navigate={~p"/agents/#{@agent.id}"}
          data-shell="push"
          class="focus-ring block rounded hover:underline"
        >
          <span class="block truncate">{@agent.name}</span>
          <.listing_note :if={@tone}>
            <span class={tone_class(@tone)}>{@word}</span>
          </.listing_note>
        </.link>
      </:cell>
      <:cell label="Machine" blank={!@m}>
        <.link
          :if={@m}
          navigate={~p"/machines/#{@port.machine_id}"}
          data-shell="push"
          class="focus-ring block rounded hover:underline"
        >
          <span class="block truncate">{@m.machine.name}</span>
          <.listing_note :if={!@m.attached}>
            <span class={tone_class(:bad)}>{if @m.outdated, do: "Needs updating", else: "Offline"}</span>
          </.listing_note>
        </.link>
      </:cell>
    </.listing_row>
    """
  end
end
