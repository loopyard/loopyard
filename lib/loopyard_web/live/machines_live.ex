defmodule LoopyardWeb.MachinesLive do
  @moduledoc """
  The machines: which have a runner attached, what is on them, what they are
  running, and what each agent's processes take of the machine. It keeps
  itself current from the runners' reports.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Agents, Fleet, Machines, Vitals}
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
       error: nil,
       made: nil,
       added: 0,
       address: nil,
       due: false,
       installs: %{}
     )
     |> load()}
  end

  # The address this page was opened at is the one a runner should dial,
  # unless it is this machine's own name for itself, which no other machine
  # can reach.
  @impl true
  def handle_params(params, uri, socket) do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(uri)

    # Opened on this machine itself, the address another machine would use is
    # the first one this server listens on beyond it, if there is one.
    address =
      if host in ["localhost", "127.0.0.1", "::1"] do
        case Loopyard.Connect.addresses() do
          [{origin, _kind} | _] -> origin
          [] -> nil
        end
      else
        "#{scheme}://#{host}#{if port in [80, 443], do: "", else: ":#{port}"}"
      end

    socket = assign(socket, address: address, id: params["id"])
    {:noreply, assign(socket, page_title: title(socket.assigns))}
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

  @impl true
  def handle_event("add", %{"name" => name}, socket) do
    case Machines.create(name) do
      {:ok, {machine, token}} ->
        {:noreply,
         socket
         |> assign(
           made: %{name: machine.name, code: Machines.join_code(machine, token)},
           error: nil
         )
         |> update(:added, &(&1 + 1))
         |> load()}

      {:error, text} ->
        {:noreply, assign(socket, error: text)}
    end
  end

  # A new join line for a machine already added: its token is replaced, since
  # the old one was never kept and cannot be shown.
  # Agents of that kind stay on this version, or roll forward again.
  def handle_event("pin", %{"name" => name, "version" => version}, socket)
      when name in ["claude", "codex"] do
    Loopyard.AgentVersions.pin(name, version |> String.split(" ") |> hd())
    {:noreply, load(socket)}
  end

  def handle_event("unpin", %{"name" => name}, socket) when name in ["claude", "codex"] do
    Loopyard.AgentVersions.unpin(name)
    {:noreply, load(socket)}
  end

  def handle_event("install", %{"id" => id, "name" => name}, socket) do
    case Loopyard.Installs.start(id, name) do
      :ok -> {:noreply, socket}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("rejoin", %{"id" => id}, socket) do
    case Machines.rejoin(id) do
      {:ok, {machine, token}} ->
        {:noreply,
         socket
         |> assign(made: %{name: machine.name, code: Machines.join_code(machine, token)})
         |> load()}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}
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
    for {name, title, have} <- [
          {"claude", "Claude Code", m.facts["claude"]},
          {"codex", "Codex", newest(get_in(m.facts, ["acp", "versions", "codex-acp"]))}
        ] do
      install = installs[{m.machine.id, name}] || Loopyard.Installs.state(m.machine.id, name)

      version = if is_binary(have), do: agent_version(name, have)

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

  defp newest(%{} = versions) when versions != %{},
    do: versions |> Map.keys() |> Enum.max(&(LoopyardRunner.Tools.compare(&1, &2) != :lt))

  defp newest(_), do: nil

  defp agent_version("claude", version), do: version |> String.replace(" (Claude Code)", "")
  defp agent_version("codex", version), do: version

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

  # What to type on the machine being added. The token is not part of it: a
  # command line shows in the process list and stays in shell history.
  #
  # Another machine reaches this server over TLS with a certificate nobody
  # signed, so the command holds the fetch to the server's key; the script
  # it fetches carries the key on to the runner.
  defp join_command(address, name, code \\ nil) do
    url = address || "https://ADDRESS:#{Application.get_env(:loopyard, :port, 4040)}"

    name =
      if name =~ ~r/\A[\w.-]+\z/, do: name, else: "'" <> String.replace(name, "'", "'\\''") <> "'"

    pin = if own_tls?(url), do: Loopyard.ServerKey.pin()

    "curl -fsSL #{LoopyardWeb.InstallController.curl_pin(pin)}#{url}/install.sh | sh -s -- #{name}" <>
      if(code, do: " " <> code, else: "")
  end

  # Whether `url` reaches this server's own TLS listener (and not a proxy in
  # front of it with a certificate of its own): https on Loopyard's port.
  defp own_tls?(url) do
    case URI.parse(url) do
      %URI{scheme: "https", port: port} ->
        # Through a relay it is still this server's own TLS at the far end.
        url == Loopyard.Remote.origin() or
          (port == Application.get_env(:loopyard, :port, 4040) and
             (Loopyard.ServerKey.serving?() or String.contains?(url, "ADDRESS")))

      _ ->
        false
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
      <p :if={!@m} class="px-mid text-body">There is no such machine.</p>
      <div :if={@m && !@m.attached} class="max-w-2xl space-y-near px-mid">
        <p :if={@m.outdated} class="text-body">
          Its runner is from another version of Loopyard and was turned away. Run the install line on that machine again to bring it up to date.
        </p>
        <.note :if={!@m.outdated}>No runner is attached. Agents here wait until one is.</.note>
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
          <.note>To update it, run this there. It keeps the token it has:</.note>
          <.code copy text={join_command(@address, @m.machine.name)} />
          <.note small>Set it up again from nothing, or moved it to new hardware?</.note>
          <.button phx-click="rejoin" phx-value-id={@m.machine.id}>Make a new join line</.button>
          <.code
            :if={@made}
            id="join-line"
            text={join_command(@address, @m.machine.name, @made.code)}
          />
          <.note :if={@made} small>
            It works once, for ten minutes. A runner still using the old token is turned away.
          </.note>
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
      <div class="px-mid">
        <.note class="pb-mid">
          A machine is anything a runner runs on: another Mac, a Linux server, a VM. Name it here and
          you get one line to run there, which installs Loopyard and joins it. Loopyard installs
          Claude Code and Codex there when an agent first needs one; neither needs signing in there.
        </.note>
        <form id="add-machine" phx-submit="add" class="space-y-mid">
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
        <.code copy id="join-line" text={join_command(@address, @made.name, @made.code)} />
        <.note :if={!@address} small>
          Loopyard is listening on this machine only, so no other machine can reach it yet.
          Start it with --lan, then come back for the line: it will carry the address to use.
        </.note>
        <.note small>
          The line works once, for ten minutes: the code at its end is traded for the machine's
          own token, so nothing is asked for. On a Mac the runner then starts at every login.
          Agents there start in that machine's home folder; add a folder at the end of the line
          to choose another.
        </.note>
      </.section>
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
      <:action>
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
        <.link
          navigate={~p"/machines/#{@m.machine.id}"}
          data-shell="push"
          class="focus-ring rounded hover:underline"
        >
          {@m.machine.name}
        </.link>
      </:title>
      <:sub>
        <span class={!@m.attached && tone_class(:bad)}>{cond do
          @m.attached -> "Attached"
          @m.outdated -> "Needs updating"
          true -> "Offline"
        end}</span>{[
          @m.machine.local && "this machine",
          @m.attached && machine_kind(@m.facts)
        ]
        |> Enum.filter(& &1)
        |> Enum.map_join(&(" · " <> &1))}
      </:sub>
      <:cell label="Agents">
        <.link
          navigate={~p"/machines/#{@m.machine.id}"}
          data-shell="push"
          class="focus-ring block rounded hover:underline"
        >
          <span class="block truncate tabular-nums">{agents(@n)}</span>
          <.listing_note :if={@states != ""}>{@states}</.listing_note>
        </.link>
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
        <.link :if={@ports > 0} navigate={~p"/ports"} class="focus-ring rounded hover:underline">
          {@ports} open
        </.link>
        <span :if={@ports == 0} class={quiet_class()}>None</span>
      </:cell>
    </.listing_row>
    """
  end
end
