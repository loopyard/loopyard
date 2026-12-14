defmodule LoopyardWeb.FleetLive do
  @moduledoc """
  The fleet in one look, for a window that is left open: every agent with its
  status, account, model and the Claude process behind it; every account with
  its limits; every machine. It keeps itself current, and every row opens the
  thing it is about at that thing's own address.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Accounts, Agents, Fleet, Machines}

  # Often enough that "3 min ago" stays true when nothing else changes.
  @every 5_000

  # Changes that arrive close together are read once.
  @settle 250

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Agents.subscribe()
      Accounts.subscribe()
      Machines.subscribe()
      Process.send_after(self(), :tick, @every)
    end

    {:ok, socket |> assign(due: false) |> look()}
  end

  defp look(socket) do
    fleet = Fleet.snapshot()
    assign(socket, fleet: fleet, due: false, page_title: title(fleet.agents))
  end

  # What a tab left in the background says about the fleet.
  defp title(agents) do
    case {waiting(agents), working(agents)} do
      {0, 0} -> "Inference"
      {0, n} -> "Inference · #{n} working"
      {1, _} -> "Inference · 1 needs you"
      {n, _} -> "Inference · #{n} need you"
    end
  end

  @impl true
  def handle_info(:tick, socket) do
    Process.send_after(self(), :tick, @every)
    {:noreply, look(socket)}
  end

  def handle_info(:look, socket), do: {:noreply, look(socket)}

  def handle_info(_changed, %{assigns: %{due: true}} = socket), do: {:noreply, socket}

  def handle_info(_changed, socket) do
    Process.send_after(self(), :look, @settle)
    {:noreply, assign(socket, due: true)}
  end

  # --- what the rows say ---

  defp working(agents), do: fleet_working(agents)
  defp waiting(agents), do: Enum.count(agents, & &1.status.waiting)

  # --- the page ---

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:fleet}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title="Inference"
      tabs
    >
      <.fleet_figures id="fleet-figures" fleet={@fleet} />

      <.section id="fleet-agents" label="Agents">
        <.empty :if={@fleet.agents == []} id="fleet-empty" title="Nothing running yet">
          Every agent shows here with what its process is using on its machine and what it
          spends of its account, so you can see at a glance what is busy and what it costs.
          <:action :if={@fleet.accounts != []}>
            <.link navigate={~p"/agents/new"} data-shell="sheet" class={button_class()}>
              New agent
            </.link>
          </:action>
        </.empty>
        <.board
          rows={@fleet.agents}
          prefix="fleet-agent-"
          at={@fleet.at}
          accounts={@fleet.accounts}
          machines={@fleet.machines}
        />
      </.section>

      <.section :if={@fleet.accounts != []} id="fleet-accounts" label="Accounts">
        <.tiles>
          <.account_tile
            :for={row <- @fleet.accounts}
            id={"fleet-account-" <> row.account.id}
            row={row}
            agents={@fleet.agents}
          />
        </.tiles>
      </.section>

      <.section id="fleet-machines" label="Machines">
        <.tiles>
          <.machine_tile
            :for={m <- @fleet.machines}
            id={"fleet-machine-" <> m.machine.id}
            m={m}
            fleet={@fleet}
          />
        </.tiles>
      </.section>

      <.section gutter>
        <.note small quiet>
          Spent is what Claude Code says each turn would have cost at API prices. On a subscription
          it is a measure of use, not a bill.
        </.note>
      </.section>
    </.shell>
    """
  end
end
