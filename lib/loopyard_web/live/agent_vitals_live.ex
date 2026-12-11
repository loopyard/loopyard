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
    if connected?(socket), do: Vitals.subscribe()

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
    disk = Vitals.disk_used(Vitals.machine((agent && agent.machine) || socket.assigns.home))

    assign(socket,
      machine: agent && agent.machine,
      up: up,
      machine_name: machine && machine.name,
      known: agent != nil or machine != nil,
      # Not running: the rows stay, still, with a dash, rather than come
      # and go with every turn.
      cpu: if(up, do: UI.Vitals.core_share(agent.cpu), else: "—"),
      memory: if(up, do: UI.Words.memory(agent.rss_kb), else: "—"),
      # On a scale that starts at nothing, so a flat 20% stands clear of a
      # flat 0: CPU against one whole core at least, memory against 2 GB at
      # least.
      disk: disk,
      cpu_line: bars(points(history, :cpu), 100),
      memory_line: bars(points(history, :rss_kb), 2_097_152)
    )
  end

  defp disk_tone(share) when is_number(share) and share >= 0.95, do: :bad
  defp disk_tone(share) when is_number(share) and share >= 0.9, do: :warn
  defp disk_tone(_share), do: nil

  defp points(history, key),
    do: for(%{at: at} = p <- history, is_number(p[key]), do: {at, p[key]})

  # Only a report from the machine it is on, or any while it is on none.
  @impl true
  def handle_info({:vitals, id}, %{assigns: %{machine: machine}} = socket)
      when machine in [nil, id],
      do: {:noreply, look(socket)}

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <.panel_group
      :if={@known or @path}
      label="Machine"
      identity={@machine_name}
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
        tone={disk_tone(@disk)}
        title="The disk of the machine this agent is on"
      />
    </.panel_group>
    """
  end
end
