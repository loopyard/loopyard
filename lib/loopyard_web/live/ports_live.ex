defmodule LoopyardWeb.PortsLive do
  @moduledoc """
  The dev servers agents registered, each at a port of Loopyard's own that
  opens it from wherever this page was opened (`Loopyard.Ports`). Each says
  where it opens, what listens on the far side, its agent and its machine,
  a row each in the one list every set of things is drawn as
  (`LoopyardWeb.UI.Listing`). It keeps itself current.

  An owner also sees each machine's own named ports there, a machine's
  screen (`Loopyard.Screens`): "Screen sharing" on that machine, opening
  its Screen page.

  The same page is one machine's ports (`/machines/:id/ports`): only those,
  said in the title, with the way to them all.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Agents, Machines, People, Ports, Screens}

  @impl true
  def mount(params, _session, socket) do
    if connected?(socket) do
      Ports.subscribe()
      Machines.subscribe()
      Agents.subscribe()
    end

    {:ok,
     socket
     |> assign(page_title: "Ports", host: "localhost", of: params["id"])
     |> load()
     |> tick()}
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
    of = socket.assigns.of
    scope = of && Machines.get(of)

    # Removed, or never there: the list it would be in.
    if of && !scope,
      do: push_navigate(socket, to: ~p"/machines"),
      else: load(socket, of, scope)
  end

  defp load(socket, of, scope) do
    agents = Map.new(Agents.list(), &{&1.id, &1})
    ports = Ports.list()

    assign(socket,
      page_title: titled(scope),
      scope: scope,
      ports: if(of, do: Enum.filter(ports, &(&1.machine_id == of)), else: ports),
      all: length(ports),
      agents: agents,
      statuses: Map.new(agents, fn {id, agent} -> {id, Agents.status(agent)} end),
      machines: Map.new(Machines.list(), &{&1.machine.id, &1}),
      screens: for(s <- screens(socket.assigns.person), of in [nil, s.machine.id], do: s)
    )
  end

  defp titled(nil), do: "Ports"
  defp titled(machine), do: "Ports on #{machine.name}"

  # The machines whose screen an owner can open from here, and those whose
  # Screen Sharing is off there (said, not hidden).
  defp screens(person) do
    if People.owner?(person) do
      for %{machine: machine} <- Machines.list(),
          machine.screen != false,
          (service = Screens.service(machine.id)) in ["available", "off"],
          do: %{machine: machine, off: service == "off"}
    else
      []
    end
  end

  @impl true
  def handle_info(:tick, socket), do: {:noreply, tick(socket)}
  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={if @of, do: :machines, else: :ports}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title={titled(@scope)}
      tabs={!@of}
      back={@scope && ~p"/machines/#{@of}"}
      back_label={@scope && @scope.name}
    >
      <:sub :if={@scope}>
        <.scope
          to={~p"/ports"}
          shown="this machine's"
          all={if @all == 1, do: "every port", else: "all #{@all} ports"}
        />
      </:sub>
      <.empty :if={@ports == []} id="ports-empty" title="No ports open yet">
        Ask an agent to start a dev server and share its port here.
        <:action :if={map_size(@agents) == 0}>
          <.link navigate={~p"/agents/new"} data-shell="sheet" class={button_class(:primary)}>
            New agent
          </.link>
        </:action>
      </.empty>
      <.listing
        :if={@ports != [] or @screens != []}
        id="ports"
        lead="Port"
        cols={["Opens at", "Serving", "Agent"] ++ if(@of, do: [], else: ["Machine"])}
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
          of?={@of != nil}
        />
        <.screen_row :for={s <- @screens} machine={s.machine} off={s.off} of?={@of != nil} />
      </.listing>
    </.shell>
    """
  end

  attr :machine, :map, required: true
  attr :off, :boolean, required: true
  attr :of?, :boolean, required: true, doc: "on its machine's own page of ports"

  # A machine's screen, a port of the machine itself: where an agent's port
  # opens in a browser, this opens the Screen page (in a window of its own
  # in the app).
  defp screen_row(assigns) do
    ~H"""
    <.listing_row id={"screen-#{@machine.id}"}>
      <:mark>
        <.line_icon name={:laptop} class={["size-9 flex-none", quiet_class()]} weight="1.25" />
      </:mark>
      <:title>
        <.listing_link navigate={~p"/machines/#{@machine.id}"}>Screen sharing</.listing_link>
      </:title>
      <:sub>{@machine.name}'s screen</:sub>
      <:cell label="Opens at">
        <a
          :if={!@off}
          href={~p"/machines/#{@machine.id}/screen"}
          target="_blank"
          rel="noopener"
          data-shell="window"
          id={"screen-#{@machine.id}-open"}
          class={button_class(:plain)}
        >
          Open
        </a>
        <span :if={@off} class={["block truncate", quiet_class()]}>Off on the machine</span>
      </:cell>
      <:cell label="Serving">
        <span class={["block truncate", quiet_class()]}>The machine's own</span>
      </:cell>
      <:cell label="Agent" blank={true}></:cell>
      <:cell :if={!@of?} label="Machine">
        <.listing_link navigate={~p"/machines/#{@machine.id}"} block>
          <span class="block truncate">{@machine.name}</span>
        </.listing_link>
      </:cell>
    </.listing_row>
    """
  end

  attr :port, :map, required: true
  attr :host, :string, required: true
  attr :agent, :map, default: nil
  attr :status, :map, required: true
  attr :m, :map, default: nil
  attr :person, :string, required: true
  attr :tick, :integer, required: true
  attr :of?, :boolean, required: true, doc: "on its machine's own page of ports"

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
        at: Loopyard.Ports.reach(assigns.host, assigns.port.listen),
        app_opens: Loopyard.Ports.in_app?(assigns.host, assigns.port.listen)
      )

    ~H"""
    <.listing_row id={"port-#{@port.listen}"}>
      <:mark>
        <.line_icon
          name={:plug}
          class={["size-9 flex-none", if(@away, do: tone_class(:bad), else: quiet_class())]}
          weight="1.25"
        />
      </:mark>
      <:title>
        <.listing_link navigate={~p"/ports/#{@port.listen}"}>
          {@port.name || "Port #{@port.port}"}
        </.listing_link>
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
        <%!-- Read through the relay: the app opens it there only if the
             relay carries its number; else only this server's network does. --%>
        <span :if={!@at and @app_opens} class={["block truncate", quiet_class()]}>
          In the Loopyard app
        </span>
        <span :if={!@at and !@app_opens} class={["block truncate", quiet_class()]}>
          Only on this server's network
        </span>
      </:cell>
      <:cell label="Serving">
        <span :if={@port.command} class="literal block truncate">{@port.command}</span>
        <span :if={!@port.command} class={["block truncate", quiet_class()]}>Not known</span>
        <.listing_note :if={@port.pid}>pid <span class="literal">{@port.pid}</span></.listing_note>
      </:cell>
      <:cell label="Agent" blank={!@agent}>
        <.listing_link :if={@agent} navigate={~p"/agents/#{@agent.id}"} block>
          <span class="block truncate">{@agent.name}</span>
          <.listing_note :if={@tone}>
            <span class={tone_class(@tone)}>{@word}</span>
          </.listing_note>
        </.listing_link>
      </:cell>
      <:cell :if={!@of?} label="Machine" blank={!@m}>
        <.listing_link :if={@m} navigate={~p"/machines/#{@port.machine_id}"} block>
          <span class="block truncate">{@m.machine.name}</span>
          <.listing_note :if={!@m.attached}>
            <span class={tone_class(:bad)}>{if @m.outdated, do: "Needs updating", else: "Offline"}</span>
          </.listing_note>
        </.listing_link>
      </:cell>
    </.listing_row>
    """
  end
end
