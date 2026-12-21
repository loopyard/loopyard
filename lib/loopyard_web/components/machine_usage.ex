defmodule LoopyardWeb.MachineUsage do
  @moduledoc """
  The host's last report, read when the Machine row opens. Using the same
  shares as Home keeps CPU relative to all cores. A closed menu doesn't
  need a live subscription to each machine report.
  """
  use Phoenix.LiveComponent
  import LoopyardWeb.UI.Panel
  import LoopyardWeb.UI.Words, only: [percent_text: 1]
  alias LoopyardWeb.UI.Home

  @impl true
  def update(assigns, socket) do
    socket =
      if socket.assigns[:machine] == assigns.machine,
        do: socket,
        else: assign(socket, reading: nil)

    {:ok, assign(socket, assigns)}
  end

  @impl true
  def handle_event("read", _, socket) do
    machine = socket.assigns.machine

    reading =
      if Loopyard.Machines.attached?(machine.id),
        do: Home.pool([%{machine: machine, attached: true}]),
        else: :offline

    {:noreply, assign(socket, reading: reading)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id} class="pb-near">
      <.panel_group>
        <.panel_fact label="Name">{@machine.name || @machine.id}</.panel_fact>
        <.panel_fact :if={@path} label="Path" mono title={@path}>{@path}</.panel_fact>
        <.panel_fact :if={@reading == :offline} label="Status">Offline</.panel_fact>
        <.panel_fact :if={match?(%{on: 0}, @reading)} label="Status">No readings yet</.panel_fact>
        <%= if match?(%{on: 1}, @reading) do %>
          <.panel_stat
            :for={
              {label, metric} <- [
                {"CPU", @reading.cpu},
                {"Memory", @reading.mem},
                {"Disk", @reading.disk}
              ]
            }
            label={label}
            used={metric && metric.share}
            figure={metric && percent_text(metric.share) <> "%"}
            tone={metric && hd(metric.parts).tone}
          />
        <% end %>
      </.panel_group>
    </div>
    """
  end
end
