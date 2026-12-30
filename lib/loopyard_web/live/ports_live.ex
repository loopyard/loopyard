defmodule LoopyardWeb.PortsLive do
  @moduledoc """
  The dev servers agents registered, each at a port of Loopyard's own that
  opens it from wherever this page was opened (`Loopyard.Ports`). A row each
  in the one list every set of things is drawn as (`LoopyardWeb.UI.Listing`):
  its name, which leads to its page, over its address, which opens it, and
  what serves it; how busy it was in the last hour (`Ports.visits/0`, real
  requests only); its agent and its machine; then Open in browser and Copy
  link, in plain sight and one under the other down the page. It keeps
  itself current.

  An owner also sees the machines' screens that can be opened
  (`Loopyard.Screens`), each opening its Screen page. One whose Screen
  Sharing is off is not an open port, and its machine's page says so.

  The same page is one machine's ports (`/machines/:id/ports`): only those,
  said in the title, with the way to them all.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Agents, Machines, People, Ports, Screens}

  @impl true
  def mount(params, _session, socket) do
    if connected?(socket) do
      Ports.subscribe()
      Ports.subscribe_visits()
      :timer.send_interval(60_000, :visits)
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
      visits: Ports.visits(),
      agents: agents,
      statuses: Map.new(agents, fn {id, agent} -> {id, Agents.status(agent)} end),
      machines: Map.new(Machines.list(), &{&1.machine.id, &1}),
      screens: for(m <- screens(socket.assigns.person), of in [nil, m.id], do: m)
    )
  end

  defp titled(nil), do: "Ports"
  defp titled(machine), do: "Ports on #{machine.name}"

  # The machines whose screen an owner can open from here.
  defp screens(person) do
    if People.owner?(person) do
      for %{machine: machine} <- Machines.list(),
          machine.screen != false,
          Screens.service(machine.id) == "available",
          do: machine
    else
      []
    end
  end

  @impl true
  def handle_info(:tick, socket), do: {:noreply, tick(socket)}

  # A request to a port, or a minute gone by: only the graphs move.
  def handle_info(said, socket) when said in [:visits, {:ports, :visited}],
    do: {:noreply, assign(socket, visits: Ports.visits())}

  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  # The way into each port that can be reached, for a browser of the
  # person's own and to copy.
  defp links(%{ports: ports, machines: machines} = assigns) do
    for port <- ports,
        match?(%{attached: true}, machines[port.machine_id]),
        links =
          browser_links(
            assigns.host,
            port.listen,
            assigns.person.id,
            assigns.tick,
            port[:public_until]
          ),
        links.open,
        into: %{},
        do: {port.listen, links}
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, links: links(assigns))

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
        cols={["Last hour", "Agent"] ++ if(@of, do: [], else: ["Machine"])}
        acts="14rem"
      >
        <.port_row
          :for={port <- @ports}
          port={port}
          visits={@visits[port.listen]}
          busiest={busiest(@visits, @ports)}
          host={@host}
          agent={@agents[port.agent_id]}
          status={@statuses[port.agent_id] || %{}}
          m={@machines[port.machine_id]}
          person={@person.id}
          tick={@tick}
          links={@links[port.listen]}
          of?={@of != nil}
        />
        <.screen_row :for={machine <- @screens} machine={machine} of?={@of != nil} />
      </.listing>
      <%!-- Said once, of them all. --%>
      <.note :if={@links != %{}} id="ports-note" class="px-mid pt-mid" small quiet>
        A copied link opens it once, in any browser, for a few minutes.
        <span :if={Enum.any?(@links, fn {_, l} -> l.cert == :own_key end)}>
          Your browser will warn about this address: its certificate is this server's own.
        </span>
      </.note>
    </.shell>
    """
  end

  attr :machine, :map, required: true
  attr :of?, :boolean, required: true, doc: "on its machine's own page of ports"

  # A machine's screen, a port of the machine itself: where an agent's port
  # opens in a browser, this opens the Screen page (in a window of its own
  # in the app).
  defp screen_row(assigns) do
    ~H"""
    <.listing_row id={"screen-#{@machine.id}"}>
      <:mark>
        <.line_icon name={:laptop} class={["size-7 flex-none", quiet_class()]} weight="1.5" />
      </:mark>
      <:title>
        <.opens
          id={"screen-#{@machine.id}-open"}
          href={~p"/machines/#{@machine.id}/screen"}
          data-shell="window"
        >
          Screen sharing
        </.opens>
      </:title>
      <:sub>{@machine.name}'s screen</:sub>
      <:cell label="Last hour" blank={true}></:cell>
      <:cell label="Agent" blank={true}></:cell>
      <:cell :if={!@of?} label="Machine">
        <.listing_link navigate={~p"/machines/#{@machine.id}"} block>
          <span class="block truncate">{@machine.name}</span>
        </.listing_link>
      </:cell>
    </.listing_row>
    """
  end

  attr :rest, :global, include: ~w(href)
  slot :inner_block, required: true

  # A row's name, where pressing it opens the thing itself in a window.
  defp opens(assigns) do
    ~H"""
    <a target="_blank" rel="noopener" class="focus-ring rounded hover:underline" {@rest} phx-no-format>{render_slot(@inner_block)}</a>
    """
  end

  attr :port, :map, required: true
  attr :visits, :list, default: nil, doc: "requests in the last hour, thirty counts; nil for none"
  attr :busiest, :integer, required: true, doc: "the tallest bar of the whole list"
  attr :host, :string, required: true
  attr :agent, :map, default: nil
  attr :status, :map, required: true
  attr :m, :map, default: nil
  attr :person, :string, required: true
  attr :tick, :integer, required: true
  attr :links, :map, default: nil, doc: "`UI.browser_links/5`, or nil when it cannot be opened"
  attr :of?, :boolean, required: true, doc: "on its machine's own page of ports"

  # A port in the list of them. Only what keeps it from being reached has
  # colour: its machine away, its agent in trouble.
  defp port_row(assigns) do
    {word, tone} = status_words(assigns.status)
    away = assigns.m == nil or not assigns.m.attached
    %{host: host, port: %{listen: listen}} = assigns
    at = Ports.reach(host, listen)

    assigns =
      assign(assigns,
        word: word,
        tone: exceptional(tone),
        away: away,
        open: if(at && !away, do: Ports.open_link(host, listen, assigns.person, assigns.tick)),
        # Read through the relay: the app opens it there only if the relay
        # carries its number; else only this server's network does.
        where: at && URI.parse(at).authority,
        elsewhere:
          if(Ports.in_app?(host, listen),
            do: "Opens in the Loopyard app",
            else: "Only on this server's network"
          )
      )

    ~H"""
    <.listing_row id={"port-#{@port.listen}"}>
      <:mark>
        <.line_icon
          name={:plug}
          class={["size-7 flex-none", if(@away, do: tone_class(:bad), else: quiet_class())]}
          weight="1.5"
        />
      </:mark>
      <:title>
        <.listing_link navigate={~p"/ports/#{@port.listen}"}>
          {@port.name || "Port #{@port.port}"}
        </.listing_link>
      </:title>
      <:sub>
        <span :if={@away} class={tone_class(:bad)}>Unreachable · </span><.opens
          :if={@open}
          id={"port-#{@port.listen}-open"}
          href={@open}
        >
          <span class="literal">{@where}</span>
        </.opens><span
          :if={@where && !@open}
          class="literal"
        >{@where}</span><span :if={!@where}>{@elsewhere}</span><span :if={@port.command}> · {@port.command}</span>
      </:sub>
      <:act :if={@links}>
        <a
          :if={@links.open}
          id={"port-#{@port.listen}-browser"}
          href={@links.open}
          target="_blank"
          rel="noopener noreferrer"
          data-shell="external"
          class={[button_class(), small_button_class()]}
        >
          Open in browser
        </a>
        <button
          :if={@links.copy}
          id={"port-#{@port.listen}-copy"}
          type="button"
          phx-hook="Copy"
          data-text={@links.copy}
          class={[button_class(), small_button_class()]}
        >
          Copy link
        </button>
      </:act>
      <:cell label="Last hour">
        <.busy visits={@visits} busiest={@busiest} />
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

  # The most any port listed had in one stretch: every graph is drawn against
  # it, so a busy port stands over a quiet one.
  defp busiest(visits, ports) do
    ports |> Enum.flat_map(&Map.get(visits, &1.listen, [])) |> Enum.max(fn -> 0 end)
  end

  attr :visits, :list, required: true
  attr :busiest, :integer, required: true

  # How busy a port was: a bar for each two minutes of the hour, in colour
  # while something is asking it for pages.
  defp busy(assigns) do
    visits = assigns.visits || List.duplicate(0, 30)

    assigns =
      assign(assigns,
        # The root, so one request beside a page of a hundred is still seen.
        bars: Enum.map(visits, &if(&1 > 0, do: :math.sqrt(&1 / assigns.busiest), else: 0)),
        total: Enum.sum(visits),
        now: visits |> Enum.take(-2) |> Enum.any?(&(&1 > 0))
      )

    ~H"""
    <.spark bars={@bars} look={if @now, do: :vivid, else: :still} class="h-5 w-full max-w-40" />
    <.listing_note>
      {case @total do
        0 -> "Quiet"
        1 -> "1 request"
        n -> "#{n} requests"
      end}
    </.listing_note>
    """
  end
end
