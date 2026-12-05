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
    <.shell active={:ports} socket={@socket} me={assigns[:me]} flash={@flash} title="Ports">
      <:sub>
        <.note class="pt-1">
          Each opens an agent's dev server through Loopyard, from wherever this page opens.
          They are as open as Loopyard itself: whoever can reach this page can reach them.
        </.note>
      </:sub>
      <div :if={@ports == []} class="max-w-2xl px-3">
        <.note>
          An agent registers a dev server it starts, and Loopyard gives it a port of its own here.
          Agents started by an older runner cannot, until that runner is started again.
        </.note>
      </div>
      <div :if={@ports != []}>
        <div
          class={["placard hidden grid-cols-12 gap-x-4 px-4 pb-1.5 2xl:grid", quiet_class()]}
          aria-hidden="true"
        >
          <span class="col-span-3">Port</span>
          <span class="col-span-3">Agent</span>
          <span class="col-span-2">Machine</span>
          <span class="col-span-2">Process</span>
          <span class="col-span-2">State</span>
        </div>
        <ul id="ports" class="grid gap-2 lg:grid-cols-2 2xl:grid-cols-1 2xl:gap-px">
          <.port_row
            :for={port <- @ports}
            port={port}
            host={@host}
            agent={@agents[port.agent_id]}
            status={@statuses[port.agent_id] || %{}}
            m={@machines[port.machine_id]}
          />
        </ul>
      </div>
    </.shell>
    """
  end

  attr :port, :map, required: true
  attr :host, :string, required: true
  attr :agent, :map, default: nil
  attr :status, :map, required: true
  attr :m, :map, required: true

  defp port_row(assigns) do
    {word, tone} = status_words(assigns.status)
    assigns = assign(assigns, word: word, tone: tone)

    ~H"""
    <li
      id={"port-#{@port.listen}"}
      class={[
        "grid min-w-0 grid-cols-2 content-start gap-x-4 gap-y-3 rounded-lg px-4 py-3",
        "2xl:grid-cols-12 2xl:items-center 2xl:rounded-none 2xl:first:rounded-t-lg 2xl:last:rounded-b-lg",
        surface_class()
      ]}
    >
      <div class="col-span-2 min-w-0 2xl:col-span-3">
        <a
          href={"http://#{@host}:#{@port.listen}/"}
          target="_blank"
          rel="noopener"
          class={[
            "focus-ring data inline-flex min-h-11 items-center gap-1.5 text-lead font-semibold hover:underline md:min-h-0",
            tone_class(:live)
          ]}
        >
          {@host}:{@port.listen} <span aria-hidden="true">↗</span>
        </a>
        <p class={["truncate text-meta", quiet_class()]}>
          {@port.name || "Port #{@port.port}"} · port {@port.port} there
        </p>
      </div>
      <div class="col-span-2 min-w-0 2xl:col-span-3">
        <p class={["placard 2xl:sr-only", quiet_class()]}>Agent</p>
        <.chip
          :if={@agent}
          to={~p"/agents/#{@agent.id}"}
          label={@agent.name}
          tone={@tone}
          state={@word}
        />
      </div>
      <div class="min-w-0 2xl:col-span-2">
        <p class={["placard 2xl:sr-only", quiet_class()]}>Machine</p>
        <.link
          navigate={~p"/machines/#{@port.machine_id}"}
          class="focus-ring flex min-h-11 min-w-0 items-center text-body hover:underline md:min-h-0"
        >
          <span class="truncate">{@m.machine.name}</span>
        </.link>
      </div>
      <div class="min-w-0 2xl:col-span-2">
        <p class={["placard 2xl:sr-only", quiet_class()]}>Process</p>
        <p class="truncate text-body">
          {@port.command || "Not known"}<span :if={@port.pid} class={quiet_class()}> · {@port.pid}</span>
        </p>
      </div>
      <div class="col-span-2 min-w-0 2xl:col-span-2">
        <.attached m={@m} />
      </div>
    </li>
    """
  end
end
