defmodule LoopyardWeb.AgentVitalsLive do
  @moduledoc """
  What an agent's process takes, beside it: the machine it is on, then CPU
  and memory, each a line over the last half hour and its figure now. A LiveView of its own inside the agent's
  page, so a runner's report every few seconds redraws these rows and nothing
  else. Empty while the agent has no process up.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Machines, Vitals}
  alias LoopyardWeb.UI

  @impl true
  def mount(_params, %{"id" => id}, socket) do
    if connected?(socket), do: Vitals.subscribe()
    {:ok, socket |> assign(id: id) |> look(), layout: false}
  end

  defp look(socket) do
    agent = Vitals.agent(socket.assigns.id)
    machine = agent && Machines.get(agent.machine)
    up = match?(%{now: true}, agent)
    history = (agent && agent.history) || []

    assign(socket,
      machine: agent && agent.machine,
      up: up,
      machine_name: machine && machine.name,
      cpu: up && UI.Vitals.core_share(agent.cpu),
      memory: up && UI.Words.memory(agent.rss_kb),
      # On a scale that starts at nothing, so a flat 20% stands clear of a
      # flat 0: CPU against one whole core at least, memory against 2 GB at
      # least.
      cpu_line: area_path(points(history, :cpu), 100),
      memory_line: area_path(points(history, :rss_kb), 2_097_152)
    )
  end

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
      :if={@up}
      label="Machine"
      identity={@machine_name}
      navigate={~p"/agents/#{@id}/process"}
      title="This agent's process"
      data-agent-vitals
    >
      <.panel_stat label="CPU" figure={@cpu} area={@cpu_line} title="Over the last 30 minutes" />
      <.panel_stat
        label="Memory"
        figure={@memory}
        area={@memory_line}
        title="Over the last 30 minutes"
      />
    </.panel_group>
    """
  end
end
