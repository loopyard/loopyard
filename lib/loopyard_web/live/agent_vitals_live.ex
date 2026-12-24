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
      disk_tone: exceptional(Vitals.strain(host).disk),
      cpu_line: bars(points(history, :cpu), 100),
      memory_line: bars(points(history, :rss_kb), 2_097_152)
    )
    |> assign(link_words((agent && agent.machine) || socket.assigns.home))
  end

  # How the machine is connected to Loopyard: which way, how long a round
  # trip takes and how much is moving each way, each over the half hour;
  # trouble only while there is some. The machine Loopyard runs on is not
  # connected over anything, and has no group.
  defp link_words(id) do
    row = id && Enum.find(Machines.list(), &(&1.machine.id == id))

    cond do
      row == nil or row.machine.local ->
        %{wire: nil}

      !row.attached ->
        %{wire: %{way: "Offline", tone: :bad, rtt: nil, received: nil, sent: nil, trouble: nil}}

      true ->
        link = Loopyard.WireWatch.get(id, :machine)
        history = (link && link.history) || []
        last = fn key -> history |> Enum.reverse() |> Enum.find_value(& &1[key]) end
        {tone, words} = Loopyard.WireWatch.health(Loopyard.WireWatch.machine(id), false)

        %{
          wire: %{
            way: UI.Words.machine_link(row),
            tone: nil,
            rtt:
              {link && is_number(link.rtt_ms) && "#{round(link.rtt_ms)} ms",
               line(history, :rtt, 200)},
            received: {UI.Words.rate(last.(:in)), line(history, :in, 10_000)},
            sent: {UI.Words.rate(last.(:out)), line(history, :out, 10_000)},
            trouble: tone && {tone, words}
          }
        }
    end
  end

  defp line([], _key, _floor), do: nil
  defp line(history, key, floor), do: bars(points(history, key), floor)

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
      shell="window"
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
    </.panel_group>
    <%!-- How it reaches Loopyard. The whole story (each link, its drops)
    is on the machine's own page, which its name over this view opens. --%>
    <.panel_group :if={@wire} id="agent-connection" label="Connection">
      <.panel_fact label="Way">
        <span class={@wire.tone && tone_class(@wire.tone)}>{@wire.way}</span>
      </.panel_fact>
      <.panel_stat
        :if={@wire.rtt}
        label="Round trip"
        figure={elem(@wire.rtt, 0) || "—"}
        bars={elem(@wire.rtt, 1)}
        title="How long a message takes there and back, over the last 30 minutes"
      />
      <.panel_stat
        :if={@wire.received}
        label="Received"
        figure={elem(@wire.received, 0) || "—"}
        bars={elem(@wire.received, 1)}
        title="What Loopyard is getting from this machine, over the last 30 minutes"
      />
      <.panel_stat
        :if={@wire.sent}
        label="Sent"
        figure={elem(@wire.sent, 0) || "—"}
        bars={elem(@wire.sent, 1)}
        title="What Loopyard is sending to this machine, over the last 30 minutes"
      />
      <.panel_fact :if={@wire.trouble} label="Trouble" title={elem(@wire.trouble, 1)}>
        <span class={tone_class(elem(@wire.trouble, 0))}>{elem(@wire.trouble, 1)}</span>
      </.panel_fact>
    </.panel_group>
    """
  end
end
