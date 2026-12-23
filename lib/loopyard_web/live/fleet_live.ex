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
      {0, 0} -> "Agents"
      {0, n} -> "Agents · #{n} working"
      {1, _} -> "Agents · 1 needs you"
      {n, _} -> "Agents · #{n} need you"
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
      title="Agents"
      tabs
      add={~p"/agents/new"}
      add_label="New agent"
    >
      <LoopyardWeb.UI.Home.agents_day :if={@fleet.agents != []} fleet={@fleet} />

      <div id="fleet-agents">
        <.empty :if={@fleet.agents == []} id="fleet-empty" title="No agents yet">
          {if @fleet.accounts == [],
            do: "Connect an account to start your first agent.",
            else: "Start an agent to see its activity here."}
          <:action :if={@fleet.accounts == []}>
            <.link navigate={~p"/accounts/new"} data-shell="push" class={button_class()}>
              Add an account
            </.link>
          </:action>
          <:action :if={@fleet.accounts != []}>
            <.link navigate={~p"/agents/new"} data-shell="sheet" class={button_class()}>
              New agent
            </.link>
          </:action>
        </.empty>
        <.board
          :if={@fleet.agents != []}
          rows={@fleet.agents}
          prefix="fleet-agent-"
          at={@fleet.at}
          accounts={@fleet.accounts}
          machines={@fleet.machines}
        />
      </div>
      <%!-- What every agent may do without asking: theirs, so here. --%>
      <.rows class="mt-apart max-w-2xl">
        <.destination
          id="fleet-permissions"
          navigate={~p"/permissions"}
          icon={:lock}
          label="Permissions"
          detail={LoopyardWeb.PermissionsLive.summary()}
        />
      </.rows>
    </.shell>
    """
  end
end
