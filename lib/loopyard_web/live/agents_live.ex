defmodule LoopyardWeb.AgentsLive do
  @moduledoc "The agents and the Home dashboard."
  use LoopyardWeb, :live_view

  import LoopyardWeb.UI.Home

  alias Loopyard.{Accounts, Agents, Fleet, Machines}
  alias Loopyard.Inference.Providers

  @doc "The default agent's initial models."
  def models, do: models(nil)

  @doc "Initial choices before the harness reports its model list."
  def models(account), do: Providers.for_account(account).models

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Agents.subscribe()
      Accounts.subscribe()
      Machines.subscribe()
      Loopyard.Ports.subscribe()
      LoopyardWeb.Presence.subscribe()
      Loopyard.Remote.subscribe()
      Loopyard.Updates.subscribe()
    end

    {:ok,
     socket
     |> assign(remote: Loopyard.Remote.status(), through?: LoopyardWeb.Remote.relayed?(socket))
     # A browser starts on the agents, as the app's sidebar is (on a phone
     # the column is the whole page); Home is `/home`, one step in from
     # their top. The app keeps Home as its start, with its own switcher.
     |> assign(app: LoopyardWeb.Shell.app?(socket))
     |> assign(
       page_title: loopyard_name(),
       people: LoopyardWeb.Presence.people()
     )
     |> load()}
  end

  # Home's title, as on the column's card that leads here: this
  # Loopyard's one name (`Loopyard.name/0`).
  defp loopyard_name, do: Loopyard.name()

  defp load(socket) do
    agents = Agents.list()

    assign(socket,
      agents: agents,
      statuses: Map.new(agents, &{&1.id, Agents.status(&1)}),
      accounts: Accounts.list(),
      machines: Machines.list(),
      groups: Agents.groups(),
      devices:
        if(match?(%{id: _}, socket.assigns[:person]),
          do: Loopyard.People.devices(socket.assigns.person.id),
          else: []
        ),
      ports: length(Loopyard.Ports.list()),
      fleet: Fleet.snapshot(),
      deploy: Loopyard.Deploy.Record.last(),
      updates: Loopyard.Updates.view()
    )
  end

  @impl true
  def handle_info({:agent_status, id, status}, socket) do
    socket = update(socket, :statuses, &Map.put(&1, id, status))
    # The figures follow, once for changes that arrive close together.
    unless socket.assigns[:due], do: Process.send_after(self(), :look, 250)
    {:noreply, assign(socket, due: true)}
  end

  def handle_info(:look, socket),
    do: {:noreply, assign(socket, due: false, fleet: Fleet.snapshot())}

  def handle_info(%{event: "presence_diff"}, socket),
    do: {:noreply, assign(socket, people: LoopyardWeb.Presence.people())}

  def handle_info(:remote, socket),
    do: {:noreply, assign(socket, remote: Loopyard.Remote.status())}

  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:agents}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title={loopyard_name()}
      home={@app or @live_action != :home}
      list_first={not @app and @live_action == :index}
      settings
      tabs
      back={if not @app and @live_action == :home, do: "/"}
      back_label={if not @app and @live_action == :home, do: "Agents"}
      add={
        # Beside the app's sidebar a new agent is in the toolbar over that
        # column (`RailLive`): a second plus at the window's far end said
        # the same thing.
        if assigns[:panes] != true,
          do: if(@accounts == [], do: ~p"/accounts/new", else: ~p"/agents/new")
      }
      add_label={if @accounts == [], do: "Add an account", else: "New agent"}
    >
      <%!-- New agent lives in the desktop rail or the phone toolbar. --%>
      <%!-- Nothing here yet: what Loopyard is for, and the one next step. --%>
      <.empty :if={@accounts == []} id="home-empty" title="Connect an account">
        Agents run on your own account with Claude, Codex or Gemini.
        <:action>
          <.link navigate={~p"/accounts/new"} data-shell="push" class={button_class(:primary)}>
            Connect
          </.link>
        </:action>
      </.empty>
      <.empty :if={@accounts != [] and @agents == []} id="home-empty" title="No agents yet">
        Start a conversation with {LoopyardWeb.UI.Words.provider_names()} in a project folder.
        <:action>
          <.link navigate={~p"/agents/new"} data-shell="sheet" class={button_class(:primary)}>
            New agent
          </.link>
        </:action>
      </.empty>
      <%!-- Home: each thing Loopyard has, drawn so it is known at a
      glance, each heading opening the whole of it. --%>
      <div :if={@fleet} id="home-summaries" class="space-y-apart pb-major">
        <LoopyardWeb.UpdateLine.home
          :if={Loopyard.People.owner?(assigns[:person])}
          machines={LoopyardWeb.UpdateLine.long(@updates, @fleet.machines)}
        />
        <.home_cards
          :if={@accounts != []}
          fleet={@fleet}
          through?={@through?}
          device={assigns[:device]}
        />
        <.home_agents
          :if={@accounts != [] and @agents != []}
          fleet={@fleet}
          people={@people}
          me={assigns[:person]}
        />
        <.home_machines :if={@accounts != [] and length(@fleet.machines) > 1} fleet={@fleet} />
        <.home_reach
          remote={@remote}
          devices={@devices}
          ports={@ports}
          setup?={@accounts == []}
          others={max(length(Loopyard.People.list()) - 1, 0)}
        />
        <.home_apps :if={!@app} />
        <LoopyardWeb.DeployLine.deploy_line id="home-deploy-line" last={@deploy} />
        <.home_grow :if={@accounts != []} owner?={Loopyard.People.owner?(assigns[:person])} />
      </div>
    </.shell>
    """
  end
end
