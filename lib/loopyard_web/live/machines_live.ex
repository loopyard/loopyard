defmodule LoopyardWeb.MachinesLive do
  @moduledoc """
  The machines: which have a runner attached, what is on them, what they are
  running, and what each agent's processes take of the machine. It keeps
  itself current from the runners' reports.

  Adding a machine, setting one up again and removing one are an owner's:
  a machine runs agents with the accounts' sign-ins, so which machines
  hold a key here is the owners' to say, as remote access is. Anyone here
  may rename one, install a coding agent on it and pin or unpin the
  version agents use, as they may rename an account or an agent: none of
  that changes which machines are trusted.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Agents, Fleet, Machines, People, Vitals}
  alias LoopyardWeb.{Flow, InstallController}
  @kinds Loopyard.AgentVersions.kinds()
  alias LoopyardWeb.UI.Vitals, as: UIVitals

  import LoopyardWeb.UI.Vitals,
    only: [portrait: 1, chart: 1, users: 1, machine_share: 2, storage: 1, round_memory: 1]

  # Changes that arrive close together are read once.
  @settle 250

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Machines.subscribe()
      Agents.subscribe()
      Vitals.subscribe()
      Loopyard.Installs.subscribe()
      Loopyard.AgentVersions.subscribe()
    end

    {:ok,
     socket
     |> assign(
       page_title: "Machines",
       owner?: People.owner?(socket.assigns.person),
       code: nil,
       joined: nil,
       address: nil,
       due: false,
       installs: %{}
     )
     |> load()}
  end

  # The address a machine joins at: the one this page was opened at, which
  # reaches this server from where the person is (through the relay too),
  # unless that is this machine's own name for itself. Then it is the first
  # address this server has on its own network, or its address at the
  # relay.
  #
  # A line made on one machine's page is that page's: another page starts
  # with none.
  @impl true
  def handle_params(params, uri, socket) do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(uri)

    address =
      cond do
        Loopyard.Remote.relayed?(host) ->
          relay_origin()

        scheme == "https" and host not in ["localhost", "127.0.0.1", "::1"] ->
          "https://#{host}#{if port == 443, do: "", else: ":#{port}"}"

        network = List.first(Loopyard.Connect.browser_addresses()) ->
          elem(network, 0)

        true ->
          relay_origin()
      end

    socket =
      if {socket.assigns.live_action, params["id"]} != socket.assigns[:page],
        do: assign(socket, code: nil, joined: nil),
        else: socket

    socket =
      assign(socket,
        address: address,
        id: params["id"],
        page: {socket.assigns.live_action, params["id"]}
      )

    {:noreply, assign(socket, page_title: title(socket.assigns))}
  end

  defp relay_origin do
    if relay = Loopyard.Remote.address(),
      do: "https://" <> String.replace_suffix(relay, ":443", "")
  end

  # The page's title is what its heading says.
  defp title(%{live_action: :new}), do: "Add a machine"

  defp title(%{live_action: :show, id: id, machines: machines}) do
    case Enum.find(machines, &(&1.machine.id == id)) do
      %{machine: %{name: name}} -> name
      nil -> "Machines"
    end
  end

  defp title(_), do: "Machines"

  defp load(socket) do
    fleet = Fleet.snapshot()

    assign(socket,
      fleet: fleet,
      machines: fleet.machines,
      agents: Enum.map(fleet.agents, & &1.agent),
      ports: Loopyard.Ports.list(),
      due: false
    )
  end

  # A machine runs agents with the accounts' sign-ins: adding one, giving
  # one a new key and removing one are an owner's (the moduledoc).
  @impl true
  def handle_event(event, _params, %{assigns: %{owner?: false}} = socket)
      when event in ["invite", "rejoin", "remove"],
      do: {:noreply, socket}

  # A new line replaces the one this page made before, which stops working.
  def handle_event("invite", _params, socket),
    do: {:noreply, assign(socket, code: Machines.invite(nil, socket.assigns.code), joined: nil)}

  def handle_event("rename", %{"machine" => id, "name" => name}, socket) do
    case Machines.rename(id, name) do
      :ok -> {:noreply, load(socket)}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  # Agents of that kind stay on this version, or roll forward again.
  def handle_event("pin", %{"name" => name, "version" => version}, socket)
      when name in @kinds do
    Loopyard.AgentVersions.pin(name, version |> String.split(" ") |> hd())
    {:noreply, load(socket)}
  end

  def handle_event("unpin", %{"name" => name}, socket) when name in @kinds do
    Loopyard.AgentVersions.unpin(name)
    {:noreply, load(socket)}
  end

  def handle_event("install", %{"id" => id, "name" => name}, socket) do
    case Loopyard.Installs.start(id, name) do
      :ok -> {:noreply, socket}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  # A new join line for a machine already added: it joins again with a new
  # key, and whatever held the old one is let go.
  def handle_event("rejoin", %{"id" => id}, socket) do
    case Machines.invite(id, socket.assigns.code) do
      code when is_binary(code) -> {:noreply, assign(socket, code: code)}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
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
  # An install's next line: shown at once, however busy the rest is.
  def handle_info({:install, {machine_id, name}, install}, socket),
    do:
      {:noreply,
       assign(socket, installs: Map.put(socket.assigns.installs, {machine_id, name}, install))}

  # The machine this page's line was for has joined: said here at once.
  def handle_info({:machines, {:joined, code, id}}, %{assigns: %{code: code}} = socket),
    do: {:noreply, socket |> assign(joined: id) |> load()}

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

  # A machine's figures, its cores from its runner's facts when its reports
  # do not say them (a runner from before they did).
  defp machine_vitals(m) do
    case Vitals.machine(m.machine.id) do
      %{cpus: nil} = vitals -> %{vitals | cpus: m.facts["cores"]}
      vitals -> vitals
    end
  end

  defp cpu_figure(%{cpu: cpu, cpus: cpus}) when is_number(cpu), do: machine_share(cpu, cpus)

  defp cpu_figure(%{load: load, cpus: cpus}) when is_number(load) and is_integer(cpus),
    do: "#{round(load / cpus * 100)}%"

  defp cpu_figure(_), do: nil

  defp cpu_tone(%{cpu: cpu, cpus: cpus}) when is_number(cpu) and is_integer(cpus),
    do: share_tone(cpu, cpus * 100)

  defp cpu_tone(%{load: load, cpus: cpus}) when is_number(load) and is_integer(cpus),
    do: share_tone(load, cpus)

  defp cpu_tone(_), do: nil

  # Colour only when it says something: a warning or trouble.
  defp share_tone(used, total) when is_number(used) and is_number(total) and total > 0 do
    case busy_tone(used / total) do
      :good -> nil
      tone -> tone
    end
  end

  defp share_tone(_, _), do: nil

  defp now_sum(agents, key),
    do: Enum.sum(for {_, _, %{now: true} = a} <- agents, is_number(a[key]), do: a[key])

  defp cpu_legend(%{cpu: cpu, cpus: cpus} = vitals, %{cpu_by: :cpu}, agents)
       when is_number(cpu) do
    mine = min(now_sum(agents, :cpu), cpu)

    [
      {:part, "Agents", machine_share(mine, cpus)},
      {:whole, "Everything else", machine_share(cpu - mine, cpus)},
      is_integer(cpus) && {:free, "Idle", machine_share(max(cpus * 100 - cpu, 0), cpus)},
      vitals.load && {nil, "Load", load_average(vitals.load)}
    ]
    |> Enum.filter(& &1)
  end

  defp cpu_legend(vitals, _series, _agents) do
    if vitals.load, do: [{:whole, "Load", load_average(vitals.load)}], else: []
  end

  defp memory_legend(%{mem_used_kb: used} = vitals, agents) when is_integer(used) do
    mine = min(now_sum(agents, :rss_kb), used)

    [
      mine > 0 && {:part, "Agents", memory(mine)},
      {:whole, "Everything else", memory(used - mine)},
      vitals.mem_available_kb && {:free, "Free", memory(vitals.mem_available_kb)}
    ]
    |> Enum.filter(&(&1 && elem(&1, 2)))
  end

  defp memory_legend(_vitals, _agents), do: []

  # A share of the disk, as the legend says it beside the figure.
  defp disk_percent(kb, total) when is_number(total) and total > 0,
    do: LoopyardWeb.UI.Words.percent_text(kb / total) <> "%"

  defp disk_percent(_kb, _total), do: ""

  # The coding agents Loopyard runs, each as this machine has it: its
  # version, or a button to install it, or the install going on.
  defp coding_agents(m, installs) do
    for provider <- Loopyard.Installs.providers() do
      name = provider.kind
      title = provider.cli
      tool = LoopyardRunner.Tools.tool(name)
      have = provider.launch.current_version(m.facts) || (tool.fact && m.facts[tool.fact])
      install = installs[{m.machine.id, name}] || Loopyard.Installs.state(m.machine.id, name)

      version = if is_binary(have), do: String.replace(have, " (#{title})", "")

      %{
        name: name,
        title: title,
        have: version,
        phase: install && install.phase,
        line: install && List.last(install.lines),
        pin: Loopyard.AgentVersions.info(name)
      }
    end
  end

  defp pinned_line(%{auto: true, pin: pin, from: from}) when is_binary(from),
    do: "Pinned to #{pin}: #{from} did not start, so agents went back"

  defp pinned_line(%{pin: pin}), do: "Pinned to #{pin}. Agents stay on it until unpinned"

  defp version?(text), do: text =~ ~r/\A\d+\.\d+\.\d+/

  defp installed(facts) do
    # The coding agents have a section of their own; this is the rest.
    [{"Xcode", facts["xcode"]}]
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

  # Where Add a machine is: making the line, running it, or done.
  defp step(nil, _joined), do: 1
  defp step(_code, nil), do: 2
  defp step(_code, _joined), do: 4

  defp joined(_machines, nil), do: nil

  defp joined(machines, id) do
    case Enum.find(machines, &(&1.machine.id == id)) do
      %{machine: machine} -> machine
      nil -> nil
    end
  end

  defp owner_only, do: "Only an owner adds, sets up again or removes a machine."

  # The end of a machine's key, as its runner printed it when it joined,
  # for whoever ran the line to see the right machine joined. Nil for this
  # machine, which has no key of its own.
  defp key_words(%{key: key}) when is_binary(key),
    do: "Its key ends …#{Loopyard.Pin.tail(key)}, as the join line printed on that machine."

  defp key_words(_machine), do: nil

  # How a machine's runner is linked, in words: nil when none is attached,
  # and for this machine itself, which says so already.
  defp linked(%{attached: true, via: :direct, facts: facts}),
    do: if(from = facts["address"], do: "Direct, from #{from}", else: "Direct")

  defp linked(%{attached: true, via: :relayed}), do: "Through the relay"
  defp linked(_m), do: nil

  # A machine turned away through the relay: the one thing on the list in
  # colour, and the way to what would let it in.
  attr :m, :map, required: true

  defp needs_remote(assigns) do
    ~H"""
    <span :if={@m.refused == :needs_remote_access} class={tone_class(:bad)}>
      Through the relay needs
      <.link navigate={~p"/remote/subscription"} class="underline">remote access</.link>
    </span>
    """
  end

  # The line to run there, for this page's code, or nil when no other
  # machine could reach this server.
  defp join_line(address, code) do
    if address && code && reachable?(), do: InstallController.line(address, code)
  end

  # Whether a machine anywhere could link: directly or through the relay.
  defp reachable?, do: Loopyard.RunnerLink.link_port() != nil or Loopyard.Remote.address() != nil

  # What the line is waiting on, while it is not a line.
  defp no_line(address) do
    cond do
      not reachable?() ->
        "#{Flow.name()} is not listening for machines: the port for them was taken when it " <>
          "started. Its log says which; start it again on another --port, or turn on remote access."

      address == nil ->
        "#{Flow.name()} is listening on this computer only, so no other machine can reach it. " <>
          "Start it with --lan, or turn on remote access, then come back here."

      true ->
        nil
    end
  end

  @impl true
  def render(%{live_action: :show} = assigns) do
    m = Enum.find(assigns.machines, &(&1.machine.id == assigns.id))
    use = m && Fleet.machine(assigns.fleet, m)
    vitals = m && machine_vitals(m)
    agent_vitals = if vitals, do: vitals_agents(use, m), else: []

    assigns =
      assign(assigns,
        m: m,
        use: use,
        vitals: vitals,
        agent_vitals: agent_vitals,
        series: vitals && UIVitals.series(vitals, Enum.map(agent_vitals, &elem(&1, 2)))
      )

    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:machines}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title={@m && @m.machine.name}
      back={~p"/machines"}
      back_label="Machines"
    >
      <:action :if={@m}><.attached m={@m} /></:action>
      <:sub :if={@m && @m.machine.local}>
        <.note class="pt-minor">The machine Loopyard itself runs on</.note>
      </:sub>
      <:sub :if={@m && key_words(@m.machine)}>
        <.note id="machine-key" class="pt-minor" small quiet>{key_words(@m.machine)}</.note>
      </:sub>
      <p :if={!@m} class="px-mid text-body">There is no such machine.</p>
      <div :if={@m && !@m.attached} class="max-w-2xl space-y-near px-mid">
        <p :if={@m.outdated} class="text-body">
          Its runner is from another version of Loopyard and was turned away. Run the install line on that machine again to bring it up to date.
        </p>
        <p :if={!@m.outdated and @m.refused == :needs_remote_access} class="text-body">
          It tried to link through the relay, which needs <.link
            navigate={~p"/remote/subscription"}
            class="underline"
          >remote access</.link>.
          On {Flow.name()}'s own network it links directly, for free. Agents here wait until it does.
        </p>
        <.note :if={!@m.outdated and @m.refused != :needs_remote_access}>
          No runner is attached. Agents here wait until one is.
        </.note>
      </div>

      <.portrait
        :if={@m && @m.attached}
        m={@m}
        vitals={@vitals}
        up={@use.up}
        processes={@use.processes}
      />

      <div :if={@m && @m.attached && @vitals} id="machine-vitals" class="pt-major">
        <.chart
          id="machine-cpu"
          label={if @series.cpu_by == :cpu, do: "CPU", else: "CPU, by the load"}
          figure={cpu_figure(@vitals)}
          of={@vitals.cpus && "of #{@vitals.cpus} cores"}
          tone={cpu_tone(@vitals)}
          end_at={@vitals.at}
          top={@vitals.cpus && @vitals.cpus * 100}
          whole={@series.cpu}
          part={@series.cpu_agents}
          ticks={[{0.5, "50%"}, {1.0, "100%"}]}
          say={&machine_share(&1, @vitals.cpus)}
          legend={cpu_legend(@vitals, @series, @agent_vitals)}
        />
        <.chart
          id="machine-memory"
          label="Memory"
          figure={memory(@vitals.mem_used_kb)}
          of={@vitals.mem_total_kb && "of #{round_memory(@vitals.mem_total_kb)}"}
          tone={share_tone(@vitals.mem_used_kb, @vitals.mem_total_kb)}
          end_at={@vitals.at}
          top={@vitals.mem_total_kb}
          whole={@series.mem}
          part={@series.mem_agents}
          ticks={
            if @vitals.mem_total_kb,
              do: [
                {0.5, round_memory(div(@vitals.mem_total_kb, 2))},
                {1.0, round_memory(@vitals.mem_total_kb)}
              ],
              else: []
          }
          say={&memory/1}
          legend={memory_legend(@vitals, @agent_vitals)}
        />
        <.chart
          :if={@vitals.disk_total_kb}
          id="machine-disk"
          label="Disk"
          figure={@vitals.disk_free_kb && storage(@vitals.disk_total_kb - @vitals.disk_free_kb)}
          of={"of #{storage(@vitals.disk_total_kb)}"}
          tone={
            @vitals.disk_free_kb &&
              share_tone(@vitals.disk_total_kb - @vitals.disk_free_kb, @vitals.disk_total_kb)
          }
          end_at={@vitals.at}
          top={@vitals.disk_total_kb}
          whole={@series.disk}
          ticks={[{0.5, "50%"}, {1.0, "100%"}]}
          say={&storage/1}
          legend={
            [
              @vitals.disk_free_kb &&
                {:whole, "Used",
                 storage(@vitals.disk_total_kb - @vitals.disk_free_kb) <>
                   " · " <>
                   disk_percent(@vitals.disk_total_kb - @vitals.disk_free_kb, @vitals.disk_total_kb)},
              @vitals.disk_free_kb &&
                {:free, "Free",
                 storage(@vitals.disk_free_kb) <>
                   " · " <> disk_percent(@vitals.disk_free_kb, @vitals.disk_total_kb)},
              {nil, "Capacity", storage(@vitals.disk_total_kb)}
            ]
            |> Enum.filter(& &1)
          }
        />
      </div>

      <.section :if={@m && @m.attached && @vitals} id="machine-users" label="What is using it">
        <.users machine={@vitals} agents={@agent_vitals} series={@series} />
      </.section>

      <.section :if={@m} label={"Agents on " <> @m.machine.name}>
        <.note :if={@use.agents == []} quiet class="px-mid">None.</.note>
        <.board
          rows={@use.agents}
          prefix="machine-agent-"
          at={@fleet.at}
          accounts={@fleet.accounts}
        />
      </.section>

      <.section :if={@m} id="machine-folders" label="Folders agents may use">
        <div class="max-w-2xl space-y-near">
          <.rows :if={machine_folders(@m.machine)}>
            <.row :for={folder <- machine_folders(@m.machine)}>
              <span class="literal">{folder}</span>
            </.row>
          </.rows>
          <.note :if={machine_folders(@m.machine)} small quiet class="px-mid">
            Agents can be started in these folders and the folders inside them. This is where they
            start, not a fence: an agent can still reach other folders, asking first as it always does.
          </.note>
          <.note :if={!machine_folders(@m.machine)} class="px-mid">
            {machine_folders_unknown()}.
          </.note>
        </div>
      </.section>

      <.section :if={@m && @m.attached} id="machine-coding-agents" label="Coding agents">
        <div class="max-w-2xl">
          <.rows>
            <.row :for={a <- coding_agents(@m, @installs)} id={"coding-agent-#{a.name}"}>
              {a.title}
              <span :if={a.phase == :running} class={["block text-meta", quiet_class()]}>
                {a.line || "Installing…"}
              </span>
              <span :if={a.phase == :failed} class="block text-meta">
                {a.line || "The install did not finish."}
              </span>
              <span :if={a.phase != :running and a.pin.pin} class={["block text-meta", quiet_class()]}>
                {pinned_line(a.pin)}
              </span>
              <:trail>
                <span :if={a.phase == :running} class={["text-body", quiet_class()]}>Installing…</span>
                <span :if={a.phase != :running and a.have} class={["text-body", quiet_class()]}>
                  {a.pin.pin || a.have}
                </span>
                <.button :if={a.pin.pin} phx-click="unpin" phx-value-name={a.name}>Unpin</.button>
                <.button
                  :if={!a.pin.pin and a.phase != :running and is_binary(a.have) and version?(a.have)}
                  phx-click="pin"
                  phx-value-name={a.name}
                  phx-value-version={a.have}
                >
                  Pin
                </.button>
                <.button
                  :if={a.phase != :running and !a.have}
                  phx-click="install"
                  phx-value-id={@m.machine.id}
                  phx-value-name={a.name}
                >
                  {if a.phase == :failed, do: "Try again", else: "Install"}
                </.button>
              </:trail>
            </.row>
          </.rows>
        </div>
      </.section>

      <.section :if={@m && @m.attached} label="What it is">
        <div class="max-w-2xl space-y-near">
          <.facts facts={[
            {"System", machine_kind(@m.facts)},
            {"Link", linked(@m)},
            {"Installed", installed(@m.facts)},
            {"Runner", @use.runner_kb && "#{memory(@use.runner_kb)}, Loopyard's own process"}
          ]} />
          <.note :if={screen_capture(@m.facts)} small class="px-mid">
            {screen_capture(@m.facts)}
          </.note>
        </div>
      </.section>
      <:side :if={@m && !@m.machine.local}>
        <.section label="This machine" gutter>
          <form id="rename-machine" phx-submit="rename" class="space-y-near">
            <input type="hidden" name="machine" value={@m.machine.id} />
            <.field label="Name">
              <.input name="name" value={@m.machine.name} autocomplete="off" maxlength="80" />
            </.field>
            <.button type="submit">Rename</.button>
          </form>
        </.section>
        <.section :if={@owner?} label="Set up again" gutter>
          <.note small>
            Set it up again from nothing, or moved it to new hardware? Run a new join line there.
            It joins with a new key, and a runner still using the old one is let go.
          </.note>
          <.button phx-click="rejoin" phx-value-id={@m.machine.id}>Make a new join line</.button>
          <.code
            :if={join_line(@address, @code)}
            copy
            id="join-line"
            text={join_line(@address, @code)}
          />
          <.note :if={@code && join_line(@address, @code)} small>It works once, for an hour.</.note>
          <.note :if={@code && no_line(@address)} small>
            {no_line(@address)}
          </.note>
        </.section>
        <.section :if={@owner?} gutter>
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
      panes={assigns[:panes] == true}
      active={:machines}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      narrow
      title="Add a machine"
      back={~p"/machines"}
      back_label="Machines"
    >
      <div :if={!@owner?} class="px-mid">
        <.note id="machines-owner-only">{owner_only()}</.note>
      </div>
      <div :if={@owner?} class="space-y-major px-mid">
        <.note>
          A machine is another Mac that runs agents for {Flow.name()}. Loopyard installs Claude Code
          and Codex there when an agent first needs one; neither needs signing in there.
        </.note>
        <Flow.steps id="join-steps">
          <Flow.step n={1} now={step(@code, @joined)} title="Make a join line">
            <.note :if={no_line(@address)}>{no_line(@address)}</.note>
            <.button
              :if={!no_line(@address)}
              id="make-join-line"
              phx-click="invite"
              kind={:primary}
              class="mt-near"
            >
              Make a join line
            </.button>
          </Flow.step>
          <Flow.step n={2} now={step(@code, @joined)} title="Run it in Terminal on that Mac">
            <div :if={join_line(@address, @code)} class="space-y-near">
              <.code copy id="join-line" text={join_line(@address, @code)} />
              <p>
                It installs Loopyard there and joins under the Mac's own name, then starts at every
                login. Agents there start in its home folder. The line works once, for an hour.
              </p>
            </div>
          </Flow.step>
          <Flow.step
            n={3}
            now={step(@code, @joined)}
            title={
              if joined = joined(@machines, @joined), do: "#{joined.name} joined", else: "It joins"
            }
          >
            It shows here and under Machines by itself, named, as soon as it joins.
          </Flow.step>
        </Flow.steps>
        <.note :if={joined(@machines, @joined)} id="joined-key" small quiet>
          {key_words(joined(@machines, @joined))}
        </.note>
        <div :if={joined(@machines, @joined)} class="flex flex-wrap gap-near">
          <.link
            id="open-joined"
            navigate={~p"/machines/#{@joined}"}
            data-shell="push"
            class={button_class(:primary)}
          >
            Open {joined(@machines, @joined).name}
          </.link>
          <.button id="make-another" phx-click="invite">Add another</.button>
        </div>
      </div>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:machines}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title="Machines"
      tabs
    >
      <:action :if={@owner?}>
        <.link navigate={~p"/machines/new"} class={button_class(:primary)}>Add a machine</.link>
      </:action>
      <.listing
        id="machines"
        lead="Machine"
        cols={["Agents", "Load", "Memory", "Disk", "Ports"]}
      >
        <.machine_row
          :for={m <- @machines}
          m={m}
          use={Fleet.machine(@fleet, m)}
          ports={Enum.count(@ports, &(&1.machine_id == m.machine.id))}
        />
      </.listing>
      <.note :if={!@owner?} id="machines-owner-only" class="px-mid pt-major" small quiet>
        {owner_only()}
      </.note>
    </.shell>
    """
  end

  attr :m, :map, required: true, doc: "a machine, as `Loopyard.Fleet.snapshot/0` gives it"
  attr :use, :map, required: true, doc: "`Loopyard.Fleet.machine/2`"
  attr :ports, :integer, required: true, doc: "how many ports its agents have open"

  # A machine in the list of them: whether its runner is attached, how many
  # agents are on it and what they are at (a count, never one mark each: a
  # hundred of them is still one line), then how full it is, and its ports.
  # Its agents themselves are on its own page.
  defp machine_row(assigns) do
    states =
      assigns.use.agents
      |> Enum.map(&elem(status_words(&1.status), 0))
      |> Enum.frequencies()
      |> Enum.sort_by(fn {_, n} -> -n end)
      |> Enum.map_join(" · ", fn {word, n} -> "#{n} #{String.downcase(word)}" end)

    assigns = assign(assigns, states: states, n: length(assigns.use.agents))

    ~H"""
    <.listing_row id={"machine-" <> @m.machine.id}>
      <:mark>
        <.line_icon name={:laptop} class={["h-6 w-6 flex-none", quiet_class()]} weight="1.5" />
      </:mark>
      <:title>
        <.listing_link navigate={~p"/machines/#{@m.machine.id}"}>
          {@m.machine.name}
        </.listing_link>
      </:title>
      <:sub>
        <.needs_remote :if={!@m.attached and !@m.outdated} m={@m} /><span
          :if={@m.attached or @m.outdated or @m.refused != :needs_remote_access}
          class={!@m.attached && tone_class(:bad)}
        >{cond do
          @m.attached -> "Attached"
          @m.outdated -> "Needs updating"
          true -> "Offline"
        end}</span>{[
          @m.machine.local && "this machine",
          linked(@m),
          @m.attached && machine_kind(@m.facts)
        ]
        |> Enum.filter(& &1)
        |> Enum.map_join(&(" · " <> &1))}
      </:sub>
      <:cell label="Agents">
        <.listing_link navigate={~p"/machines/#{@m.machine.id}"} block>
          <span class="block truncate tabular-nums">{agents(@n)}</span>
          <.listing_note :if={@states != ""}>{@states}</.listing_note>
        </.listing_link>
      </:cell>
      <:cell label="Load" blank={!(@m.attached and @use.load)}>
        <.listing_meter
          :if={@m.attached and @use.load}
          used={@use.cores && min(@use.load / @use.cores, 1.0)}
          tone={@use.cores && exceptional(busy_tone(@use.load / @use.cores))}
          label="Load"
        >
          {load_average(@use.load)}{@use.cores && " on #{@use.cores} cores"}
        </.listing_meter>
      </:cell>
      <:cell label="Memory" blank={!((@m.attached and @use.total_kb) && @use.used_kb)}>
        <.listing_meter
          :if={(@m.attached and @use.total_kb) && @use.used_kb}
          used={@use.used_kb / @use.total_kb}
          tone={exceptional(busy_tone(@use.used_kb / @use.total_kb))}
          label="Memory"
        >
          {memory(@use.used_kb)} of {memory(@use.total_kb)}
        </.listing_meter>
      </:cell>
      <:cell label="Disk" blank={!(@m.attached and @use.disk)}>
        <.listing_meter
          :if={@m.attached and @use.disk}
          used={@use.disk}
          tone={exceptional(@use[:disk_tone])}
          label="Disk"
        >
          {round(@use.disk * 100)}% used
        </.listing_meter>
      </:cell>
      <:cell label="Ports">
        <.listing_link :if={@ports > 0} navigate={~p"/ports"} push={false}>
          {@ports} open
        </.listing_link>
        <span :if={@ports == 0} class={quiet_class()}>None</span>
      </:cell>
    </.listing_row>
    """
  end
end
