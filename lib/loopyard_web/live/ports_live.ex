defmodule LoopyardWeb.PortsLive do
  @moduledoc """
  The dev servers agents registered, each at a port of Loopyard's own that
  opens it from wherever this page was opened (`Loopyard.Ports`). Each says
  its machine, its agent, what listens on the far side and whether the
  machine is attached. It keeps itself current.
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

    {:ok, socket |> assign(page_title: "Ports", host: "localhost") |> load()}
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
  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:ports}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
      title="Ports"
      tabs
    >
      <:sub :if={@ports != []}>
        <.note class="pt-1">
          Each opens an agent's dev server through Loopyard, from wherever this page opens.
          They are as open as Loopyard itself: whoever can reach this page can reach them.
        </.note>
      </:sub>
      <%!-- None yet: what one will be, drawn as the tile it becomes, an
      agent's dev server on the way to any screen. --%>
      <div
        :if={@ports == []}
        id="ports-empty"
        class="mx-auto flex max-w-md flex-col items-center px-3 pt-6 text-center"
      >
        <div class="flex w-full items-center justify-center gap-3" aria-hidden="true">
          <span class={[
            "flex h-14 w-14 flex-none items-center justify-center rounded-2xl",
            inset_class(),
            tone_class(:live)
          ]}>
            <.line_icon name={:terminal} class="h-7 w-7" weight="1.5" />
          </span>
          <span class="h-0.5 w-4 flex-none rounded-full bg-black/15 sm:w-6 dark:bg-white/20"></span>
          <span class="min-w-0 flex-1 rounded-2xl border border-dashed border-black/20 p-3 text-left dark:border-white/20">
            <span class="flex items-center gap-2">
              <.line_icon name={:plug} class={["h-4 w-4 flex-none", tone_class(:live)]} weight="1.8" />
              <span class="literal truncate text-meta font-semibold">:4240</span>
            </span>
            <span class={["block truncate pt-1 text-meta", quiet_class()]}>npm run dev</span>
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
        <h2 class="pt-8 text-title font-semibold">No ports open yet</h2>
        <p class={["pt-2 text-body", quiet_class()]}>
          An agent's dev server shows up here, to open from any device.
        </p>
        <.link navigate={~p"/agents/new"} data-shell="sheet" class={[button_class(:primary), "mt-6"]}>
          New agent
        </.link>
      </div>
      <.tiles :if={@ports != []} id="ports">
        <.port_tile
          :for={port <- @ports}
          port={port}
          host={@host}
          agent={@agents[port.agent_id]}
          status={@statuses[port.agent_id] || %{}}
          m={@machines[port.machine_id]}
        />
      </.tiles>
    </.shell>
    """
  end

  attr :port, :map, required: true
  attr :host, :string, required: true
  attr :agent, :map, default: nil
  attr :status, :map, required: true
  attr :m, :map, required: true

  # A port as a tile, which opens the port's own page: its address, whether its
  # machine is attached, what it is and what listens there, and its agent and
  # machine.
  defp port_tile(assigns) do
    {word, tone} = status_words(assigns.status)
    assigns = assign(assigns, word: word, tone: tone)

    ~H"""
    <.tile
      id={"port-#{@port.listen}"}
      to={~p"/ports/#{@port.listen}"}
      title={"#{@host}:#{@port.listen}"}
      literal
    >
      <:state><.attached m={@m} /></:state>
      <:line>{@port.name || "Port #{@port.port}"} · port {@port.port} there</:line>
      <:line>
        <span :if={@port.command} class="literal">{@port.command}</span><span :if={!@port.command}>Not known</span><span :if={
          @port.pid
        }> · pid <span class="literal">{@port.pid}</span></span>
      </:line>
      <:foot>
        <.chip
          :if={@agent}
          to={~p"/agents/#{@agent.id}"}
          label={@agent.name}
          tone={@tone}
          state={@word}
        />
        <.chip
          to={~p"/machines/#{@port.machine_id}"}
          label={@m.machine.name}
          tone={if @m.attached, do: :good, else: :bad}
        />
      </:foot>
    </.tile>
    """
  end
end
