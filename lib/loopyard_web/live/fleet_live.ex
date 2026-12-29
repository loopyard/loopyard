defmodule LoopyardWeb.FleetLive do
  @moduledoc """
  The fleet in one look, for a window that is left open: every agent with its
  status, account, model and the Claude process behind it; every account with
  its limits; every machine. It keeps itself current, and every row opens the
  thing it is about at that thing's own address.

  The same page is one machine's agents (`/machines/:id/agents`) and one
  account's (`/accounts/:id/agents`): only those, their own spend, said in
  the title, with the way to them all.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Accounts, Agents, Fleet, Machines}

  # Often enough that "3 min ago" stays true when nothing else changes.
  @every 5_000

  # Changes that arrive close together are read once.
  @settle 250

  @impl true
  def mount(params, _session, socket) do
    if connected?(socket) do
      Agents.subscribe()
      Accounts.subscribe()
      Machines.subscribe()
      Process.send_after(self(), :tick, @every)
    end

    {:ok, socket |> assign(due: false, of: params["id"]) |> look()}
  end

  defp look(socket) do
    all = Fleet.snapshot()

    case scope(socket.assigns.live_action, socket.assigns.of, all) do
      :gone ->
        # Removed, or never there: the list it would be in.
        push_navigate(socket,
          to: if(socket.assigns.live_action == :account, do: ~p"/inference", else: ~p"/machines")
        )

      scope ->
        fleet = if scope, do: Fleet.only(all, scope.keep?), else: all

        assign(socket,
          fleet: fleet,
          all: length(all.agents),
          scope: scope,
          due: false,
          page_title: title(fleet.agents, scope)
        )
    end
  end

  # What the page is kept to: a machine's agents, an account's, or nothing.
  defp scope(:machine, id, all) do
    case Enum.find(all.machines, &(&1.machine.id == id)) do
      nil ->
        :gone

      %{machine: machine} ->
        %{
          name: machine.name,
          whose: "this machine's",
          back: ~p"/machines/#{id}",
          new: ~p"/agents/new?machine=#{id}",
          active: :machines,
          keep?: &(&1.agent.machine_id == id)
        }
    end
  end

  defp scope(:account, id, all) do
    case Enum.find(all.accounts, &(&1.account.id == id)) do
      nil ->
        :gone

      %{account: account} ->
        %{
          name: account.name,
          whose: "this account's",
          back: ~p"/accounts/#{id}",
          new: ~p"/agents/new",
          active: :accounts,
          keep?: &(&1.agent.account_id == id)
        }
    end
  end

  defp scope(_action, _id, _all), do: nil

  defp titled(nil), do: "Agents"
  defp titled(scope), do: "Agents on #{scope.name}"

  # What a tab left in the background says about the fleet.
  defp title(agents, scope) do
    heading = titled(scope)

    case {waiting(agents), working(agents)} do
      {0, 0} -> heading
      {0, n} -> "#{heading} · #{n} working"
      {1, _} -> "#{heading} · 1 needs you"
      {n, _} -> "#{heading} · #{n} need you"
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
      active={if @scope, do: @scope.active, else: :fleet}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title={titled(@scope)}
      tabs={!@scope}
      back={@scope && @scope.back}
      back_label={@scope && @scope.name}
      add={if @scope, do: @scope.new, else: ~p"/agents/new"}
      add_label="New agent"
    >
      <:sub :if={@scope}>
        <.scope
          to={~p"/activity"}
          shown={@scope.whose}
          all={if @all == 1, do: "every agent", else: "all #{@all} agents"}
        />
      </:sub>
      <LoopyardWeb.UI.Home.agents_day :if={@fleet.agents != []} fleet={@fleet} />

      <div id="fleet-agents">
        <.empty
          :if={@fleet.agents == []}
          id="fleet-empty"
          title={if @scope, do: "None here yet", else: "No agents yet"}
        >
          {if @fleet.accounts == [],
            do: "Connect an account to start your first agent.",
            else: "Start an agent to see its activity here."}
          <:action :if={@fleet.accounts == []}>
            <.link navigate={~p"/accounts/new"} data-shell="push" class={button_class()}>
              Add an account
            </.link>
          </:action>
          <:action :if={@fleet.accounts != []}>
            <.link
              navigate={if @scope, do: @scope.new, else: ~p"/agents/new"}
              data-shell="sheet"
              class={button_class()}
            >
              New agent
            </.link>
          </:action>
        </.empty>
        <.board
          :if={@fleet.agents != []}
          rows={@fleet.agents}
          prefix="fleet-agent-"
          at={@fleet.at}
          accounts={if @live_action == :account, do: [], else: @fleet.accounts}
          machines={if @live_action == :machine, do: [], else: @fleet.machines}
        />
      </div>
      <%!-- What every agent may do without asking: theirs, so here. --%>
      <.rows :if={!@scope} class="mt-apart max-w-2xl">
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
