defmodule LoopyardWeb.PortLive do
  @moduledoc """
  One port: where it opens, what it leads to on the agent's machine, and
  whether anything answers there. The answer is found by connecting through
  Loopyard, as a visitor would (`Loopyard.Ports.health/1`), when the page
  opens, every few seconds after, and when asked.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Agents, Machines, Ports}

  @every 5_000

  @impl true
  def mount(%{"listen" => listen}, _session, socket) do
    if connected?(socket) do
      Ports.subscribe()
      Machines.subscribe()
      Agents.subscribe()
    end

    listen =
      case Integer.parse(listen) do
        {n, ""} -> n
        _ -> nil
      end

    {:ok,
     socket
     |> assign(listen: listen, host: "localhost", health: nil, checked: nil)
     |> load()
     |> tick()
     |> check()}
  end

  # The port's links carry a ticket good for a few minutes: made again
  # every two, so one on the page is never close to running out.
  defp tick(socket) do
    if connected?(socket), do: Process.send_after(self(), :tick, 120_000)
    assign(socket, tick: System.os_time(:second))
  end

  @impl true
  def handle_params(_params, uri, socket),
    do: {:noreply, assign(socket, host: LoopyardWeb.PortsLive.host(uri))}

  defp load(socket) do
    port = Ports.get(socket.assigns.listen)
    agent = port && Agents.get(port.agent_id)

    assign(socket,
      port: port,
      page_title: "Port #{socket.assigns.listen}",
      agent: agent,
      status: (agent && Agents.status(agent)) || %{},
      m: port && Enum.find(Machines.list(), &(&1.machine.id == port.machine_id))
    )
  end

  # Asked off the page, so a slow answer holds nothing up.
  defp check(%{assigns: %{port: nil}} = socket), do: socket

  defp check(socket) do
    if connected?(socket) do
      port = socket.assigns.port
      start_async(socket, :health, fn -> Ports.health(port) end)
    else
      socket
    end
  end

  @impl true
  def handle_async(:health, {:ok, health}, socket) do
    Process.send_after(self(), :check, @every)
    {:noreply, assign(socket, health: health, checked: Loopyard.now())}
  end

  def handle_async(:health, _failed, socket), do: {:noreply, socket}

  @impl true
  def handle_event("check", _params, socket),
    do: {:noreply, socket |> assign(health: nil) |> check()}

  def handle_event("anyone", %{"on" => on}, socket) do
    if on == "true",
      do: Ports.open_to_anyone(socket.assigns.listen),
      else: Ports.close_to_anyone(socket.assigns.listen)

    {:noreply, load(socket)}
  end

  def handle_event("stop_sharing", _params, socket) do
    Ports.stop_sharing(socket.assigns.listen)

    {:noreply,
     socket |> load() |> put_flash(:info, "Every link to this port has stopped working.")}
  end

  def handle_event("remove", _params, socket) do
    Ports.remove(socket.assigns.listen)
    {:noreply, push_navigate(socket, to: ~p"/ports")}
  end

  @impl true
  def handle_info(:check, socket), do: {:noreply, check(socket)}
  def handle_info(:tick, socket), do: {:noreply, tick(socket)}
  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  defp health_words(nil), do: {"Checking", :quiet}
  defp health_words(:up), do: {"Answering", :good}
  defp health_words(:down), do: {"Not answering", :bad}
  defp health_words(:away), do: {"Machine away", :bad}

  defp explain(:down, port),
    do:
      "Nothing is listening on port #{port.port} on the agent's machine. The server the agent started has stopped, or has not come up yet. Ask the agent to start it again."

  defp explain(:away, _port),
    do: "The agent's machine is not attached to Loopyard, so the port cannot be reached."

  defp explain(_health, _port), do: nil

  @impl true
  def render(%{live_action: :sharing} = assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:ports}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title={"Sharing #{@host}:#{@listen}"}
      back={~p"/ports/#{@listen}"}
      back_label={(@port && @port.name) || "Port #{@listen}"}
    >
      <.note :if={!@port} class="px-mid">Loopyard is not serving a port here now.</.note>
      <div :if={@port} id="port" class="max-w-2xl">
        <.section gutter>
          <.note>
            Open it in Safari, Firefox or any browser without signing that browser in to Loopyard.
            The browser can open this port only, for a day. Its plain address, copied, opens
            nothing for anyone else.
          </.note>
          <div class="pt-mid">
            <.browser_actions
              id="browser"
              host={@host}
              listen={@listen}
              person={@person.id}
              tick={@tick}
              public_until={@port.public_until}
            />
          </div>
          <div id="anyone" class="pt-mid">
            <.button
              :if={!@port.public_until}
              id="anyone-on"
              phx-click="anyone"
              phx-value-on="true"
              data-confirm={"Let anyone with the address #{@host}:#{@listen} open it for a day?"}
            >
              Let anyone with the link open it
            </.button>
            <.button
              :if={@port.public_until}
              id="anyone-off"
              phx-click="anyone"
              phx-value-on="false"
            >
              Stop letting anyone open it
            </.button>
          </div>
        </.section>
        <.section label="Stop sharing" gutter>
          <.note>
            Ends every browser's way in to this port, and every link to it given out so far.
            Loopyard's own pages and the app still open it.
          </.note>
          <div class="pt-mid">
            <.button
              id="stop-sharing"
              kind={:danger}
              phx-click="stop_sharing"
              data-confirm="Stop every browser opening this port?"
            >
              Stop sharing in browsers
            </.button>
          </div>
        </.section>
      </div>
    </.shell>
    """
  end

  def render(%{live_action: :details} = assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:ports}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title={"About #{@host}:#{@listen}"}
      back={~p"/ports/#{@listen}"}
      back_label={(@port && @port.name) || "Port #{@listen}"}
    >
      <.note :if={!@port} class="px-mid">Loopyard is not serving a port here now.</.note>
      <div :if={@port} id="port" class="max-w-2xl">
        <.section>
          <.facts facts={[
            {"Name", @port.name},
            if(at = Loopyard.Ports.reach(@host, @listen),
              do: {"Opens at", URI.parse(at).authority, :literal},
              else:
                if(Loopyard.Ports.in_app?(@host, @listen),
                  do: {"Opens at", "the Loopyard app, or this server's own network"},
                  else: {"Opens at", "this server's own network only"}
                )
            ),
            {"Leads to", "port #{@port.port} on #{@m && @m.machine.name}"},
            {"Program", @port.command || "Not known", :literal},
            {"Pid", @port.pid && to_string(@port.pid), :literal},
            {"Read", "when the agent registered the port"}
          ]} />
        </.section>
        <.section label="Remove" gutter>
          <.note>
            Takes the port off the list and stops serving it here. The agent is not told. It
            comes back when the agent registers it again, so there is no need to remove one
            whose server is only being started again: it keeps this address while the agent's
            process runs.
          </.note>
          <div class="pt-mid">
            <.button
              id="remove"
              kind={:danger}
              phx-click="remove"
              data-confirm={"Remove #{@host}:#{@listen} from the list?"}
            >
              Remove port
            </.button>
          </div>
        </.section>
      </div>
    </.shell>
    """
  end

  def render(assigns) do
    {word, tone} = health_words(assigns.health)
    {state, state_tone} = status_words(assigns.status)
    assigns = assign(assigns, word: word, tone: tone, state: state, state_tone: state_tone)

    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:ports}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title={if @port, do: "#{@host}:#{@listen}", else: "Port #{@listen}"}
      back={~p"/ports"}
      back_label="Ports"
    >
      <div :if={!@port} class="max-w-2xl px-mid">
        <.note>
          Loopyard is not serving a port here now. The agent closed it, its process ended, or
          Loopyard started again and gave it another number.
        </.note>
      </div>
      <div :if={@port} id="port" class="max-w-2xl">
        <.section label="Health" gutter>
          <p id="health" class="flex items-center gap-mid text-lead">
            <span class={["font-semibold", tone_class(@tone)]}>{@word}</span>
            <span :if={@checked} class={["text-meta", quiet_class()]}>checked {ago(@checked)}</span>
          </p>
          <.note :if={explain(@health, @port)} class="pt-near">{explain(@health, @port)}</.note>
          <.note :if={!Loopyard.Ports.reach(@host, @listen)} id="opens-at" class="pt-near">
            It opens at {if Loopyard.Ports.in_app?(@host, @listen),
              do: "the Loopyard app, or this server's own network",
              else: "this server's own network only"}.
          </.note>
          <div class="flex flex-wrap gap-near pt-mid">
            <a
              :if={Loopyard.Ports.reach(@host, @listen)}
              id="open"
              href={Loopyard.Ports.open_link(@host, @listen, @person.id, @tick)}
              target="_blank"
              rel="noopener"
              class={button_class(:primary)}
            >
              Open ↗
            </a>
            <.button id="check" phx-click="check">Check again</.button>
          </div>
        </.section>

        <.rows id="port-parts" class="mt-major">
          <.part_row
            id="to-sharing"
            to={~p"/ports/#{@listen}/sharing"}
            icon={:globe}
            label="Sharing"
            figure={if @port.public_until, do: "Anyone with the link", else: "Only you"}
            tone={@port.public_until && :warn}
          />
          <.part_row
            :if={@agent}
            id="to-agent"
            to={~p"/agents/#{@agent.id}"}
            icon={:agent}
            label={@agent.name}
            figure={@state}
            tone={@state_tone}
          />
          <.part_row
            :if={@m}
            id="to-machine"
            to={~p"/machines/#{@port.machine_id}"}
            icon={:laptop}
            label={@m.machine.name}
            figure={if @m.attached, do: "Attached", else: "Offline"}
            tone={!@m.attached && :bad}
          />
          <.part_row
            id="to-details"
            to={~p"/ports/#{@listen}/details"}
            icon={:info}
            label="Details"
            figure={"Port #{@port.port}"}
          />
        </.rows>
      </div>
    </.shell>
    """
  end
end
