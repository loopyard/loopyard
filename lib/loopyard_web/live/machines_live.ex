defmodule LoopyardWeb.MachinesLive do
  @moduledoc """
  The machines: which have a runner attached, what is on them, what they are
  running, and what each agent's processes take of the machine. It keeps
  itself current from the runners' reports.

  Adding a machine, setting one up again and removing one are an owner's:
  a machine runs agents with the accounts' sign-ins, so which machines
  hold a key here is the owners' to say, as remote access is. A machine
  that ran its command asks (`Loopyard.Machines.ask/4`) and is shown
  wherever machines are, as a card like a device's asking
  (`LoopyardWeb.Asking.cards/1`): on Add a machine as its third step, on
  Machines above the list, at `/machines/asking` (where the column's "is
  asking to join" leads), and on the machine's own page when it is that
  machine set up again. Only an owner's Allow lets it in; a member sees it
  waiting for one. Anyone here
  may rename one, install a coding agent on it and pin or unpin the
  version agents use, as they may rename an account or an agent: none of
  that changes which machines are trusted.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Agents, Fleet, MachineRequest, Machines, People, Vitals}
  alias LoopyardWeb.{Asking, Flow, InstallController, Sharing}
  @kinds Loopyard.AgentVersions.kinds()
  alias LoopyardWeb.UI.Vitals, as: UIVitals

  import LoopyardWeb.UI.Vitals,
    only: [portrait: 1, chart: 1, users: 1, machine_share: 2, storage: 1, round_memory: 1]

  # Changes that arrive close together are read once.
  @settle 250

  # The pages of one machine, each about one thing of it.
  @titles %{
    cpu: "CPU on",
    memory: "Memory on",
    disk: "Disk on",
    installed: "Software on",
    connection: "Connection to",
    settings: "Settings for"
  }
  @parts Map.keys(@titles)

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Machines.subscribe()
      Agents.subscribe()
      Vitals.subscribe()
      Loopyard.Installs.subscribe()
      Loopyard.AgentVersions.subscribe()
      Loopyard.Harnesses.subscribe()
      Loopyard.Updates.subscribe()
    end

    {:ok,
     socket
     |> assign(
       page_title: "Machines",
       owner?: People.owner?(socket.assigns.person),
       app: LoopyardWeb.Shell.app?(socket),
       code: nil,
       joined: nil,
       request: nil,
       fetched: false,
       turned_away: false,
       asking: [],
       wrong: nil,
       tick: nil,
       ends: nil,
       renamed: false,
       editing: nil,
       address: nil,
       due: false,
       installs: %{},
       # What the command sets the new Mac up without (`--no-shell`,
       # `--no-screen`): none by default.
       without: [],
       # Where this page's request came from, for which machine Screen
       # opens in (`Loopyard.Screens.at/2`), and that opening as it goes.
       seen: Sharing.seen(socket),
       sharing: nil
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
  def handle_params(_params, _uri, %{assigns: %{live_action: :moved}} = socket),
    do: {:noreply, push_navigate(socket, to: ~p"/software", replace: true)}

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
        do:
          assign(socket,
            code: nil,
            joined: nil,
            request: nil,
            fetched: false,
            turned_away: false,
            renamed: false
          ),
        else: socket

    opened? = {socket.assigns.live_action, params["id"]} != socket.assigns[:page]

    socket =
      assign(socket,
        address: address,
        id: params["id"],
        past_updates: past_updates(params["id"]),
        page: {socket.assigns.live_action, params["id"]}
      )

    socket = if opened?, do: shown(socket), else: socket
    {:noreply, assign(socket, page_title: title(socket.assigns))}
  end

  # Add a machine shows its command as it opens: this owner's command
  # that still works, or a new one (`Machines.command/1`), so a reload, a
  # reconnect or a second device shows the same one. Opened again while the
  # Mac it was run on asks, the page is at Allow with its card. When the
  # command (or its request) runs out with the page open, the page puts
  # the next one in its place by itself.
  defp shown(%{assigns: %{live_action: :new, owner?: true}} = socket) do
    if socket.assigns.ends, do: Process.cancel_timer(socket.assigns.ends)

    with nil <- no_line(socket.assigns.address),
         {:ok, %{code: code, expires_at: at, request: request}} <-
           Machines.command(socket.assigns.person) do
      ends =
        if connected?(socket),
          do: Process.send_after(self(), :ran_out, max(at - Loopyard.now(), 0) + 100)

      assign(socket,
        code: code,
        request: request && request.id,
        joined: nil,
        fetched: false,
        turned_away: false,
        ends: ends
      )
      |> load()
    else
      _ -> assign(socket, ends: nil)
    end
  end

  defp shown(socket), do: socket

  defp relay_origin do
    if relay = Loopyard.Remote.address(),
      do: "https://" <> String.replace_suffix(relay, ":443", "")
  end

  # The page's title is what its heading says.
  defp title_of(action), do: @titles[action]

  defp title(%{live_action: :new}), do: "Add a machine"
  defp title(%{live_action: :asking}), do: "Asking to join"
  defp title(%{live_action: :software}), do: "Software"

  defp title(%{live_action: action, id: id, machines: machines})
       when action == :show or action in @parts do
    case Enum.find(machines, &(&1.machine.id == id)) do
      %{machine: %{name: name}} -> Enum.join([@titles[action], name] |> Enum.filter(& &1), " ")
      nil -> "Machines"
    end
  end

  defp title(_), do: "Machines"

  defp load(socket) do
    fleet = Fleet.snapshot()

    socket
    |> assign(
      fleet: fleet,
      machines: fleet.machines,
      agents: Enum.map(fleet.agents, & &1.agent),
      ports: Loopyard.Ports.list(),
      kernels: Loopyard.Kernels.all(),
      bundle: Loopyard.Bundle.current(),
      harnesses: harnesses(fleet.machines),
      pass_words: nil,
      deploy: Loopyard.Deploy.Record.last(),
      checking: Loopyard.Harnesses.checking?(),
      updates: Loopyard.Updates.view(),
      past_updates: past_updates(socket.assigns[:id]),
      due: false
    )
    |> asking()
    |> then(
      &assign(&1,
        page_title: title(&1.assigns),
        pass_words: LoopyardWeb.UpdateLine.pass_words(&1.assigns.updates, fleet.machines)
      )
    )
  end

  # The last updates of the machine whose page this is.
  defp past_updates(nil), do: []
  defp past_updates(id), do: Loopyard.Updates.history(id, 5)

  # The machines asking to join, as cards that keep their place and their
  # wait while the page is read again. Looked at again when the first of
  # them would run out, and each half minute meanwhile, so "asked 2
  # minutes ago" stays true and a request that ran out goes by itself.
  defp asking(socket) do
    if connected?(socket) do
      requests = Machines.requests()
      if socket.assigns.tick, do: Process.cancel_timer(socket.assigns.tick)

      tick =
        case requests do
          [] ->
            nil

          _ ->
            soonest = requests |> Enum.map(& &1.expires_at) |> Enum.min()
            Process.send_after(self(), :look, min(max(soonest - Loopyard.now(), 0) + 100, 30_000))
        end

      assign(socket, asking: Asking.machines(socket.assigns.asking, requests), tick: tick)
    else
      socket
    end
  end

  # The cards a page shows: on Add a machine only its own line's request,
  # on a machine's page only one to set that machine up again, elsewhere
  # every one.
  defp cards(%{live_action: :new, request: id, asking: asking}),
    do: Enum.filter(asking, &(&1.id == id))

  defp cards(%{live_action: action, id: machine_id, asking: asking})
       when action == :show or action in @parts,
       do: Enum.filter(asking, &(&1.again && &1.again.id == machine_id))

  defp cards(%{asking: asking}), do: asking

  # A machine runs agents with the accounts' sign-ins: adding one, giving
  # one a new key and removing one are an owner's (the moduledoc).
  @impl true
  def handle_event(event, _params, %{assigns: %{owner?: false}} = socket)
      when event in [
             "another",
             "rejoin",
             "remove",
             "allow",
             "deny",
             "login",
             "awake",
             "update",
             "update_all",
             "stop_now",
             "terminal",
             "screen",
             "screen_share",
             "without",
             "pin",
             "unpin",
             "check_harnesses",
             "install"
           ],
      do: {:noreply, socket}

  # Allow names the card's own request, never its place in the list, and
  # only once that card has been on screen a moment (`Asking.pick/3`).
  def handle_event("allow", params, socket) do
    with %{id: id} <- Asking.pick(socket.assigns.asking, params, :allow),
         {:ok, machine} <- Machines.allow(id, socket.assigns.person) do
      socket = socket |> assign(joined: machine.id, wrong: nil) |> load()

      # Add a machine and Asking to join say so in full; on a list, a word.
      {:noreply,
       if(socket.assigns.live_action in [:index, :show, :settings],
         do: put_flash(socket, :info, "#{machine.name} joined."),
         else: socket
       )}
    else
      _ ->
        {:noreply,
         socket
         |> assign(wrong: "That machine is no longer asking. Run the command on it again.")
         |> load()}
    end
  end

  def handle_event("deny", params, socket) do
    with %{id: id} <- Asking.pick(socket.assigns.asking, params, :deny) do
      Machines.refuse(id, socket.assigns.person)
    end

    {:noreply, socket |> assign(wrong: nil) |> load()}
  end

  # Joined or turned away, Add another shows the next command: the last
  # one was used, so it is a new one.
  def handle_event("another", _params, socket), do: {:noreply, shown(socket)}

  def handle_event("rename", %{"machine" => id, "name" => name}, socket) do
    case Machines.rename(id, name) do
      # Said beside the button: a flash shows at the top of the page, far
      # above the form when it is reached by scrolling.
      :ok -> {:noreply, socket |> assign(renamed: true) |> load()}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  # A setting's row opened to change it, or closed.
  def handle_event("edit", %{"row" => row}, socket),
    do: {:noreply, update(socket, :editing, &if(&1 == row, do: nil, else: row))}

  # Start at login, on or off: what the machine says afterwards is what
  # the page shows (`Machines.login/2`), not what was pressed.
  def handle_event("login", %{"id" => id, "on" => on}, socket) when on in ["true", "false"] do
    case Machines.set_login(id, on == "true") do
      :ok ->
        {:noreply, assign(socket, editing: nil)}

      :unavailable ->
        {:noreply, put_flash(socket, :error, "That machine's runner cannot change this yet.")}

      :offline ->
        {:noreply, put_flash(socket, :error, "That machine is not linked now.")}
    end
  end

  # Stay awake, on or off: kept here and said to the machine's runner
  # (`Machines.set_awake/3`).
  def handle_event("awake", %{"id" => id, "on" => on}, socket) when on in ["true", "false"] do
    case Machines.set_awake(id, on == "true", socket.assigns.person) do
      :ok -> {:noreply, socket |> assign(editing: nil) |> load()}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  # The other command, for a Mac set up without a terminal, screen
  # sharing or staying awake: the same code, with the flags the runner keeps.
  def handle_event("without", params, socket) do
    without = Enum.filter(List.wrap(params["without"]), &(&1 in ["shell", "screen", "awake"]))
    {:noreply, assign(socket, without: without)}
  end

  # Terminal, turned on or off from this server's side (`Machine.terminal`).
  # Off ends every terminal open there at once (`Loopyard.Terminals`).
  def handle_event("terminal", %{"id" => id, "on" => on}, socket) when on in ["true", "false"] do
    case Machines.set_terminal(id, on == "true", socket.assigns.person) do
      :ok -> {:noreply, socket |> assign(editing: nil) |> load()}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  # Screen, turned on or off from this server's side (`Machine.screen`).
  # Off ends every screen open there at once (`Loopyard.Screens`).
  def handle_event("screen", %{"id" => id, "on" => on}, socket) when on in ["true", "false"] do
    case Machines.set_screen(id, on == "true", socket.assigns.person) do
      :ok -> {:noreply, socket |> assign(editing: nil) |> load()}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  # Screen, opened in the viewer of the machine the person is at (or
  # picked from Open on): `Loopyard.Screens.Forward`. What happens next
  # comes back as `{:screen_forward, id, said}`.
  def handle_event("screen_share", %{"at" => at}, socket) when is_binary(at) do
    %{id: machine, person: person, device: device} = socket.assigns

    case Sharing.start(
           machine,
           Sharing.opens(socket.assigns.seen, socket.assigns.machines),
           at,
           person,
           device
         ) do
      :no -> {:noreply, socket}
      sharing -> {:noreply, assign(socket, sharing: sharing, editing: nil)}
    end
  end

  # Update (or Try again, after it went back): the machine is brought up
  # to date the one way there is (`Loopyard.Updates`): its working agents
  # reach a stopping place, it takes what waits for it, they carry on.
  def handle_event("update", %{"id" => id}, socket) do
    case Loopyard.Updates.update(Loopyard.Updates, id, socket.assigns.person.name) do
      :ok -> {:noreply, load(socket)}
      :going -> {:noreply, put_flash(socket, :error, "An update is already going on.")}
    end
  end

  # The same for every machine, one at a time.
  def handle_event("update_all", _params, socket) do
    Loopyard.Updates.update_all(Loopyard.Updates, socket.assigns.person.name)
    {:noreply, load(socket)}
  end

  # Stop now: agents whose turns are being let finish before the update
  # are interrupted and asked for their notes at once.
  def handle_event("stop_now", _params, socket) do
    Loopyard.Updates.stop_now()
    {:noreply, load(socket)}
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

  # Every machine's coding agents looked for once, by the server.
  def handle_event("check_harnesses", _params, socket) do
    Loopyard.Harnesses.check()
    {:noreply, assign(socket, checking: true)}
  end

  # The version every machine runs, when one is named; else the newest.
  def handle_event("install", %{"id" => id, "name" => name}, socket) do
    name =
      case name in @kinds && Loopyard.AgentVersions.fleet(name) do
        v when is_binary(v) -> "#{name}@#{v}"
        _ -> name
      end

    case Loopyard.Installs.start(id, name) do
      :ok -> {:noreply, socket}
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
    end
  end

  # A new command for a machine already added: it joins again with a new
  # key, and whatever held the old one is let go.
  def handle_event("rejoin", %{"id" => id}, socket) do
    case Machines.invite(id, socket.assigns.code) do
      code when is_binary(code) ->
        {:noreply, assign(socket, code: code, request: nil, fetched: false, turned_away: false)}

      {:error, text} ->
        {:noreply, put_flash(socket, :error, text)}
    end
  end

  def handle_event("remove", %{"id" => id}, socket) do
    name = with %{name: name} <- Machines.get(id), do: name

    # The machine goes first: its key is forgotten and its link closed
    # before anything else, so removing is the way to cut off a machine
    # that misbehaves. Its agents cannot run anywhere else, so they are
    # archived, not left pointing at a machine that is gone.
    case Machines.remove(id) do
      {:error, _} ->
        {:noreply, put_flash(socket, :error, "This machine cannot be removed.")}

      :ok ->
        for %{machine_id: ^id, id: agent} <- Loopyard.Agents.list(),
            do: Loopyard.Agents.archive(agent)

        # Said at the top of the list, where the page opens: the button was
        # at the foot of a long page, and the list kept that scroll.
        {:noreply,
         socket
         |> put_flash(:info, "#{name || "The machine"} was removed.")
         |> push_navigate(to: ~p"/machines")}
    end
  end

  # What Remove machine asks first: what goes with it.
  defp remove_question(machine, agents) do
    with_it =
      case Enum.count(agents, &(&1.machine_id == machine.id)) do
        0 -> ""
        1 -> " Its agent is stopped and archived."
        n -> " Its #{n} agents are stopped and archived."
      end

    "Remove #{machine.name}? It is cut off at once." <>
      with_it <> " It can come back only by asking to join again."
  end

  @impl true
  # An install's next line: shown at once, however busy the rest is.
  def handle_info({:install, {machine_id, name}, install}, socket),
    do:
      {:noreply,
       assign(socket, installs: Map.put(socket.assigns.installs, {machine_id, name}, install))}

  # This page's line was fetched: the Mac it was run on is installing.
  def handle_info({:machines, {:fetched, code}}, %{assigns: %{code: code}} = socket),
    do: {:noreply, assign(socket, fetched: true)}

  # The Mac this page's line was run on is asking: its card, here at once.
  def handle_info({:machines, {:asking, code, id}}, %{assigns: %{code: code}} = socket),
    do: {:noreply, socket |> assign(request: id) |> load()}

  # This page's request was answered, here or on another page.
  def handle_info({:machines, {:answered, id}}, %{assigns: %{request: id}} = socket) do
    socket =
      case Loopyard.Store.get(MachineRequest, id) do
        %MachineRequest{answer: "allowed", machine: machine} -> assign(socket, joined: machine)
        %MachineRequest{answer: "refused"} -> assign(socket, turned_away: true)
        _ -> socket
      end

    {:noreply, load(socket)}
  end

  def handle_info({:screen_forward, id, said}, %{assigns: %{sharing: %{id: id}}} = socket),
    do: {:noreply, update(socket, :sharing, &%{&1 | said: said})}

  def handle_info({:screen_forward, _id, _said}, socket), do: {:noreply, socket}

  def handle_info({:asking_ready, id, mark}, socket),
    do: {:noreply, assign(socket, asking: Asking.ready(socket.assigns.asking, id, mark))}

  def handle_info(:look, socket), do: {:noreply, load(socket)}

  # This page's command, or the request it made, ran out: the next one,
  # unless the page has moved on to what was decided.
  def handle_info(:ran_out, %{assigns: %{joined: nil, turned_away: false}} = socket),
    do: {:noreply, shown(socket)}

  def handle_info(:ran_out, socket), do: {:noreply, socket}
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

  # The whole machine's CPU is never coloured: a sum hides one core held at
  # 100% and calls a busy minute trouble. The cores say it (`UI.Vitals.cores/1`).
  # A load average is not CPU use (`UI.load_reading/1`): never coloured.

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
    # Drawn by core, the agents' part is not on the drawing: no swatches.
    swatch = fn s -> if vitals[:per_cpu], do: nil, else: s end

    [
      {swatch.(:part), "Agents", machine_share(mine, cpus)},
      {swatch.(:whole), "Everything else", machine_share(cpu - mine, cpus)},
      is_integer(cpus) &&
        {swatch.(:free), "Idle", machine_share(max(cpus * 100 - cpu, 0), cpus)},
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
  # version, how it stands against the version every machine runs, and a
  # button to install it, or the install going on.
  defp coding_agents(m, installs) do
    for provider <- Loopyard.Installs.providers() do
      name = provider.kind
      title = provider.cli
      tool = Loopyard.Installs.tool(name)
      # The version agents run there (what the machine has on its PATH, or
      # the newest it keeps): never a fact that holds no version.
      version = provider.launch.current_version(m.facts)
      info = Loopyard.AgentVersions.info(name)
      fleet = info.fleet

      install =
        installs[{m.machine.id, name}] || Loopyard.Installs.state(m.machine.id, name) ||
          (fleet && Loopyard.Installs.state(m.machine.id, "#{name}@#{fleet}"))

      have =
        if fleet && fleet in Loopyard.Installs.versions(m.facts, name), do: fleet, else: version

      %{
        name: name,
        title: title,
        icon: {:provider, provider[:icon]},
        have: have || (tool.fact && is_binary(m.facts[tool.fact]) && :unread),
        phase: install && install.phase,
        line: install && List.last(install.lines),
        pin: info,
        standing: standing_lines(title, harness_standing(m, name, fleet), fleet, info)
      }
    end
  end

  # This machine against the version every machine runs: what is held
  # back or pinned for every machine, then how this one stands.
  defp standing_lines(title, standing, fleet, info) do
    every =
      cond do
        is_nil(fleet) ->
          nil

        info.pin ->
          "Pinned to #{fleet} on every machine"

        info.held != [] ->
          "#{title} #{hd(info.held)} did not work, so every machine went back to #{fleet}"

        true ->
          nil
      end

    here =
      case standing do
        :cannot_run -> "Has #{fleet}, which every machine runs, but it does not run here"
        {:fetching, have} -> "Has #{have}; fetching #{fleet}, which every machine runs"
        {:failed, why} -> "Could not fetch #{fleet}" <> if(why, do: ": #{why}", else: "")
        _ -> nil
      end

    Enum.reject([every, here], &is_nil/1)
  end

  # Each harness piece as every machine runs it: the version, what is held
  # back and why, when the server last looked, and which machines lag.
  defp harnesses(machines) do
    kinds =
      for provider <- Loopyard.Installs.providers() do
        name = provider.kind
        info = Loopyard.AgentVersions.info(name)
        rows = for m <- machines, m.attached, do: {m, harness_standing(m, name, info.fleet)}

        name
        |> harness_row(provider.cli, info, rows)
        |> Map.put(:icon, {:provider, provider[:icon]})
      end

    node = Loopyard.AgentVersions.info("node")

    node_rows =
      for m <- machines,
          node.fleet,
          m.attached,
          own = get_in(m.facts, ["acp", "node"]),
          is_list(own) and own != [],
          do: {m, if(node.fleet in own, do: :on, else: {:fetching, hd(own)})}

    kinds ++ [harness_row("node", "Node", node, node_rows)]
  end

  # How a machine stands on a coding agent, for the table: having the
  # version every machine runs is not being on it when its runner says it
  # does not run there (`Loopyard.Harnesses.runs/3`).
  defp harness_standing(m, kind, fleet) do
    case Loopyard.Harnesses.standing(m, kind) do
      :on ->
        if Loopyard.Harnesses.runs(m.facts, kind, fleet) == false, do: :cannot_run, else: :on

      other ->
        other
    end
  end

  defp harness_row(piece, title, info, rows) do
    counted = for {m, st} <- rows, st not in [:none, :unknown, :offline, nil], do: {m, st}
    on = Enum.count(counted, &(elem(&1, 1) == :on))

    behind =
      for {m, st} <- counted, st != :on do
        case st do
          :cannot_run -> "#{m.machine.name} cannot run it"
          {:failed, _} -> "#{m.machine.name} could not fetch it"
          {:fetching, have} -> "#{m.machine.name} on #{have}"
        end
      end

    %{
      on: on,
      of: length(counted),
      piece: piece,
      title: title,
      version: info.fleet,
      pin: info.pin,
      kind?: piece in @kinds,
      line: harness_line(piece, title, info),
      icon: :package,
      # Only when a machine is not on it: how many are, and what keeps it.
      # One fetching it is on its way; one that could not is trouble.
      trouble?:
        Enum.any?(counted, fn {_, st} -> st == :cannot_run or match?({:failed, _}, st) end),
      short:
        if(info.fleet && behind != [],
          do: "On #{on} of #{length(counted)} machines: " <> Enum.join(behind, ", ")
        )
    }
  end

  defp harness_line(piece, title, info) do
    cond do
      info.pin ->
        "Pinned by an owner: every machine stays on it until unpinned"

      info.held != [] ->
        "#{title} #{hd(info.held)} did not start on a machine, so every machine went back to #{info.fleet}. " <>
          "They stay on it until a newer one comes"

      info.fleet == nil and info.error ->
        info.error

      info.fleet == nil ->
        "Each machine runs its own newest until the server has looked"

      true ->
        what_for(piece)
    end
  end

  # What each piece of a machine's software is there for, in a few words.
  defp what_for("loopyard"), do: "Runs the agents"
  defp what_for("node"), do: "What Codex runs on"
  defp what_for(_cli), do: "Command line tool"

  # A build as the day it was made ("Dec 24"): its whole name is for a log.
  defp build_day(
         <<_year::binary-size(4), month::binary-size(2), day::binary-size(2), "-", _::binary>>
       ) do
    with {m, ""} when m in 1..12 <- Integer.parse(month),
         {d, ""} when d in 1..31 <- Integer.parse(day) do
      Enum.at(~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec), m - 1) <> " #{d}"
    else
      _ -> nil
    end
  end

  defp build_day(_build), do: nil

  # Loopyard's own part of a machine: the build it runs, or how it stands
  # where the build has no day to name.
  defp own_version(m, updates) do
    case updates.machines[m.machine.id] do
      %{look: %{software: %{}}} -> "Behind"
      _ -> build_day(m.facts["build"]) || "Up to date"
    end
  end

  # The Node Loopyard keeps on a machine for its command line tools.
  defp own_node(m) do
    case get_in(m.facts, ["acp", "node"]) do
      [newest | _] -> newest
      _ -> "Not needed"
    end
  end

  defp checked_words(checking?, harnesses) do
    at =
      harnesses
      |> Enum.map(&Loopyard.AgentVersions.info(&1.piece).checked)
      |> Enum.filter(&is_integer/1)
      |> Enum.max(fn -> nil end)

    cond do
      checking? -> "Looking for new versions…"
      at -> "Looked for new versions " <> LoopyardWeb.UI.Words.ago(at * 1000)
      true -> "Not looked for new versions yet"
    end
  end

  # What agents need from the machine that it lacks (its "needs" fact,
  # `LoopyardRunner.Needs`), said before the first agent trips on it. The
  # command line tools bring git with them, so only they are named then.
  defp missing_needs(facts) do
    missing = for {name, "missing"} <- facts["needs"] || %{}, do: name

    cond do
      "command-line-tools" in missing ->
        [
          "This Mac has no command line tools, which agents need for git and to build code. " <>
            "Install them on it with xcode-select --install; Loopyard does not install them."
        ]

      "git" in missing ->
        [
          "This machine has no git, which agents need for most projects. Loopyard does not install it."
        ]

      true ->
        []
    end
  end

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
  # A standalone probe tells us nothing about the app that takes pictures.
  # Never suggest granting system-wide recording access to a script host.
  defp screen_capture(%{"screen_capture_app" => "osascript"}), do: nil

  defp screen_capture(%{"screen_capture" => false} = facts) do
    app = facts["screen_capture_app"] || "the app Loopyard was started from"

    "Agents here can take pictures of web pages (in a headless browser) and of the iOS " <>
      "Simulator. To let them picture this Mac's own screen and app windows too, allow " <>
      "#{app} under System Settings → Privacy & Security → Screen Recording, " <>
      "then start Loopyard again."
  end

  defp screen_capture(_facts), do: nil

  # A machine's software in one line (`LoopyardWeb.SoftwareLine`): its
  # program being replaced, as its runner says while attached, or its
  # kernel's bundle, or that its ports wait on an update nothing brings;
  # nil when there is none of these.
  defp update_words(m, updates, kernels, bundle) do
    LoopyardWeb.UpdateLine.words(
      updates.machines[m.machine.id],
      updates.pass,
      software(m, kernels, bundle),
      m
    )
  end

  defp software(m, kernels, bundle) do
    LoopyardWeb.SoftwareLine.words(
      kernels[m.machine.id],
      if(m.attached, do: m.facts["update"]),
      bundle,
      Flow.name(),
      m.machine.name,
      not stuck_without_ports?(m),
      m.kept,
      if(m.attached, do: (m.vitals || %{})["software"])
    )
  end

  # Attached, unable to carry ports (`Loopyard.RunnerLink.streams?/1`),
  # and offered nothing: a runner from before builds were taken over the
  # link (one that takes them is offered this server's as it attaches;
  # the server's own is replaced).
  defp stuck_without_ports?(m) do
    m.attached and m.facts["streams"] == false and not m.machine.local and
      not (is_binary(m.facts["build"]) and is_binary(m.facts["program"]))
  end

  # Start at login, as the machine said it (`LoopyardRunner.Login.report/2`,
  # its "login" fact): the value on the row, the line under it, what
  # opening the row says, and the change it offers (nil for none).
  # `server?` for this server's own machine.
  @doc false
  def at_login(report, server? \\ false)

  def at_login(nil, _server?) do
    %{
      value: "Needs an update",
      line:
        "Its runner is from an older Loopyard, which does not say. Run the command from " <>
          "Add a machine on that Mac to bring it up to date, and it can be set here.",
      detail: nil,
      offer: nil,
      tone: nil
    }
  end

  def at_login(%{"service" => "unsupported"}, _server?) do
    %{
      value: "Not on this system",
      line: "Starting at login is made for macOS only so far.",
      detail: nil,
      offer: nil,
      tone: nil
    }
  end

  # Kept going by a launchd job of another name: an agent of its own beside
  # it would start a second copy at login, so it is not offered.
  # loopyard-live's job (`ai.loopyard.local-<port>`) is not this: it has the
  # agent's own name, and hands the server to the agent at its next deploy.
  def at_login(%{"self" => how, "manager" => label} = report, server?)
      when how in ["submitted", "other"] do
    if how == "submitted" and String.starts_with?(label, "ai.loopyard.local-"),
      do: settable(report, server?),
      else: another_job(label)
  end

  def at_login(%{"service" => service} = report, server?)
      when service in ["on", "off", "none", "waiting"],
      do: settable(report, server?)

  def at_login(report, _server?) do
    %{value: "Not known", line: nil, detail: nil, offer: nil, tone: nil}
    |> failed(report["error"])
  end

  defp another_job(label) do
    %{
      value: "Another job",
      line: "Started by the launchd job #{label}, not by its own login item.",
      detail:
        "This is that job's to keep, so it is not changed here: a login item of its own " <>
          "would start a second copy.",
      offer: nil,
      tone: nil
    }
  end

  defp settable(%{"service" => service} = report, server?) do
    keeper =
      case report["self"] do
        "hand" -> :hand
        "submitted" -> :live
        _ -> :service
      end

    checkout? = report["installable"] == false

    {value, line, offer} =
      case service do
        "on" ->
          {"On", restart_line(report), false}

        "waiting" when keeper == :live ->
          {"On",
           "It starts at the next login; until then loopyard-live keeps it running, and its " <>
             "next deploy hands it over. " <> restart_line(report), false}

        "waiting" ->
          {"On",
           "It starts at the next login; until then it runs in Terminal. " <>
             restart_line(report), false}

        "off" ->
          {"Off",
           "Loopyard keeps running until this Mac restarts, then stays off until someone " <>
             "starts it there.", true}

        "none" when checkout? and server? ->
          {"Off", "This is a development server; start at login is for an installed Loopyard.",
           nil}

        "none" when checkout? ->
          {"Off", "Started from a checkout; it will not come back by itself.", nil}

        "none" when keeper == :live ->
          {"Off",
           "Started by loopyard-live, which starts it again if it ends, but it will not come " <>
             "back after this Mac restarts.", true}

        "none" when keeper == :hand ->
          {"Off", "Started by hand in Terminal; it will not come back after this Mac restarts.",
           true}

        "none" ->
          {"Off", "It keeps running until this Mac restarts, and does not come back after.", true}
      end

    %{
      value: value,
      line: line,
      detail:
        case offer do
          false ->
            "Turned off, Loopyard keeps running until this Mac restarts, then stays off " <>
              "until someone starts it there."

          true when keeper == :live ->
            "Turned on, it starts at every login from the next one, and again if it ends. " <>
              "Until then loopyard-live keeps it running; its next deploy hands it over."

          true when keeper == :hand ->
            "Turned on, it starts at every login from the next one, and again if it ends. " <>
              "Until then it keeps running in Terminal."

          true ->
            "Turned on, it starts at every login, and again if it ends."

          nil ->
            nil
        end,
      offer: offer,
      # Not coming back after a restart is the exception: said in colour,
      # with the one button that changes it.
      tone: if(service == "none" and offer == true, do: :warn)
    }
    |> failed(report["error"])
  end

  # A change launchd refused: the one thing here in colour.
  defp failed(words, nil), do: words
  defp failed(words, error), do: %{words | line: "It could not be changed: #{error}", tone: :warn}

  # What a restart does on that Mac, true for it: a per-user login item
  # starts at login, not at power-on.
  defp restart_line(%{"auto_login" => true}),
    do: "After a restart this Mac logs in and Loopyard comes back by itself."

  defp restart_line(%{"filevault" => true}),
    do:
      "After a restart this Mac waits at its login window, and Loopyard comes back when " <>
        "someone logs in. FileVault is on, and macOS does not allow automatic login with " <>
        "FileVault, so someone must unlock this Mac after a restart."

  defp restart_line(_report),
    do:
      "After a restart this Mac waits at its login window, and Loopyard comes back when " <>
        "someone logs in. To have it come back by itself, turn on automatic login there, " <>
        "in System Settings → Users & Groups."

  # Where Add a machine is: running the command, allowing what asked, or
  # done.
  defp at_step(%{joined: joined}) when joined != nil, do: 3
  defp at_step(%{request: nil}), do: 1
  defp at_step(_assigns), do: 2

  defp joined(_machines, nil), do: nil

  defp joined(machines, id) do
    case Enum.find(machines, &(&1.machine.id == id)) do
      %{machine: machine} -> machine
      nil -> nil
    end
  end

  defp owner_only do
    case for(%{role: "owner", name: name} <- People.list(), do: name) do
      [] ->
        "Only an owner adds, allows, sets up again or removes a machine."

      names ->
        "Only an owner adds, allows, sets up again or removes a machine: ask #{or_list(names)}."
    end
  end

  defp or_list([one]), do: one
  defp or_list(names), do: Enum.join(Enum.drop(names, -1), ", ") <> " or " <> List.last(names)

  # The end of a machine's key, as its runner printed it when it joined,
  # for whoever ran the line to see the right machine joined. Nil for this
  # machine, which has no key of its own.
  defp key_words(%{key: key}) when is_binary(key),
    do: "Its key ends …#{Loopyard.Pin.tail(key)}: the same ending Terminal showed on that Mac."

  defp key_words(_machine), do: nil

  # How a machine's runner is linked, in words: nil when none is attached,
  # and for this machine itself, which says so already.

  attr :id, :string, required: true, doc: "the machine's"
  attr :words, :map, required: true, doc: "`at_login/1`'s"
  attr :owner?, :boolean, required: true
  attr :editing, :string, default: nil
  attr :class, :any, default: nil

  # Start at login: the row says how it is, the line under it what a
  # restart does there, and opening the row says what the change would do,
  # with the one button that makes it (an owner's).
  defp start_at_login(assigns) do
    ~H"""
    <div id="start-at-login" class={["space-y-near", @class]}>
      <div class={box_class()}>
        <.setting row="login" label="Start at login" value={@words.value} editing={@editing}>
          <.note :if={@words.detail} small class="pb-near">{@words.detail}</.note>
          <.button
            :if={@owner? and @words.offer != nil}
            id="login-change"
            phx-click="login"
            phx-value-id={@id}
            phx-value-on={to_string(@words.offer)}
          >
            {if @words.offer, do: "Turn on", else: "Turn off"}
          </.button>
          <.note :if={!@owner? and @words.offer != nil} small>Only an owner changes this.</.note>
          <.note :if={!@words.detail and @words.offer == nil} small>Nothing to change here.</.note>
        </.setting>
      </div>
      <p
        :if={@words.line}
        id="start-at-login-line"
        class={["px-mid text-meta", if(@words.tone, do: tone_class(@words.tone), else: soft_class())]}
      >
        {@words.line}
      </p>
    </div>
    """
  end

  defp without_words(without) do
    Enum.map_join(Enum.filter(["shell", "screen", "awake"], &(&1 in without)), " and ", fn
      "shell" -> "a terminal"
      "screen" -> "screen sharing"
      "awake" -> "staying awake"
    end)
  end

  @doc """
  Stay awake on a machine's page (`LoopyardRunner.Awake`): what the row
  says, what opening it says, and the switch it offers (`true` Turn on,
  `false` Turn off, nil none). Nil, and no row, when its runner does not
  say it can (one from before it, or none attached). The machine's own
  say (`--no-awake`, a system with no way) comes first and has no switch.
  """
  def awake_words(%{machine: machine, attached: true, facts: facts}) do
    name = machine.name

    case (facts["services"] || %{})["awake"] do
      nil ->
        nil

      "refused" ->
        %{
          value: "Turned off on this machine",
          offer: nil,
          detail:
            "#{name} was set up with --no-awake, so it sleeps as its system says whatever " <>
              "this server says. Running its command there again without --no-awake is the " <>
              "way to change that."
        }

      "unsupported" ->
        %{
          value: "Not available on this system",
          offer: nil,
          detail: "#{name}'s system has no way Loopyard can keep it awake yet."
        }

      _ ->
        if machine.awake == false,
          do: %{
            value: "Off",
            offer: true,
            detail:
              "#{name} sleeps as its system says, and its agents cannot be reached until it " <>
                "wakes. Turned on, it stays awake while Loopyard runs there."
          },
          else: %{
            value: "On",
            offer: false,
            detail:
              "#{name} stays awake while Loopyard runs there, so its agents can be reached. " <>
                "Its display can still sleep."
          }
    end
  end

  def awake_words(_m), do: nil

  attr :id, :string, required: true, doc: "the machine's"
  attr :words, :map, required: true, doc: "`awake_words/1`'s"
  attr :owner?, :boolean, required: true
  attr :editing, :string, default: nil

  # Stay awake: the row says how it is, and opening it says what that
  # means, with the one button that changes it (an owner's).
  defp stay_awake(assigns) do
    ~H"""
    <div id="stay-awake" class="pt-mid">
      <div class={box_class()}>
        <.setting row="awake" label="Stay awake" value={@words.value} editing={@editing}>
          <.note small class="pb-near">{@words.detail}</.note>
          <.button
            :if={@owner? and @words.offer != nil}
            id="awake-change"
            phx-click="awake"
            phx-value-id={@id}
            phx-value-on={to_string(@words.offer)}
          >
            {if @words.offer, do: "Turn on", else: "Turn off"}
          </.button>
          <.note :if={!@owner? and @words.offer != nil} small>Only an owner changes this.</.note>
        </.setting>
      </div>
    </div>
    """
  end

  @doc """
  Terminal on a machine's page, as an owner sees it (`Loopyard.Terminals`):
  what the row says, the window it opens when a shell can be opened, the
  line under it, what opening the row says, and the switch it offers
  (`true` Turn on, `false` Turn off, nil none). The machine's own say
  (`--no-shell`, a system with no shell) comes first and has no switch:
  only running its command there again changes it.
  """
  def terminal_words(%{machine: machine} = m) do
    name = machine.name
    service = if m.attached, do: Loopyard.Terminals.service(machine.id)

    cond do
      service == "refused" ->
        %{
          value: "Set up without it",
          window: nil,
          line: nil,
          offer: nil,
          detail:
            "#{name} was set up with --no-shell, so it refuses a terminal whatever this " <>
              "server says. Running its command there again without --no-shell is the way to " <>
              "change that."
        }

      service == "unsupported" ->
        %{
          value: "Not on this system",
          window: nil,
          line: nil,
          offer: nil,
          detail: "#{name}'s system has no terminal Loopyard can open yet."
        }

      machine.terminal == false ->
        %{
          value: "Off",
          window: nil,
          line: nil,
          offer: true,
          detail:
            "Turned off here: nobody opens a shell on #{name} from Loopyard. Turned on, an " <>
              "owner can, from this page."
        }

      service == nil ->
        %{
          value: "Not linked",
          window: nil,
          line: nil,
          offer: false,
          detail: "A shell opens here once #{name} is linked."
        }

      true ->
        %{
          value: "Open",
          window: "/machines/#{machine.id}/terminal",
          line: "A login shell on #{name}, for owners.",
          offer: false,
          detail: nil
        }
    end
  end

  @doc """
  Screen on a machine's page, as an owner sees it (`Loopyard.Screens`):
  the same shape as `terminal_words/1`. Where a screen can be opened the
  row opens its page (`/machines/:id/screen`) in a window of its own; the
  machine's own say (`--no-screen`, a system with no way) comes first and
  has no switch; Screen Sharing off on that Mac says where it is turned
  on, which only someone at that Mac can do.
  """
  def screen_words(%{machine: machine} = m) do
    name = machine.name
    service = if m.attached, do: Loopyard.Screens.service(machine.id)

    cond do
      service == "refused" ->
        %{
          value: "Set up without it",
          window: nil,
          line: nil,
          offer: nil,
          detail:
            "#{name} was set up with --no-screen, so it refuses screen sharing whatever this " <>
              "server says. Running its command there again without --no-screen is the way to " <>
              "change that."
        }

      service == "unsupported" ->
        %{
          value: "Not on this system",
          window: nil,
          line: nil,
          offer: nil,
          detail: "#{name}'s system has no screen sharing Loopyard can open yet."
        }

      machine.screen == false ->
        %{
          value: "Off",
          window: nil,
          line: nil,
          offer: true,
          detail:
            "Turned off here: nobody opens #{name}'s screen from Loopyard. Turned on, an " <>
              "owner can, from this page."
        }

      service == nil ->
        %{
          value: "Not linked",
          window: nil,
          line: nil,
          offer: false,
          detail: "The screen opens here once #{name} is linked."
        }

      service == "off" ->
        %{
          value: "Off on that Mac",
          window: nil,
          line: nil,
          offer: false,
          detail:
            "Screen Sharing is off on #{name}. Someone at that Mac turns it on, as an " <>
              "administrator, in System Settings, General, Sharing. This page sees it within " <>
              "a minute."
        }

      true ->
        %{
          value: "Open",
          window: "/machines/#{machine.id}/screen",
          line: "#{name}'s screen, for owners. #{name} asks for its own login.",
          offer: false,
          detail: nil
        }
    end
  end

  attr :id, :string, required: true, doc: "the machine's"
  attr :words, :map, required: true, doc: "`screen_words/1`'s"
  attr :opens, :any, default: :page, doc: "`Sharing.opens/2`'s"
  attr :said, :string, default: nil, doc: "what Screen Sharing opened from here is doing"
  attr :editing, :string, default: nil

  # Screen: one row, as Terminal's. Where a screen can be opened the row
  # opens it: in Screen Sharing on the machine the person is at, in Open
  # on's list when that cannot be told, or else in the page. The line
  # under it says how that goes and has the switch; otherwise opening the
  # row says why not, with the switch where there is one.
  defp screen_row(assigns) do
    ~H"""
    <div id="machine-screen" class="space-y-near pt-mid">
      <div class={box_class()}>
        <.setting
          :if={@words.window && @opens == :page}
          row="screen"
          label="Screen"
          value={@words.value}
          window={@words.window}
        />
        <.setting
          :if={@words.window && match?({:at, _, _}, @opens)}
          row="screen"
          label="Screen"
          value={@words.value}
          click="screen_share"
          click_at={elem(@opens, 1)}
        />
        <.setting
          :if={@words.window && match?({:choose, _}, @opens)}
          row="screen"
          label="Screen"
          value={@words.value}
          editing={@editing}
        >
          <p class={["text-meta", soft_class()]}>Open on</p>
          <ul id="screen-open-on" class="pt-minor">
            <.row
              :for={{at, name} <- elem(@opens, 1)}
              id={"screen-on-#{at}"}
              phx-click="screen_share"
              phx-value-at={at}
            >
              {name}
            </.row>
            <.row id="screen-in-page" href={@words.window} target="_blank" data-shell="window">
              In this page
            </.row>
          </ul>
        </.setting>
        <.setting
          :if={!@words.window}
          row="screen"
          label="Screen"
          value={@words.value}
          editing={@editing}
        >
          <.note small class="pb-near">{@words.detail}</.note>
          <.button
            :if={@words.offer != nil}
            id="screen-change"
            phx-click="screen"
            phx-value-id={@id}
            phx-value-on={to_string(@words.offer)}
          >
            {if @words.offer, do: "Turn on", else: "Turn off"}
          </.button>
        </.setting>
      </div>
      <p
        :if={@words.line}
        id="screen-line"
        role="status"
        class={["px-mid text-meta", soft_class()]}
      >
        {@said || screen_line(@words, @opens)}
        <button
          :if={@words.offer == false}
          id="screen-off"
          type="button"
          phx-click="screen"
          phx-value-id={@id}
          phx-value-on="false"
          class="underline"
        >
          Turn off
        </button>
      </p>
    </div>
    """
  end

  # The line under an open Screen row: where it opens, and whose login.
  defp screen_line(words, {:at, _, here}),
    do: String.replace(words.line, ", for owners.", ", in Screen Sharing on #{here}, for owners.")

  defp screen_line(words, {:choose, _}),
    do: String.replace(words.line, ", for owners.", ", in Screen Sharing, for owners.")

  defp screen_line(words, _page), do: words.line

  attr :id, :string, required: true, doc: "the machine's"
  attr :words, :map, required: true, doc: "`terminal_words/1`'s"
  attr :editing, :string, default: nil

  # Terminal: one row. Where a shell can be opened the row opens it, and
  # the line under it has the switch; otherwise opening the row says why
  # not, with the switch where there is one.
  defp terminal_row(assigns) do
    ~H"""
    <div id="machine-terminal" class="space-y-near pt-mid">
      <div class={box_class()}>
        <.setting
          :if={@words.window}
          row="terminal"
          label="Terminal"
          value={@words.value}
          window={@words.window}
        />
        <.setting
          :if={!@words.window}
          row="terminal"
          label="Terminal"
          value={@words.value}
          editing={@editing}
        >
          <.note small class="pb-near">{@words.detail}</.note>
          <.button
            :if={@words.offer != nil}
            id="terminal-change"
            phx-click="terminal"
            phx-value-id={@id}
            phx-value-on={to_string(@words.offer)}
          >
            {if @words.offer, do: "Turn on", else: "Turn off"}
          </.button>
        </.setting>
      </div>
      <p :if={@words.line} id="terminal-line" class={["px-mid text-meta", soft_class()]}>
        {@words.line}
        <button
          :if={@words.offer == false}
          id="terminal-off"
          type="button"
          phx-click="terminal"
          phx-value-id={@id}
          phx-value-on="false"
          class="underline"
        >
          Turn off
        </button>
      </p>
    </div>
    """
  end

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
  defp join_line(address, code, without \\ []) do
    if address && code && reachable?(), do: InstallController.line(address, code, without)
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

  # --- a machine's pages ---

  # What a machine's pages are drawn from, read as they are.
  defp of_machine(assigns) do
    m = Enum.find(assigns.machines, &(&1.machine.id == assigns.id))
    use = m && Fleet.machine(assigns.fleet, m)
    vitals = m && m.attached && machine_vitals(m)
    agent_vitals = if vitals, do: vitals_agents(use, m), else: []
    login = m && m.attached && at_login(m.facts["login"], m.machine.local)

    assign(assigns,
      m: m,
      use: use,
      vitals: vitals || nil,
      # The one rule every view of machines colours by.
      strain: Loopyard.Vitals.strain(vitals || nil),
      agent_vitals: agent_vitals,
      series: vitals && UIVitals.series(vitals, Enum.map(agent_vitals, &elem(&1, 2))),
      open: if(m, do: Enum.count(assigns.ports, &(&1.machine_id == m.machine.id)), else: 0),
      cards: cards(assigns),
      words: m && update_words(m, assigns.updates, assigns.kernels, assigns.bundle),
      layers:
        m &&
          LoopyardWeb.Layers.of(m, assigns.kernels[m.machine.id], assigns.bundle, Flow.name()),
      wire:
        m &&
          Loopyard.WireWatch.health(
            Loopyard.WireWatch.machine(m.machine.id),
            m.machine.local == true,
            Loopyard.now()
          ),
      login_warns: match?(%{tone: :warn}, login) && login.line
    )
  end

  defp frame(assigns),
    do: %{
      panes: assigns[:panes] == true,
      socket: assigns.socket,
      me: assigns[:person],
      flash: assigns.flash,
      m: assigns.m
    }

  attr :panes, :boolean, required: true
  attr :socket, :any, required: true
  attr :me, :any, required: true
  attr :flash, :map, required: true
  attr :m, :map, required: true
  attr :title, :string, required: true, doc: "what it is, up to the machine's name"
  slot :inner_block, required: true

  # A page about one thing of a machine: the machine is in its title and is
  # where it goes back to.
  defp machine_page(assigns) do
    ~H"""
    <.shell
      panes={@panes}
      active={:machines}
      socket={@socket}
      me={@me}
      flash={@flash}
      title={@m && "#{@title} #{@m.machine.name}"}
      back={if @m, do: ~p"/machines/#{@m.machine.id}", else: ~p"/machines"}
      back_label={if @m, do: @m.machine.name, else: "Machines"}
    >
      <p :if={!@m} class="px-mid text-body">There is no such machine.</p>
      <%= if @m do %>
        {render_slot(@inner_block)}
      <% end %>
    </.shell>
    """
  end

  attr :m, :map, required: true

  # The way to the command, where a line says to run it.
  defp set_up_again(assigns) do
    ~H"""
    <.text_link
      :if={!@m.machine.local}
      id="to-set-up-again"
      navigate={~p"/machines/#{@m.machine.id}/settings"}
      data-shell="push"
    >
      Set up again
    </.text_link>
    """
  end

  defp unread(assigns) do
    ~H"""
    <.note class="px-mid">
      Nothing read yet. It shows here once the machine is attached and reports.
    </.note>
    """
  end

  defp used(part, whole) when is_number(part) and is_number(whole) and whole > 0, do: part / whole
  defp used(_part, _whole), do: nil

  defp cpu_used(%{cpu: cpu, cpus: cpus}) when is_number(cpu) and is_integer(cpus),
    do: used(cpu, cpus * 100)

  defp cpu_used(%{load: load, cpus: cpus}) when is_number(load) and is_integer(cpus),
    do: used(load, cpus)

  defp cpu_used(_vitals), do: nil

  defp disk_taken(%{disk_total_kb: total, disk_free_kb: free}), do: total - free

  defp software_line(_m, %{line: line}, _updates), do: line
  defp software_line(%{attached: true} = m, _words, updates), do: own_version(m, updates)
  defp software_line(_m, _words, _updates), do: nil

  # One machine is a page of what it is and how it is doing now, and a page
  # further in for each thing about it: its CPU, its memory, its software.
  # Its agents and ports are the Agents and Ports pages, of this machine
  # alone (`FleetLive`, `PortsLive`).
  @impl true
  def render(%{live_action: :show} = assigns) do
    assigns = of_machine(assigns)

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
          <.set_up_again :if={@owner?} m={@m} />
        </p>
        <p :if={@m.switching} id="machine-switching" class="text-body">
          {LoopyardWeb.SoftwareLine.updating(@m.switching, @m.kept)}
        </p>
        <p
          :if={!@m.switching and !@m.outdated and @m.refused == :needs_remote_access}
          class="text-body"
        >
          It tried to link through the relay, which needs <.link
            navigate={~p"/remote/subscription"}
            class="underline"
          >remote access</.link>.
          On {Flow.name()}'s own network it links directly, for free. Agents here wait until it does.
        </p>
        <.note :if={!@m.switching and !@m.outdated and @m.refused != :needs_remote_access}>
          No runner is attached. Agents here wait until one is.
        </.note>
      </div>

      <div :if={@m && @cards != []} class="max-w-md px-mid pb-major">
        <Asking.cards entries={@cards} wrong={@wrong} allow={@owner?} />
      </div>

      <.portrait
        :if={@m && @m.attached}
        m={@m}
        vitals={@vitals}
        up={@use.up}
        processes={@use.processes}
      />

      <div
        :if={@m}
        id="machine-parts"
        class="grid grid-cols-1 gap-x-major gap-y-major pt-major lg:grid-cols-2"
      >
        <div class="space-y-major">
          <.rows :if={@m.attached && @vitals} id="machine-now">
            <.part_row
              id="to-cpu"
              to={~p"/machines/#{@m.machine.id}/cpu"}
              icon={:cpu}
              label="CPU"
              figure={cpu_figure(@vitals)}
              used={cpu_used(@vitals)}
              tone={@strain.cpu}
            />
            <.part_row
              id="to-memory"
              to={~p"/machines/#{@m.machine.id}/memory"}
              icon={:memory}
              label="Memory"
              figure={memory(@vitals.mem_used_kb)}
              used={used(@vitals.mem_used_kb, @vitals.mem_total_kb)}
              tone={@strain.mem}
            />
            <.part_row
              :if={@vitals.disk_total_kb}
              id="to-disk"
              to={~p"/machines/#{@m.machine.id}/disk"}
              icon={:disk}
              label="Disk"
              figure={@vitals.disk_free_kb && storage(disk_taken(@vitals))}
              used={@vitals.disk_free_kb && used(disk_taken(@vitals), @vitals.disk_total_kb)}
              tone={@strain.disk}
            />
          </.rows>
          <.rows>
            <.part_row
              id="to-agents"
              to={~p"/machines/#{@m.machine.id}/agents"}
              icon={:agent}
              label="Agents"
              figure={agents_words(@use.agents)}
            />
            <.part_row
              id="to-ports"
              to={~p"/machines/#{@m.machine.id}/ports"}
              icon={:plug}
              label="Ports"
              figure={if @open == 0, do: "None open", else: "#{@open} open"}
            />
          </.rows>
        </div>
        <div class="space-y-major">
          <%!-- What a person comes here to open, one press away. --%>
          <div :if={@owner?} id="machine-get-in" class="-mt-mid">
            <.terminal_row id={@m.machine.id} words={terminal_words(@m)} editing={@editing} />
            <.screen_row
              id={@m.machine.id}
              words={screen_words(@m)}
              opens={Sharing.opens(@seen, @machines)}
              said={Sharing.words(@sharing, @m.machine, @machines)}
              editing={@editing}
            />
          </div>
          <.rows>
            <.part_row
              id="to-machine-software"
              to={~p"/machines/#{@m.machine.id}/software"}
              icon={:package}
              label="Software"
              line={software_line(@m, @words, @updates)}
              detail={
                [LoopyardWeb.Layers.line(@layers), tools_line(@m)]
                |> Enum.filter(& &1)
                |> Enum.join(" · ")
              }
              tone={@words && @words.tone}
            />
            <.part_row
              id="to-connection"
              to={~p"/machines/#{@m.machine.id}/connection"}
              icon={:globe}
              label="Connection"
              line={elem(@wire, 1)}
              tone={elem(@wire, 0)}
            />
            <.part_row
              id="to-machine-settings"
              to={~p"/machines/#{@m.machine.id}/settings"}
              icon={:gear}
              label="Settings"
              line={if(@login_warns, do: @login_warns, else: "Name, folders, starting and sleep")}
              tone={if @login_warns, do: :warn}
            />
          </.rows>
        </div>
      </div>
    </.shell>
    """
  end

  def render(%{live_action: :cpu} = assigns) do
    assigns = of_machine(assigns)

    ~H"""
    <.machine_page {frame(assigns)} title={title_of(:cpu)}>
      <.unread :if={!@vitals} />
      <div :if={@vitals} id="machine-vitals">
        <.chart
          id="machine-cpu"
          label={if @series.cpu_by == :cpu, do: "CPU", else: "CPU, by the load"}
          figure={cpu_figure(@vitals)}
          of={@vitals.cpus && "of #{@vitals.cpus} cores"}
          end_at={@vitals.at}
          top={@vitals.cpus && @vitals.cpus * 100}
          whole={@series.cpu}
          part={@series.cpu_agents}
          ticks={[{0.5, "50%"}, {1.0, "100%"}]}
          say={&machine_share(&1, @vitals.cpus)}
          legend={cpu_legend(@vitals, @series, @agent_vitals)}
        >
          <:plot :if={@vitals[:per_cpu]}>
            <LoopyardWeb.UI.Vitals.cores vitals={@vitals} />
          </:plot>
        </.chart>
        <.section id="machine-users" label="What is using it">
          <.users by={:cpu} machine={@vitals} agents={@agent_vitals} series={@series} />
        </.section>
      </div>
    </.machine_page>
    """
  end

  def render(%{live_action: :memory} = assigns) do
    assigns = of_machine(assigns)

    ~H"""
    <.machine_page {frame(assigns)} title={title_of(:memory)}>
      <.unread :if={!@vitals} />
      <div :if={@vitals} id="machine-vitals">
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
        <.section id="machine-users" label="What is using it">
          <.users by={:memory} machine={@vitals} agents={@agent_vitals} series={@series} />
        </.section>
      </div>
    </.machine_page>
    """
  end

  def render(%{live_action: :disk} = assigns) do
    assigns = of_machine(assigns)

    ~H"""
    <.machine_page {frame(assigns)} title={title_of(:disk)}>
      <.unread :if={!(@vitals && @vitals.disk_total_kb)} />
      <div :if={@vitals} id="machine-vitals">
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
    </.machine_page>
    """
  end

  # What Loopyard keeps on this machine so agents run there, each at the
  # version it has, under where it stands as a whole.
  def render(%{live_action: :installed} = assigns) do
    assigns = of_machine(assigns)

    ~H"""
    <.machine_page {frame(assigns)} title={title_of(:installed)}>
      <.section id="machine-coding-agents">
        <LoopyardWeb.UpdateLine.block
          :if={@words}
          id={@m.machine.id}
          words={@words}
          owner?={@owner?}
          stops={
            with %{plan: %{} = plan} <- @updates.machines[@m.machine.id],
                 do: LoopyardWeb.UpdateLine.stops_words(plan),
                 else: (_ -> nil)
          }
          history={LoopyardWeb.SoftwareLine.history(@kernels[@m.machine.id], @bundle)}
        />
        <p :if={@owner? and stuck_without_ports?(@m)} class="px-mid pb-mid text-body">
          <.set_up_again m={@m} />
        </p>
        <div :if={@m.attached} class="max-w-2xl">
          <.rows>
            <.software_row
              :for={layer <- @layers}
              id={"software-" <> layer.id}
              icon={:server}
              title={layer.name}
            >
              <:line>{Enum.join([layer.for | List.wrap(layer.note || nil)], " · ")}</:line>
              <:trail>
                <span class={layer.version && "literal"}>{layer.version || "Not known"}</span>
              </:trail>
            </.software_row>
            <.software_row
              :for={a <- coding_agents(@m, @installs)}
              id={"coding-agent-#{a.name}"}
              icon={a.icon}
              title={a.title}
            >
              <:line :if={a.phase == :running}>{a.line || "Installing…"}</:line>
              <:line :if={a.phase == :failed}>{a.line || "The install did not finish."}</:line>
              <:line :if={a.phase == :done and a.line}>{a.line}</:line>
              <:line :for={line <- a.standing} :if={a.phase != :running}>{line}</:line>
              <:line :if={a.standing == [] and !a.phase}>{what_for(a.name)}</:line>
              <:trail :if={a.phase == :running}>Installing…</:trail>
              <:trail :if={a.phase != :running and a.have}>
                {if(a.have == :unread, do: "Installed, version not read", else: a.have)}
              </:trail>
              <:trail :if={a.phase != :running and !a.have}>
                <span :if={!@owner?}>Not installed</span>
                <.button
                  :if={@owner?}
                  phx-click="install"
                  phx-value-id={@m.machine.id}
                  phx-value-name={a.name}
                >
                  {if a.phase == :failed, do: "Try again", else: "Install"}
                </.button>
              </:trail>
            </.software_row>
            <.software_row id="software-node" icon={:package} title="Node">
              <:line>{what_for("node")}</:line>
              <:trail>{own_node(@m)}</:trail>
            </.software_row>
            <.row id="to-software" navigate={~p"/software"} chevron>
              Software on every machine
            </.row>
          </.rows>
          <.note :for={line <- missing_needs(@m.facts)} small class="px-mid pt-near">{line}</.note>
        </div>
        <.note :if={!@m.attached and !@words} class="px-mid">
          What it has is read again when it is attached.
        </.note>
      </.section>
      <LoopyardWeb.UpdateHistory.updates passes={@past_updates} />
    </.machine_page>
    """
  end

  def render(%{live_action: :connection} = assigns) do
    assigns = of_machine(assigns)

    ~H"""
    <.machine_page {frame(assigns)} title={title_of(:connection)}>
      <div id="machine-wire">
        {live_render(@socket, LoopyardWeb.MachineWireLive,
          id: "machine-wire-" <> @m.machine.id,
          session: %{"id" => @m.machine.id}
        )}
      </div>
    </.machine_page>
    """
  end

  def render(%{live_action: :settings} = assigns) do
    assigns = of_machine(assigns)

    ~H"""
    <.machine_page {frame(assigns)} title={title_of(:settings)}>
      <div class="max-w-2xl">
        <.section>
          <form
            :if={!@m.machine.local}
            id="rename-machine"
            phx-submit="rename"
            class="space-y-near px-mid"
          >
            <input type="hidden" name="machine" value={@m.machine.id} />
            <.field label="Name">
              <.input name="name" value={@m.machine.name} autocomplete="off" maxlength="80" />
            </.field>
            <div class="flex items-center gap-mid">
              <.button type="submit">Rename</.button>
              <span :if={@renamed} id="renamed" role="status" class={["text-meta", tone_class(:good)]}>
                Renamed.
              </span>
            </div>
          </form>
          <.start_at_login
            :if={@m.attached}
            id={@m.machine.id}
            words={at_login(@m.facts["login"], @m.machine.local)}
            owner?={@owner?}
            editing={@editing}
            class={!@m.machine.local && "pt-mid"}
          />
          <.stay_awake
            :if={awake_words(@m)}
            id={@m.machine.id}
            words={awake_words(@m)}
            owner?={@owner?}
            editing={@editing}
          />
        </.section>
        <.section id="machine-folders" label="Folders agents may use">
          <div class="space-y-near">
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

        <.section :if={@owner?} label="Its agents" gutter>
          <.note small>
            Too much on {@m.machine.name}? Agents can carry on on another machine: their folders
            are copied whole, and the ones here are left as they are.
          </.note>
          <.text_link
            id="machine-move-agents"
            navigate={~p"/moves?from=#{@m.machine.id}"}
            data-shell="sheet"
          >
            Move agents to another machine
          </.text_link>
        </.section>
        <.section
          :if={@owner? and !@m.machine.local}
          id="set-up-again"
          label="Set up again"
          gutter
        >
          <.note small>
            Set it up again from nothing, or moved it to new hardware? Run this command there. It
            asks to take this machine's place with a new key; once you allow it, a runner still
            using the old key is let go.
          </.note>
          <.button phx-click="rejoin" phx-value-id={@m.machine.id}>Show the command</.button>
          <.code
            :if={join_line(@address, @code)}
            copy
            id="join-line"
            text={join_line(@address, @code)}
          />
          <.note :if={@code && join_line(@address, @code)} small>
            It works once, for an hour.
          </.note>
          <Asking.cards entries={@cards} wrong={@wrong} />
          <.note :if={@code && no_line(@address)} small>
            {no_line(@address)}
          </.note>
        </.section>
        <.section :if={@m.attached} label="What it is">
          <div class="space-y-near">
            <.facts facts={[
              {"System", machine_kind(@m.facts)},
              {"Link", machine_link(@m)},
              {"Build", @m.facts["build"], :literal},
              {"Installed", installed(@m.facts)},
              {"Runner", @use.runner_kb && "#{memory(@use.runner_kb)}, Loopyard's own process"}
            ]} />
            <.note :if={screen_capture(@m.facts)} small class="px-mid">
              {screen_capture(@m.facts)}
            </.note>
          </div>
        </.section>
        <.section :if={@owner? and !@m.machine.local} gutter>
          <.button
            kind={:danger}
            phx-click="remove"
            phx-value-id={@m.machine.id}
            data-confirm={remove_question(@m.machine, @agents)}
          >
            Remove machine
          </.button>
        </.section>
      </div>
    </.machine_page>
    """
  end

  def render(%{live_action: :new} = assigns) do
    assigns = assign(assigns, demo: Loopyard.Demo.open?())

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
      <div :if={@owner? and @demo} class="px-mid">
        <.note id="demo-machines">
          This is a demo, with one made-up Mac. On your own Loopyard, you add another Mac of yours here.
        </.note>
      </div>
      <div :if={@owner? and !@demo} class="space-y-major px-mid">
        <.note>
          Another Mac that runs agents for {Flow.name()}, with its accounts. Nothing to sign in to
          there: it is in once you allow it.
        </.note>
        <Flow.steps id="join-steps">
          <Flow.step
            n={1}
            now={at_step(assigns)}
            title="Run this in Terminal on the Mac you are adding"
          >
            <.note :if={no_line(@address)}>{no_line(@address)}</.note>
            <div :if={join_line(@address, @code, @without)} class="space-y-mid">
              <.code id="join-line" text={join_line(@address, @code, @without)} />
              <div class="flex flex-wrap gap-near">
                <button
                  id="join-line-copy"
                  type="button"
                  phx-hook="Copy"
                  data-text={join_line(@address, @code, @without)}
                  class={button_class(:primary)}
                >
                  Copy
                </button>
                <button
                  :if={@app}
                  id="join-line-share"
                  type="button"
                  phx-hook="ShareLink"
                  data-text={join_line(@address, @code, @without)}
                  class={button_class(:plain)}
                >
                  Share
                </button>
              </div>
              <p>
                An iPhone or iPad with the same Apple Account as that Mac pastes there what Copy
                takes here; or send it with AirDrop or Messages.
              </p>
              <p :if={!@fetched} class={["text-meta", quiet_class()]}>
                It installs Loopyard there, then asks to join. It works once, for an hour.
              </p>
              <form id="join-without" phx-change="without" class="space-y-minor">
                <input type="hidden" name="without[]" value="" />
                <label
                  :for={
                    {name, label} <- [
                      {"shell", "Without a terminal"},
                      {"screen", "Without screen sharing"},
                      {"awake", "Without staying awake"}
                    ]
                  }
                  class={["flex min-h-11 items-center gap-near text-meta", quiet_class()]}
                >
                  <input
                    type="checkbox"
                    name="without[]"
                    value={name}
                    checked={name in @without}
                    id={"join-without-#{name}"}
                  />
                  {label}
                </label>
              </form>
              <p :if={@without != []} id="join-without-line" class={["text-meta", quiet_class()]}>
                That Mac refuses {without_words(@without)} through {Flow.name()} whatever is set here, until this command is run there again without it.
              </p>
              <p :if={@fetched} id="join-fetched" class={["text-meta", quiet_class()]}>
                Loopyard is downloading on that Mac now. It asks to join next.
              </p>
            </div>
          </Flow.step>
          <Flow.step n={2} now={at_step(assigns)} title={step_two(assigns)}>
            <p :if={at_step(assigns) < 2}>That Mac asks to join here by itself.</p>
            <p :if={at_step(assigns) == 2 and @turned_away} id="join-turned-away">
              Terminal on that Mac says so and stops asking. Nothing was added.
            </p>
            <Asking.cards :if={at_step(assigns) == 2} entries={cards(assigns)} wrong={@wrong} />
          </Flow.step>
        </Flow.steps>
        <.button :if={@turned_away} id="make-another" phx-click="another">
          Show a new command
        </.button>
        <div :if={joined(@machines, @joined)} id="joined" class="space-y-mid">
          <p>
            It runs agents for {Flow.name()} from now, in folders already on that Mac.
          </p>
          <div class="flex flex-wrap gap-near">
            <.link
              id="start-on-joined"
              navigate={~p"/agents/new?machine=#{@joined}"}
              data-shell="sheet"
              class={button_class(:primary)}
            >
              Start an agent on {joined(@machines, @joined).name}
            </.link>
            <.link
              id="open-joined"
              navigate={~p"/machines/#{@joined}"}
              data-shell="push"
              class={button_class(:plain)}
            >
              Open {joined(@machines, @joined).name}
            </.link>
            <.button id="make-another" phx-click="another">Add another</.button>
          </div>
        </div>
      </div>
    </.shell>
    """
  end

  # The software Loopyard keeps on every machine: which of each layer every
  # machine runs, then the tools installed on them all, on the one page where
  # they are updated everywhere. A place of its own.
  def render(%{live_action: :software} = assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:software}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title="Software"
      tabs
    >
      <div
        id="machines-update"
        class="flex flex-wrap items-center justify-between gap-x-major gap-y-mid px-mid pb-major"
      >
        <div>
          <p id="machines-pass-line" class={["text-body", tone_class(@pass_words.tone || :plain)]}>
            {@pass_words.line}
          </p>
          <.note small quiet>{checked_words(@checking, @harnesses)}</.note>
        </div>
        <div :if={@owner?} class="flex flex-wrap items-center gap-near">
          <.button
            :if={LoopyardWeb.UpdateLine.stop_now?(@updates)}
            id="update-stop-now"
            phx-click="stop_now"
            data-confirm="Stop now? Agents still finishing their turns are interrupted and asked to note where they are. They carry on after."
          >
            Stop now
          </.button>
          <.button id="check-harnesses" phx-click="check_harnesses" disabled={@checking}>
            {if @checking, do: "Checking…", else: "Check for updates"}
          </.button>
          <.button
            :if={LoopyardWeb.UpdateLine.update_all?(@updates)}
            id="update-all"
            kind={:primary}
            phx-click="update_all"
            data-confirm={LoopyardWeb.UpdateLine.update_all_words(@updates, @machines)}
          >
            Update all machines
          </.button>
        </div>
      </div>

      <.listing id="software-machines" lead="Machine" cols={["Kernel", "Link", "Runner"]}>
        <.machine_software
          :for={m <- @machines}
          m={m}
          layers={LoopyardWeb.Layers.of(m, @kernels[m.machine.id], @bundle, Flow.name())}
          tools={tools_line(m)}
          words={update_words(m, @updates, @kernels, @bundle)}
        />
      </.listing>
      <.note id="software-layers-note" class="px-mid pb-major pt-mid" small quiet>
        The kernel starts the other two, and goes back when a new one does not work. The link reaches {Flow.name()}. The runner runs the agents.
      </.note>

      <.listing
        id="coding-agent-versions"
        lead="Installed on each"
        cols={["Version", "Machines"]}
        acts={@owner? && "6rem"}
        class="pt-major"
      >
        <.listing_row :for={h <- @harnesses} id={"harness-" <> h.piece} wrap>
          <:mark><.software_mark icon={h.icon} /></:mark>
          <:title>{h.title}</:title>
          <:sub>{h.line}</:sub>
          <:aside :if={h.short}>
            <span data-short class={h.trouble? && tone_class(:warn)}>{h.short}</span>
          </:aside>
          <:cell label="Version">
            <span class="tabular-nums">{h.version || "None yet"}</span>
          </:cell>
          <:cell label="Machines" blank={h.of == 0}>
            <span :if={h.of > 0} class="tabular-nums">{h.on} of {h.of}</span>
          </:cell>
          <:act :if={@owner? and h.kind? and (h.pin || h.version)}>
            <.button :if={h.pin} phx-click="unpin" phx-value-name={h.piece}>Unpin</.button>
            <.button
              :if={!h.pin}
              phx-click="pin"
              phx-value-name={h.piece}
              phx-value-version={h.version}
              data-confirm={"Keep every machine on #{h.title} #{h.version}? Newer versions wait until you unpin it."}
            >
              Pin
            </.button>
          </:act>
        </.listing_row>
      </.listing>
      <.note :if={!@owner?} id="machines-owner-only" class="px-mid pt-major" small quiet>
        {owner_only()}
      </.note>
    </.shell>
    """
  end

  def render(%{live_action: :asking} = assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:machines}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      narrow
      title="Asking to join"
      back={~p"/machines"}
      back_label="Machines"
    >
      <div id="machines-asking" class="space-y-major px-mid">
        <p :if={@asking != [] and @owner?} id="asking-lead">
          Allow a machine only if you ran the command on it. Allowed, it runs agents for {Flow.name()} with its accounts.
        </p>
        <p :if={@asking != [] and !@owner?} id="asking-lead">
          {owner_only()}
        </p>
        <Asking.cards entries={@asking} wrong={@wrong} allow={@owner?} />
        <div :if={@asking == [] and joined(@machines, @joined)} id="joined" class="space-y-mid">
          <Flow.head title={"#{joined(@machines, @joined).name} joined"}>
            <p>
              It runs agents for {Flow.name()} from now, in folders already on that Mac.
            </p>
          </Flow.head>
          <div class="flex flex-wrap gap-near">
            <.link
              id="start-on-joined"
              navigate={~p"/agents/new?machine=#{@joined}"}
              data-shell="sheet"
              class={button_class(:primary)}
            >
              Start an agent on {joined(@machines, @joined).name}
            </.link>
            <.link
              id="open-joined"
              navigate={~p"/machines/#{@joined}"}
              data-shell="push"
              class={button_class(:plain)}
            >
              Open {joined(@machines, @joined).name}
            </.link>
          </div>
        </div>
        <div :if={@asking == [] and !joined(@machines, @joined)} id="asking-none">
          <Flow.head title="No machine is asking">
            <p>
              A Mac asks here once the command from Add a machine has installed Loopyard on it, and for an hour after. If one was waiting, it was answered or its request ran out: open Add a machine for a new command.
            </p>
          </Flow.head>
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
      add={if @owner?, do: ~p"/machines/new"}
      add_label="Add a machine"
    >
      <.section :if={@asking != []} id="machines-asking" label="Asking to join" gutter>
        <div class="max-w-md pb-major">
          <Asking.cards entries={@asking} wrong={@wrong} allow={@owner?} />
        </div>
      </.section>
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
          software={update_words(m, @updates, @kernels, @bundle)}
        />
      </.listing>
      <%!-- What Loopyard keeps on them all, on the one page where it is
      updated everywhere. --%>
      <.section id="machines-software">
        <.rows>
          <.row id="to-software" navigate={~p"/software"} chevron>
            <:icon><.line_icon name={:package} class={["size-5", quiet_class()]} /></:icon>
            Software
            <span
              id="machines-pass-line"
              class={["block whitespace-normal text-meta", tone_class(@pass_words.tone)]}
            >
              {@pass_words.line}
            </span>
          </.row>
        </.rows>
      </.section>
      <LoopyardWeb.DeployLine.deploy_line
        id="machines-deploy-line"
        last={@deploy}
        class="px-mid pt-near"
      />
      <.note :if={!@owner?} id="machines-owner-only" class="px-mid pt-major" small quiet>
        {owner_only()}
      </.note>
    </.shell>
    """
  end

  attr :m, :map, required: true
  attr :layers, :list, required: true, doc: "`LoopyardWeb.Layers.of/4`"
  attr :tools, :string, default: nil
  attr :words, :map, default: nil, doc: "`LoopyardWeb.UpdateLine.words/5`, or nil"

  # A machine in the list of what they run: how it stands and the tools it
  # has under its name, then which one of each layer.
  defp machine_software(assigns) do
    ~H"""
    <.listing_row id={"software-machine-" <> @m.machine.id} wrap big_mark>
      <:mark>
        <LoopyardWeb.UI.Home.machine_chip
          chip={LoopyardWeb.UI.Home.machine_chip_of(@m)}
          size={:small}
        />
      </:mark>
      <:title>
        <.listing_link navigate={~p"/machines/#{@m.machine.id}"}>{@m.machine.name}</.listing_link>
      </:title>
      <:sub>
        <.listing_link navigate={~p"/machines/#{@m.machine.id}/software"}>
          <LoopyardWeb.UpdateLine.line :if={@words} words={@words} />
          <span :if={!@words}>Offline</span>
        </.listing_link>
      </:sub>
      <:aside :if={@tools}>{@tools}</:aside>
      <:cell :for={layer <- @layers} label={layer.name} blank={!layer.version}>
        <span :if={layer.version} class="literal">{layer.version}</span>
        <span :if={!layer.version} class={faint_class()} aria-label="Not known">–</span>
        <.listing_note :if={layer.note}>{layer.note}</.listing_note>
      </:cell>
    </.listing_row>
    """
  end

  # The tools a machine has, each with its version.
  defp tools_line(%{attached: true} = m) do
    tools =
      for a <- coding_agents(m, %{}), is_binary(a.have), do: "#{a.title} #{a.have}"

    node = with [newest | _] <- get_in(m.facts, ["acp", "node"]), do: ["Node #{newest}"]
    said = tools ++ if(is_list(node), do: node, else: [])
    if said != [], do: Enum.join(said, " · ")
  end

  defp tools_line(_m), do: nil

  attr :icon, :any, required: true

  defp software_mark(assigns) do
    ~H"""
    <.line_icon :if={is_atom(@icon)} name={@icon} class={["size-7", quiet_class()]} weight="1.5" />
    <LoopyardWeb.UI.Home.provider_mark :if={is_tuple(@icon)} icon={elem(@icon, 1)} />
    """
  end

  attr :id, :string, required: true
  attr :icon, :any, required: true, doc: "a line icon's name, or a provider's own mark"
  attr :title, :string, required: true
  slot :line, doc: "a quiet line under its name"
  slot :trail, doc: "its version, and what can be done about it"

  # A piece of the software Loopyard keeps on a machine: its sign, what it
  # is for, and its version, on a machine's page.
  defp software_row(assigns) do
    ~H"""
    <.row id={@id}>
      <:icon>
        <.line_icon :if={is_atom(@icon)} name={@icon} class={["size-5", quiet_class()]} />
        <LoopyardWeb.UI.Home.provider_mark :if={is_map(@icon)} icon={@icon} />
      </:icon>
      {@title}
      <span :for={line <- @line} class={["block whitespace-normal text-meta", quiet_class()]}>
        {render_slot(line)}
      </span>
      <:trail>
        <span class={["flex items-center gap-minor tabular-nums", quiet_class()]}>
          <span :for={trail <- @trail}>{render_slot(trail)}</span>
        </span>
      </:trail>
    </.row>
    """
  end

  # Step two's name: what is happening there now.
  defp step_two(assigns) do
    cond do
      machine = joined(assigns.machines, assigns.joined) -> "#{machine.name} joined"
      assigns.turned_away -> "Not allowed"
      true -> "Allow it here"
    end
  end

  attr :id, :string, required: true, doc: "the machine's"

  # A word on the machine's row while its link is unsteady; nothing while it is well.
  defp wire_word(assigns) do
    assigns = assign(assigns, word: Loopyard.WireWatch.word(assigns.id))

    ~H"""
    <span :if={@word} id={"machine-wire-word-" <> @id} class={tone_class(:warn)}>{" · " <> @word}</span>
    """
  end

  # "2 ready", and "1 with 2 sub-agents" where the state is a count itself.
  defp counted_state(n, <<d, _::binary>> = word) when d in ?0..?9, do: "#{n} with #{word}"
  defp counted_state(n, word), do: "#{n} #{word}"

  attr :m, :map, required: true, doc: "a machine, as `Loopyard.Fleet.snapshot/0` gives it"
  attr :use, :map, required: true, doc: "`Loopyard.Fleet.machine/2`"
  attr :ports, :integer, required: true, doc: "how many ports its agents have open"
  attr :software, :map, default: nil, doc: "`LoopyardWeb.UpdateLine.words/5`, or nil"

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
      |> Enum.map_join(" · ", fn {word, n} -> counted_state(n, String.downcase(word)) end)

    assigns = assign(assigns, states: states, n: length(assigns.use.agents))

    ~H"""
    <.listing_row id={"machine-" <> @m.machine.id} wrap big_mark>
      <:mark>
        <LoopyardWeb.UI.Home.machine_chip
          chip={LoopyardWeb.UI.Home.machine_chip_of(@m)}
          size={:small}
        />
      </:mark>
      <:title>
        <.listing_link navigate={~p"/machines/#{@m.machine.id}"}>
          {@m.machine.name}
        </.listing_link>
      </:title>
      <:sub>
        <.needs_remote :if={!@m.attached and !@m.outdated} m={@m} /><span
          :if={@m.attached or @m.outdated or @m.refused != :needs_remote_access}
          class={!@m.attached && !@m.switching && tone_class(:bad)}
        >{cond do
          @m.attached -> "Attached"
          @m.switching -> "Updating"
          @m.outdated -> "Needs updating"
          true -> "Offline"
        end}</span>{[
          @m.machine.local && "this machine",
          machine_link(@m)
        ]
        |> Enum.filter(& &1)
        |> Enum.map_join(&(" · " <> &1))}<.wire_word
          :if={@m.attached}
          id={@m.machine.id}
        /><%!-- What kind of Mac it is matters least
        here (its page says it): left out on a phone, where the line has room
        for the state and the way only; beside the columns of a wide window
        the line may take two. --%><span
          :if={@m.attached && machine_made(@m.facts) != ""}
          class="max-md:hidden"
        >{" · " <> machine_made(@m.facts)}</span>
      </:sub>
      <:aside :if={@software}>
        <span id={"machine-software-" <> @m.machine.id}>
          <.listing_link navigate={~p"/machines/#{@m.machine.id}/software"}>
            <LoopyardWeb.UpdateLine.line words={@software} />
          </.listing_link>
        </span>
      </:aside>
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
          tone={exceptional(@use.strain.cpu)}
          label="Load"
        >
          {load_average(@use.load)}{@use.cores && " on #{@use.cores} cores"}
        </.listing_meter>
      </:cell>
      <:cell label="Memory" blank={!((@m.attached and @use.total_kb) && @use.used_kb)}>
        <.listing_meter
          :if={(@m.attached and @use.total_kb) && @use.used_kb}
          used={@use.used_kb / @use.total_kb}
          tone={exceptional(@use.strain.mem)}
          label="Memory"
        >
          {memory(@use.used_kb)} of {memory(@use.total_kb)}
        </.listing_meter>
      </:cell>
      <:cell label="Disk" blank={!(@m.attached and @use.disk)}>
        <.listing_meter
          :if={@m.attached and @use.disk}
          used={@use.disk}
          tone={exceptional(@use.strain.disk)}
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
