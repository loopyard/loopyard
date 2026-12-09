defmodule LoopyardWeb.AgentVitalsLive do
  @moduledoc """
  One line beside an agent: what its process takes now and where, as
  `CPU 12% · RAM 480 MB on studio`. A LiveView of its own inside the agent's
  page, so a runner's report every few seconds redraws this line and nothing
  else. Empty while the agent has no process up.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Machines, Vitals}

  @impl true
  def mount(_params, %{"id" => id}, socket) do
    if connected?(socket), do: Vitals.subscribe()
    {:ok, socket |> assign(id: id) |> look(), layout: false}
  end

  defp look(socket) do
    agent = Vitals.agent(socket.assigns.id)
    machine = agent && Machines.get(agent.machine)

    assign(socket,
      machine: agent && agent.machine,
      line: LoopyardWeb.UI.Vitals.agent_line(agent, machine && machine.name)
    )
  end

  # Only a report from the machine it is on, or any while it is on none.
  @impl true
  def handle_info({:vitals, id}, %{assigns: %{machine: machine}} = socket)
      when machine in [nil, id],
      do: {:noreply, look(socket)}

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <div :if={@line} class="flex items-baseline gap-3">
      <dt class={["w-14 flex-none", quiet_class()]}>Process</dt>
      <dd data-agent-vitals class="min-w-0 flex-1">{@line}</dd>
    </div>
    """
  end
end
