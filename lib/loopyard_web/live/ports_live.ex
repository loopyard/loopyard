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
    <.shell active={:ports} socket={@socket} me={assigns[:me]} flash={@flash} title="Ports" tabs>
      <:sub :if={@ports != []}>
        <.note class="pt-1">
          Each opens an agent's dev server through Loopyard, from wherever this page opens.
          They are as open as Loopyard itself: whoever can reach this page can reach them.
        </.note>
      </:sub>
      <.empty :if={@ports == []} id="ports-empty" title="No ports open yet">
        When an agent starts a dev server (a web app, a docs site, a preview), Loopyard gives
        it an address here. Open it from your phone or any browser that can reach Loopyard and
        see what the agent is building while it builds it.
        <span class="block pt-2">
          A port is as open as Loopyard itself: whoever can reach this page can reach it.
        </span>
        <:try>Start the dev server and open a port for it.</:try>
        <:action>
          <.link navigate={~p"/agents/new"} data-shell="sheet" class={button_class()}>
            New agent
          </.link>
        </:action>
      </.empty>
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
