defmodule LoopyardWeb.MachinesLive do
  @moduledoc """
  The machines: which have a runner attached, what is on them, what they are
  running, and what each agent's processes take of the machine. It keeps
  itself current from the runners' reports.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Agents, Fleet, Machines, Vitals}

  # Changes that arrive close together are read once.
  @settle 250

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Machines.subscribe()
      Agents.subscribe()
    end

    {:ok,
     socket
     |> assign(page_title: "Machines", error: nil, made: nil, added: 0, address: nil, due: false)
     |> load()}
  end

  # The address this page was opened at is the one a runner should dial,
  # unless it is this machine's own name for itself, which no other machine
  # can reach.
  @impl true
  def handle_params(params, uri, socket) do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(uri)

    address =
      if host in ["localhost", "127.0.0.1", "::1"],
        do: nil,
        else: "#{scheme}://#{host}#{if port in [80, 443], do: "", else: ":#{port}"}"

    {:noreply, assign(socket, address: address, id: params["id"])}
  end

  defp load(socket) do
    fleet = Fleet.snapshot()

    assign(socket,
      fleet: fleet,
      machines: fleet.machines,
      agents: Enum.map(fleet.agents, & &1.agent),
      due: false
    )
  end

  @impl true
  def handle_event("add", %{"name" => name}, socket) do
    case Machines.create(name) do
      {:ok, {machine, token}} ->
        {:noreply,
         socket
         |> assign(made: %{name: machine.name, token: token}, error: nil)
         |> update(:added, &(&1 + 1))
         |> load()}

      {:error, text} ->
        {:noreply, assign(socket, error: text)}
    end
  end

  def handle_event("remove", %{"id" => id}, socket) do
    cond do
      Enum.any?(socket.assigns.agents, &(&1.machine_id == id)) ->
        {:noreply, put_flash(socket, :error, "Agents still live on that machine.")}

      match?({:error, _}, Machines.remove(id)) ->
        {:noreply, put_flash(socket, :error, "This machine cannot be removed.")}

      true ->
        {:noreply, socket |> load() |> push_patch(to: ~p"/machines")}
    end
  end

  @impl true
  def handle_info(:look, socket), do: {:noreply, load(socket)}
  def handle_info(_changed, %{assigns: %{due: true}} = socket), do: {:noreply, socket}

  def handle_info(_changed, socket) do
    Process.send_after(self(), :look, @settle)
    {:noreply, assign(socket, due: true)}
  end

  # The agents on a machine with what they took here in the last half hour,
  # as the machine's page lists them (the most memory first).
  defp vitals_agents(use, m) do
    for row <- use.agents,
        %{machine: machine} = vitals <- [Vitals.agent(row.agent.id)],
        machine == m.machine.id,
        do: {row.agent.name, ~p"/agents/#{row.agent.id}/process", vitals}
  end

  defp installed(facts) do
    [{"Claude Code", facts["claude"]}, {"Codex", facts["codex"]}, {"Xcode", facts["xcode"]}]
    |> Enum.filter(fn {_name, version} -> is_binary(version) end)
    |> Enum.map_join(" · ", fn {name, version} ->
      "#{name} #{version |> String.replace(~r/^(Xcode|codex-cli)\s*/i, "") |> String.replace(" (Claude Code)", "")}"
    end)
  end

  # Only said when it is off, and only about what it stops: a picture of the
  # Mac's own screen or of a Mac app's window. A web page in a headless
  # browser and an app in the iOS Simulator are pictured without it.
  defp screen_capture(%{"screen_capture" => false} = facts) do
    app = facts["screen_capture_app"] || "the app Loopyard was started from"

    "Agents here can take pictures of web pages (in a headless browser) and of the iOS " <>
      "Simulator. To let them picture this Mac's own screen and app windows too, allow " <>
      "#{app} under System Settings → Privacy & Security → Screen Recording, " <>
      "then start Loopyard again."
  end

  defp screen_capture(_facts), do: nil

  # What to type on the machine being added. The token is not part of it: a
  # command line shows in the process list and stays in shell history.
  defp join_command(address, name) do
    url = address || "http://ADDRESS:#{Application.get_env(:loopyard, :port, 4040)}"

    name =
      if name =~ ~r/\A[\w.-]+\z/, do: name, else: "'" <> String.replace(name, "'", "'\\''") <> "'"

    "curl -fsSL #{url}/install.sh | sh -s -- #{name}"
  end

  @impl true
  def render(%{live_action: :show} = assigns) do
    m = Enum.find(assigns.machines, &(&1.machine.id == assigns.id))
    use = m && Fleet.machine(assigns.fleet, m)
    assigns = assign(assigns, m: m, use: use, vitals: m && Vitals.machine(m.machine.id))

    ~H"""
    <.shell
      active={:machines}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
      title={@m && @m.machine.name}
      hero
      back={~p"/machines"}
      back_label="Machines"
    >
      <:action :if={@m}><.attached m={@m} /></:action>
      <:sub :if={@m}>
        <.note class="pt-1">
          {[
            @m.machine.local && "The machine Loopyard itself runs on",
            @m.attached && machine_kind(@m.facts)
          ]
          |> Enum.filter(& &1)
          |> Enum.join(" · ")}
        </.note>
      </:sub>
      <p :if={!@m} class="px-3 text-body">There is no such machine.</p>
      <div :if={@m && !@m.attached} class="max-w-2xl space-y-2 px-3">
        <p :if={@m.outdated} class="text-body">
          Its runner is from another version of Loopyard and was turned away. Run the install line on that machine again to bring it up to date.
        </p>
        <.note :if={!@m.outdated}>No runner is attached. Agents here wait until one is.</.note>
      </div>

      <.figures :if={@m && @m.attached && @m.vitals} id="machine-figures">
        <.annunciator label="Load" tone={@use.load && @use.cores && busy_tone(@use.load / @use.cores)}>
          {load_average(@use.load) || "–"}
          <:note>{if @use.cores, do: "on #{@use.cores} cores", else: "cores not reported"}</:note>
          <:foot :if={@use.load && @use.cores}>
            <.gauge
              used={min(@use.load / @use.cores, 1.0)}
              tone={busy_tone(@use.load / @use.cores)}
              label="Load"
            />
          </:foot>
        </.annunciator>
        <.annunciator
          label="Memory"
          tone={@use.total_kb && @use.used_kb && busy_tone(@use.used_kb / @use.total_kb)}
        >
          {memory(@use.used_kb || @use.agents_kb) || "–"}
          <:note>
            {if @use.total_kb, do: "of #{memory(@use.total_kb)}", else: "for agents"}
          </:note>
          <:foot :if={@use.total_kb && @use.used_kb}>
            <.gauge
              used={@use.used_kb / @use.total_kb}
              tone={busy_tone(@use.used_kb / @use.total_kb)}
              label="Memory"
            />
          </:foot>
        </.annunciator>
        <.annunciator label="Agents up" tone={@use.up > 0 && :good}>
          {@use.up}
          <:note>{processes(@use.processes)} under them</:note>
        </.annunciator>
        <.annunciator label="Runner">
          {memory(@use.runner_kb) || "–"}
          <:note>Loopyard's own process</:note>
        </.annunciator>
      </.figures>

      <.section :if={@m && @m.attached && @m.vitals} id="machine-memory" label="Memory by agent">
        <div class="max-w-3xl">
          <.memory_reading use={@use} />
        </div>
        <.note :if={@use.up == 0} quiet class="px-3 pt-3">No agent has a process up here.</.note>
      </.section>

      <.section
        :if={@m && @m.attached && @vitals}
        id="machine-vitals"
        label="CPU and memory, last 30 minutes"
      >
        <LoopyardWeb.UI.Vitals.machine_vitals vitals={@vitals} agents={vitals_agents(@use, @m)} />
      </.section>

      <.section :if={@m} label={"Agents on " <> @m.machine.name}>
        <.note :if={@use.agents == []} quiet class="px-3">None.</.note>
        <.board
          rows={@use.agents}
          prefix="machine-agent-"
          at={@fleet.at}
          accounts={@fleet.accounts}
        />
      </.section>

      <.section :if={@m} id="machine-folders" label="Folders agents may use">
        <div class="max-w-2xl space-y-2">
          <.rows :if={machine_folders(@m.machine)}>
            <.row :for={folder <- machine_folders(@m.machine)}>
              <span class="literal">{folder}</span>
            </.row>
          </.rows>
          <.note :if={machine_folders(@m.machine)} small quiet class="px-3">
            Agents can be started in these folders and the folders inside them. This is where they
            start, not a fence: Claude Code can still reach other folders, asking first as it always does.
          </.note>
          <.note :if={!machine_folders(@m.machine)} class="px-3">
            {machine_folders_unknown()}.
          </.note>
        </div>
      </.section>

      <.section :if={@m && @m.attached} label="What it is">
        <div class="max-w-2xl space-y-2">
          <.facts facts={[
            {"System", machine_kind(@m.facts)},
            {"Installed", installed(@m.facts)},
            {"Now", @m.vitals && vitals(@m.vitals, @m.facts)}
          ]} />
          <.note :if={screen_capture(@m.facts)} small class="px-3">
            {screen_capture(@m.facts)}
          </.note>
        </div>
      </.section>
      <:side :if={@m && !@m.machine.local}>
        <.section label="This machine" gutter>
          <.note>To update it or start its runner again, run this there:</.note>
          <.code text={join_command(@address, @m.machine.name)} />
          <.button
            kind={:danger}
            phx-click="remove"
            phx-value-id={@m.machine.id}
            data-confirm={"Remove #{@m.machine.name}?"}
          >
            Remove machine
          </.button>
        </.section>
      </:side>
    </.shell>
    """
  end

  def render(%{live_action: :new} = assigns) do
    ~H"""
    <.shell
      active={:machines}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
      narrow
      title="Add a machine"
      back={~p"/machines"}
      back_label="Machines"
    >
      <div class="px-3">
        <.note class="pb-4">
          A machine is anything a runner runs on: another Mac, a Linux server, a VM. Name it here and
          you get one line to run there, which installs Loopyard and joins it. It needs Claude Code,
          and does not need to be signed in to Claude.
        </.note>
        <form id="add-machine" phx-submit="add" class="space-y-4">
          <.alert :if={@error}>{@error}</.alert>
          <.field label="Name">
            <.input id={"machine-name-#{@added}"} name="name" autocomplete="off" />
          </.field>
          <.button type="submit" kind={:primary}>Add machine</.button>
        </form>
      </div>
      <.section :if={@made} id="made" label={"Join " <> @made.name} gutter>
        <p class="text-body">
          Run this on that machine. It works out what the machine is, fetches Loopyard from here and starts its runner:
        </p>
        <.code text={join_command(@address, @made.name)} />
        <.note :if={!@address} small>
          You opened this page on this machine itself, at an address no other machine can reach.
          Put the address the other machine would use in place of ADDRESS, and start Loopyard
          with --bind so that it can be reached there.
        </.note>
        <p class="text-body">It asks for this join token, which is shown once:</p>
        <.code id="join-token" text={@made.token} />
      </.section>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <.shell active={:machines} socket={@socket} me={assigns[:me]} flash={@flash} title="Machines" tabs>
      <:action>
        <.link navigate={~p"/machines/new"} class={button_class(:primary)}>Add a machine</.link>
      </:action>
      <.tiles>
        <.machine_tile
          :for={m <- @machines}
          id={"machine-" <> m.machine.id}
          m={m}
          fleet={@fleet}
        />
      </.tiles>
    </.shell>
    """
  end
end
