defmodule LoopyardWeb.AgentVitalsLive do
  @moduledoc """
  The machine an agent is on, beside it: where on it (its path), then what
  its process takes, CPU and memory, each a line over the last half hour and its figure now, and how full the machine's disk is. A LiveView of its own inside the agent's
  page, so a runner's report every few seconds redraws these rows and nothing
  else. Every row stays while no process is up, so nothing comes and goes.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Machines, Vitals}
  alias LoopyardWeb.UI

  @impl true
  def mount(_params, %{"id" => id} = session, socket) do
    if connected?(socket) do
      Vitals.subscribe()
      Loopyard.WireWatch.subscribe()
    end

    {:ok,
     socket
     |> assign(id: id, path: session["path"], home: session["machine"])
     |> look(), layout: false}
  end

  defp look(socket) do
    agent = Vitals.agent(socket.assigns.id)
    machine = Machines.get((agent && agent.machine) || socket.assigns.home)
    up = match?(%{now: true}, agent)
    history = (agent && agent.history) || []
    host = Vitals.machine((agent && agent.machine) || socket.assigns.home)
    disk = Vitals.disk_used(host)

    assign(socket,
      machine: agent && agent.machine,
      up: up,
      known: agent != nil or machine != nil,
      # Not running: the rows stay, still, with a dash, rather than come
      # and go with every turn.
      cpu: if(up, do: UI.Vitals.core_share(agent.cpu), else: "—"),
      memory: if(up, do: UI.Words.memory(agent.rss_kb), else: "—"),
      # On a scale that starts at nothing, so a flat 20% stands clear of a
      # flat 0: CPU against one whole core at least, memory against 2 GB at
      # least.
      disk: disk,
      disk_tone: Vitals.disk_tone(host),
      cpu_line: bars(points(history, :cpu), 100),
      memory_line: bars(points(history, :rss_kb), 2_097_152)
    )
    |> assign(link_words((agent && agent.machine) || socket.assigns.home))
  end

  # How the machine is linked here: the way (Direct, Relay) and its round
  # trip now, over a line of it for the half hour; a tone only while it is
  # unsteady or gone, and the why in its title. The machine Loopyard runs
  # on is linked to nothing.
  defp link_words(nil), do: %{link: nil, link_line: nil, link_tone: nil, link_title: nil}

  defp link_words(id) do
    row = Enum.find(Machines.list(), &(&1.machine.id == id))
    wire = Loopyard.WireWatch.get(id, :machine)

    cond do
      row == nil ->
        link_words(nil)

      row.machine.local ->
        %{link: "This machine", link_line: nil, link_tone: nil, link_title: nil}

      !row.attached ->
        %{link: "Offline", link_line: nil, link_tone: :bad, link_title: nil}

      true ->
        way = if row.via == :relayed, do: "Relay", else: "Direct"
        rtt = wire && wire.rtt_ms
        {tone, words} = Loopyard.WireWatch.health(Loopyard.WireWatch.machine(id), false)

        %{
          link: if(is_number(rtt), do: "#{way} · #{round(rtt)} ms", else: way),
          link_line: wire && bars(points(wire.history, :rtt), 200),
          link_tone: tone,
          link_title: UI.Words.machine_link(row) <> " · " <> words
        }
    end
  end

  defp points(history, key),
    do: for(%{at: at} = p <- history, is_number(p[key]), do: {at, p[key]})

  # Only a report from the machine it is on, or any while it is on none.
  @impl true
  def handle_info({:vitals, id}, %{assigns: %{machine: machine}} = socket)
      when machine in [nil, id],
      do: {:noreply, look(socket)}

  def handle_info({:wire, id}, %{assigns: %{machine: machine, home: home}} = socket)
      when id in [machine, home],
      do: {:noreply, look(socket)}

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <.panel_group
      :if={@known or @path}
      label="Resources"
      navigate={@up && ~p"/agents/#{@id}/process"}
      title={@up && "This agent's process"}
      class="!pt-0"
      data-agent-vitals
    >
      <.panel_fact :if={@path} label="Path" mono title={@path}>{@path}</.panel_fact>
      <.panel_stat
        :if={@known}
        label="CPU"
        figure={@cpu}
        bars={@cpu_line}
        title="Over the last 30 minutes"
      />
      <.panel_stat
        :if={@known}
        label="Memory"
        figure={@memory}
        bars={@memory_line}
        title="Over the last 30 minutes"
      />
      <%!-- The machine's, not the agent's: a full disk stops every agent on
      it. Its figures are on the machine's own page. --%>
      <.panel_stat
        :if={@known}
        label="Disk"
        figure={if @disk, do: "#{round(@disk * 100)}% used", else: "—"}
        used={@disk}
        tone={@disk_tone}
        title="The disk of the machine this agent is on"
      />
      <.panel_stat
        :if={@link}
        id="agent-link"
        label="Link"
        figure={@link}
        bars={@link_line}
        tone={@link_tone}
        title={@link_title}
      />
    </.panel_group>
    """
  end
end
