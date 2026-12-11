defmodule LoopyardWeb.AgentsLive do
  @moduledoc "The agents, under the groups the owner gave them, and the form that makes one."
  use LoopyardWeb, :live_view

  alias Loopyard.{Accounts, Agents, Fleet, Folders, Machines}

  # The models offered when no agent on the account has yet asked Claude for
  # its own list. Named with their versions, which is what they are today:
  # once any agent on the account is up, Claude's list replaces this.
  @models [
    %{value: "opus", title: "Opus 5.5", line: "Best for everyday, complex tasks"},
    %{value: "sonnet", title: "Sonnet 5.5", line: "Efficient for routine tasks"},
    %{
      value: "claude-fable-5-2[1m]",
      title: "Fable 5.2",
      line: "Most capable, for the hardest and longest tasks"
    },
    %{value: "haiku", title: "Haiku 5.5", line: "Fastest for quick answers"}
  ]

  @doc "The models offered before Claude has listed its own."
  def models, do: @models

  defp remote_up?(status), do: status[:up] == true

  defp remote_line(status) do
    case status do
      %{up: true} -> "On"
      %{error: error} when is_binary(error) -> "Not connected"
      %{} -> "Connecting"
      _ -> "Off"
    end
  end

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Agents.subscribe()
      Accounts.subscribe()
      Machines.subscribe()
      Loopyard.Ports.subscribe()
      LoopyardWeb.Presence.subscribe()
      Loopyard.Remote.subscribe()
    end

    {:ok,
     socket
     |> assign(remote: Loopyard.Remote.status())
     |> assign(
       page_title: if(socket.assigns.live_action == :new, do: "New agent", else: "Home"),
       people: LoopyardWeb.Presence.people()
     )
     |> load()}
  end

  # What has been chosen so far stays while the folder is being browsed for:
  # the screens of the form are one page at different addresses.
  @impl true
  def handle_params(params, _uri, socket) do
    form =
      socket.assigns[:form] ||
        %{
          "folder" => "",
          "machine_id" => default_machine(socket.assigns.machines),
          "account_id" => first_id(socket.assigns.accounts),
          "model" => ""
        }

    form =
      if is_binary(params["folder"]), do: Map.put(form, "folder", params["folder"]), else: form

    # The plus beside a group's heading makes the agent in that group.
    form = if is_binary(params["group"]), do: Map.put(form, "group", params["group"]), else: form

    {:noreply, socket |> assign(error: nil) |> choose(form)}
  end

  # The model a new agent starts on: Opus, since the work is mostly code and
  # that is what it is for; else the one the account marks, else the first.
  defp first_choice(models) do
    Enum.find(models, &opus?/1) || Enum.find(models, hd(models), & &1[:note])
  end

  defp opus?(model),
    do: String.contains?(String.downcase("#{model.value} #{model[:title]}"), "opus")

  # What has been chosen, and what follows from it: the models the account
  # offers (one is always chosen, so nothing is left to a default nobody can
  # see) and the folder being looked at.
  defp choose(socket, form) do
    models = models_for(form["account_id"], socket.assigns)
    values = Enum.map(models, & &1.value)

    form =
      if form["model"] in values,
        do: form,
        else: Map.put(form, "model", first_choice(models).value)

    roots = roots(form["machine_id"])

    form =
      if String.trim(form["folder"] || "") == "" and local?(form, socket.assigns.machines),
        do: Map.put(form, "folder", Folders.tilde(hd(roots || [home()])) <> "/"),
        else: form

    assign(socket,
      form: form,
      models: models,
      roots: roots,
      place: place(form, roots, socket.assigns.machines)
    )
  end

  defp home, do: System.user_home() || "/"

  # The folders the machine's runner said agents may use; nil when it has not said.
  defp roots(machine_id), do: machine_id && Machines.roots(machine_id)

  defp local?(%{"machine_id" => id}, machines),
    do: Enum.any?(machines, &(&1.machine.id == id and &1.machine.local))

  # Claude's own list, from an agent on the account whose process is up:
  # each model once, by its name and version.
  defp models_for(account_id, assigns) do
    listed =
      Enum.find_value(assigns.agents, [], fn agent ->
        up? = assigns.statuses[agent.id][:phase] in [:ready, :working]

        with true <- up? and agent.account_id == account_id,
             [_ | _] = models <- Agents.view(agent.id).models do
          models
        else
          _ -> nil
        end
      end)

    options =
      for model <- listed, model.value != "default", is_binary(model[:description]) do
        {title, line} =
          case String.split(model.description, " · ", parts: 2) do
            [title, line] -> {title, line}
            [title] -> {title, nil}
          end

        %{
          value: model.value,
          title: title,
          line: line
        }
      end

    if options == [], do: @models, else: options
  end

  # Where the folder box has got to. A path is followed a folder at a time:
  # the folder it names (or, part-way through a name, the one it is in) and
  # the folders inside that match. Anything else is looked for by name.
  defp place(form, roots, machines) do
    typed = String.trim(form["folder"] || "")

    cond do
      not local?(form, machines) ->
        %{mode: :far}

      String.starts_with?(typed, ["~", "/"]) ->
        full = typed |> Loopyard.Claude.expand(home()) |> Path.expand()

        {dir, rest} =
          if File.dir?(full) or String.ends_with?(typed, "/"),
            do: {full, ""},
            else: {Path.dirname(full), Path.basename(full)}

        kids =
          dir
          |> Folders.inside(roots)
          |> Enum.filter(&String.contains?(String.downcase(&1), String.downcase(rest)))

        %{
          mode: :path,
          dir: dir,
          rest: rest,
          kids: kids,
          full: full,
          there: File.dir?(full),
          allowed: allowed?(full, roots)
        }

      true ->
        %{mode: :search, found: typed |> Folders.search(home(), roots) |> Enum.take(8)}
    end
  end

  defp machine_name(form, machines) do
    case Enum.find(machines, &(&1.machine.id == form["machine_id"])) do
      %{machine: %{name: name}} -> name
      _ -> "that machine"
    end
  end

  defp allowed?(_path, nil), do: true

  defp allowed?(path, roots),
    do:
      Enum.any?(
        roots,
        &(path == &1 or String.starts_with?(path, String.trim_trailing(&1, "/") <> "/"))
      )

  defp load(socket) do
    agents = Agents.list()

    assign(socket,
      agents: agents,
      statuses: Map.new(agents, &{&1.id, Agents.status(&1)}),
      accounts: Accounts.list(),
      machines: Machines.list(),
      groups: Agents.groups(),
      one_device?:
        match?(%{id: _}, socket.assigns[:person]) and
          length(Loopyard.People.devices(socket.assigns.person.id)) == 1,
      # Home is the fleet at a glance; a new agent's form has no use for it.
      fleet: socket.assigns.live_action != :new && Fleet.snapshot()
    )
  end

  defp first_id([first | _]), do: first.id
  defp first_id([]), do: nil

  # This machine when it has a runner, otherwise the first there is.
  defp default_machine(machines) do
    case Enum.find(machines, & &1.machine.local) || List.first(machines) do
      %{machine: machine} -> machine.id
      nil -> nil
    end
  end

  @impl true
  def handle_event("change", %{"agent" => form}, socket) do
    {:noreply, choose(socket, Map.merge(socket.assigns.form, form))}
  end

  # A folder picked from the list. What is inside it is shown next, so a
  # second pick goes a level down.
  def handle_event("folder", %{"path" => path}, socket) do
    folder = String.trim_trailing(Folders.tilde(path), "/") <> "/"
    # The box is told directly: a box being typed in keeps its own text
    # through an update, and a phone leaves it in focus when a row is tapped.
    {:noreply,
     socket
     |> choose(Map.put(socket.assigns.form, "folder", folder))
     |> push_event("folder", %{path: folder})}
  end

  def handle_event("create", %{"agent" => form}, socket) do
    form = Map.merge(socket.assigns.form, form)

    case Agents.create(Map.update(form, "folder", nil, &String.trim_trailing(&1 || "", "/"))) do
      {:ok, agent} -> {:noreply, push_navigate(socket, to: ~p"/agents/#{agent.id}")}
      {:error, text} -> {:noreply, socket |> assign(error: text) |> choose(form)}
    end
  end

  @impl true
  def handle_info({:agent_status, id, status}, socket) do
    socket = update(socket, :statuses, &Map.put(&1, id, status))
    # The figures follow, once for changes that arrive close together.
    unless socket.assigns[:due], do: Process.send_after(self(), :look, 250)
    {:noreply, assign(socket, due: true)}
  end

  def handle_info(:look, socket),
    do: {:noreply, assign(socket, due: false, fleet: socket.assigns.fleet && Fleet.snapshot())}

  def handle_info(%{event: "presence_diff"}, socket),
    do: {:noreply, assign(socket, people: LoopyardWeb.Presence.people())}

  def handle_info(:remote, socket),
    do: {:noreply, assign(socket, remote: Loopyard.Remote.status())}

  def handle_info(_changed, socket) do
    socket = load(socket)
    {:noreply, if(socket.assigns[:form], do: choose(socket, socket.assigns.form), else: socket)}
  end

  defp looking_at(ids, agents),
    do: agents |> Enum.filter(&(&1.id in ids)) |> Enum.map_join(", ", & &1.name)

  # Agents going on now, with how: needing a person first, then working.
  defp now(agents, statuses) do
    agents
    |> Enum.map(&{&1, lit(statuses[&1.id])})
    |> Enum.filter(fn {_, lit} -> lit end)
    |> Enum.sort_by(fn {agent, lit} -> {lit != :ask, agent.name} end)
  end

  defp resting(agents, statuses), do: Enum.reject(agents, &lit(statuses[&1.id]))

  defp lit(nil), do: nil

  defp lit(status) do
    case elem(status_words(status), 1) do
      :ask -> :ask
      :live -> :live
      _ -> nil
    end
  end

  defp account_name(accounts, id),
    do: Enum.find_value(accounts, "no account", &(&1.id == id && &1.name))

  # The folder above, when agents may work there.
  defp up(dir, roots) do
    above = Path.dirname(dir)
    if above != dir and allowed?(above, roots), do: above
  end

  defp machine_options(machines) do
    for m <- machines do
      %{
        value: m.machine.id,
        title: m.machine.name,
        note: if(m.attached, do: "Attached", else: "Offline"),
        line:
          case Machines.roots(m.machine.id) do
            [_ | _] = roots -> "Agents work in " <> Enum.map_join(roots, ", ", &Folders.tilde/1)
            _ -> if(m.machine.local, do: "The machine Loopyard runs on", else: "Another machine")
          end
      }
    end
  end

  defp account_options(accounts),
    do:
      for(
        account <- accounts,
        do: %{value: account.id, title: account.name, line: plan_left(account)}
      )

  # What is left on an account's plan, for choosing between them: the week
  # if Claude has said, else its fullest window. One that has not run a turn
  # has nothing to report yet, and says so.
  defp plan_left(account) do
    windows = Accounts.windows(account)

    case Enum.find(windows, &(&1.name == "seven_day")) || List.first(windows) do
      %{name: name, used: used, resets_at: resets} ->
        left = "#{max(round((1 - used) * 100), 0)}% of #{window_name(name)} left"
        if at = until(resets), do: "#{left}, resets #{at}", else: left

      nil ->
        "Claude subscription. What is left shows after its first turn."
    end
  end

  attr :form, :map, required: true
  attr :place, :map, required: true
  attr :roots, :any, required: true
  attr :machine, :string, required: true

  # One box and one list. The box is the path, and the only place it is
  # written; the list is the folders inside it, with the way back up first.
  # Picking one puts it in the box. Arrow keys move between the two (the
  # Picker hook).
  defp folder_step(assigns) do
    ~H"""
    <div id="folder-picker" phx-hook="Picker">
      <span class="relative block">
        <span class="pointer-events-none absolute inset-y-0 left-3 flex items-center">
          <.folder_icon />
        </span>
        <.input
          name="agent[folder]"
          value={@form["folder"]}
          aria-label="Folder"
          literal
          class="pl-10"
          placeholder="A path, or a few letters of a folder's name"
          autocomplete="off"
          autocapitalize="off"
          spellcheck="false"
          phx-debounce="80"
        />
      </span>
      <p
        :if={@place.mode != :far}
        class={["hidden pt-2 text-meta [@media(pointer:fine)]:block", quiet_class()]}
      >
        A folder on {@machine}. Type a few letters of its name: <kbd class="literal">Tab</kbd>
        takes the first match, <kbd class="literal">↓</kbd>
        moves through the list, <kbd class="literal">Esc</kbd>
        closes it.
      </p>
      <p :if={@place.mode == :far} class={["pt-2 text-meta", quiet_class()]}>
        Folders on another machine cannot be looked through from here. Type the path.
      </p>
      <%!-- The folders that match, under the box while it is being typed
      in: with a mouse it is a list that drops down over the page and goes
      away again (app.css); on a touch screen it stays in the page. --%>
      <div :if={@place.mode != :far} id="found-pop" class="mt-2">
        <p id="found-where" class={["px-3 pb-1 pt-2 text-meta", quiet_class()]}>
          Folders on {@machine}
        </p>
        <.rows :if={@place.mode == :path} id="found" class="max-h-72 overflow-y-auto">
          <.row :if={up = up(@place.dir, @roots)} phx-click="folder" phx-value-path={up} tone={:quiet}>
            <:icon><.folder_icon /></:icon>
            <span class="literal">..</span>
          </.row>
          <.row
            :for={name <- @place.kids}
            phx-click="folder"
            phx-value-path={Path.join(@place.dir, name)}
            chevron
          >
            <:icon><.folder_icon /></:icon>
            {name}
          </.row>
          <.row :if={@place.kids == []} tone={:quiet}>
            {if @place.rest == "", do: "No folders in here.", else: "Nothing in here is called that."}
          </.row>
        </.rows>
        <.rows :if={@place.mode == :search} id="found">
          <.row :for={path <- @place.found} phx-click="folder" phx-value-path={path} chevron>
            <:icon><.folder_icon /></:icon>
            <span class="literal">{Path.basename(path)}</span><span class={[
              "literal pl-3 text-meta",
              quiet_class()
            ]}>{Path.dirname(path)}</span>
          </.row>
          <.row :if={@place.found == []} tone={:quiet}>No folder with that in its name.</.row>
        </.rows>
      </div>
      <p
        :if={@place.mode == :path and not (@place.allowed and @place.there)}
        id="folder-note"
        class="pt-3 text-meta"
      >
        <span :if={@place.allowed} class={quiet_class()}>
          Not there yet. It is made when the agent is.
        </span>
        <span :if={not @place.allowed} class={tone_class(:bad)}>
          This machine's agents may only work in {Enum.map_join(@roots, ", ", &Folders.tilde/1)}.
        </span>
      </p>
    </div>
    """
  end

  @impl true
  def render(%{live_action: :new} = assigns) do
    ~H"""
    <.shell
      active={:agents}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
      narrow
      centered={@agents == []}
      present="sheet"
      title={if @form["group"] in [nil, ""], do: "New agent", else: "New agent in " <> @form["group"]}
    >
      <LoopyardWeb.JoinHTML.setup show={@agents == [] and @accounts != []} at={4}>
        <p :if={@accounts == []} class="mb-6 px-3 text-body">
          An agent runs on a Claude account.
          <.text_link navigate={~p"/accounts"}>Add an account</.text_link>
          first.
        </p>
        <form
          :if={@accounts != []}
          id="new-agent"
          phx-change="change"
          phx-submit="create"
          class="space-y-10"
        >
          <.alert :if={@error}>{@error}</.alert>
          <.step n={1} label="Machine" hint="Where Claude runs.">
            <.pick
              label="Machine"
              name="agent[machine_id]"
              value={@form["machine_id"]}
              options={machine_options(@machines)}
            />
          </.step>
          <.step n={2} label="Folder" hint="Where on that machine Claude works.">
            <.folder_step
              form={@form}
              place={@place}
              roots={@roots}
              machine={machine_name(@form, @machines)}
            />
          </.step>
          <.step n={3} label="Claude account" hint="The subscription this agent uses.">
            <.pick
              label="Account"
              name="agent[account_id]"
              value={@form["account_id"]}
              options={account_options(@accounts)}
            />
            <%!-- Not while setting up: the one account there is was just made. --%>
            <.text_link
              :if={@agents != []}
              navigate={~p"/accounts"}
              class="mt-3 inline-flex min-h-11 items-center px-3 md:min-h-9"
            >
              Use a different account
            </.text_link>
          </.step>
          <.step n={4} label="Model" hint="Which Claude does the work. It can be changed later.">
            <.pick label="Model" name="agent[model]" value={@form["model"]} options={@models} />
          </.step>
          <.actions>
            <.button type="submit" kind={:primary}>Create agent</.button>
            <.link navigate={~p"/"} data-shell="dismiss" class={button_class(:quiet)}>
              Cancel
            </.link>
          </.actions>
        </form>
      </LoopyardWeb.JoinHTML.setup>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <.shell
      active={:agents}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
      title="Home"
      home
      tabs
      add={if @accounts == [], do: ~p"/accounts/new", else: ~p"/agents/new"}
      add_label={if @accounts == [], do: "Add an account", else: "New agent"}
    >
      <:action>
        <%!-- A phone has it as the plus in its bar, and the app in its
        toolbar (`in-toolbar` hides this one there). --%>
        <.link
          navigate={if @accounts == [], do: ~p"/accounts/new", else: ~p"/agents/new"}
          data-shell="sheet"
          class={[button_class(:primary), "in-toolbar max-md:hidden"]}
        >
          {if @accounts == [], do: "Add an account", else: "New agent"}
        </.link>
      </:action>
      <%!-- Nothing here yet: what Loopyard is for, and the one next step. --%>
      <.empty :if={@accounts == []} id="home-empty" title="Start with a Claude account">
        Loopyard runs Claude Code agents on this machine and lets you follow and steer them
        from your phone or any browser. Agents run on your own Claude subscription, so the
        first step is to add it.
        <:action>
          <.link navigate={~p"/accounts/new"} data-shell="sheet" class={button_class(:primary)}>
            Add an account
          </.link>
        </:action>
      </.empty>
      <.empty :if={@accounts != [] and @agents == []} id="home-empty" title="No agents yet">
        An agent is one conversation with Claude Code, working in a folder on this machine.
        Give it something to do, then put the phone down: it keeps going, and asks here when
        it needs you.
        <:action>
          <.link navigate={~p"/agents/new"} data-shell="sheet" class={button_class(:primary)}>
            New agent
          </.link>
        </:action>
      </.empty>
      <%!-- Someone with one device has not been shown how to get a second:
      said here, where they land, until they have. --%>
      <div
        :if={@one_device?}
        id="home-phone"
        class={["mx-3 mt-3 flex flex-wrap items-center gap-x-6 gap-y-3 rounded-xl p-4", inset_class()]}
      >
        <div class="min-w-0 flex-1 basis-64">
          <p class="text-body font-semibold">Use Loopyard on your other devices</p>
          <p class={["pt-1 text-meta", quiet_class()]}>
            A phone, a tablet or another computer signs in as you in about a minute. No password, and you can sign it out later.
          </p>
        </div>
        <.link navigate={~p"/people/devices/new"} class={button_class(:primary)}>
          Add a device
        </.link>
      </div>
      <%!-- The control plane at a glance: what the agents are doing and what
      they cost, then the agents, then what they run on. --%>
      <.fleet_hero :if={@agents != [] and @fleet} id="home-figures" fleet={@fleet} />
      <.fleet_advice :if={@agents != [] and @fleet} id="home-advice" fleet={@fleet} />
      <%!-- What is going on now leads, as tiles, tinted: whoever needs a
      person, then whoever works. --%>
      <.section :if={now(@agents, @statuses) != []} id="home-now" label="Now">
        <.tiles>
          <.agent_tile
            :for={{agent, lit} <- now(@agents, @statuses)}
            id={"now-" <> agent.id}
            to={~p"/agents/#{agent.id}"}
            name={agent.name}
            status={@statuses[agent.id]}
            folder={short_folder(agent.folder)}
            account={account_name(@accounts, agent.account_id)}
            lit={lit}
          />
        </.tiles>
      </.section>
      <%!-- The rest, at rest: light rows under their groups. --%>
      <.section
        :for={{group, agents} <- by_group(resting(@agents, @statuses))}
        id={"group-" <> if(group == "", do: "none", else: group)}
        label={if group != "", do: group, else: "Agents"}
      >
        <ul class="grid gap-x-3 gap-y-px md:grid-cols-2 xl:grid-cols-3">
          <.agent_line
            :for={agent <- agents}
            id={"agent-" <> agent.id}
            to={~p"/agents/#{agent.id}"}
            name={agent.name}
            status={@statuses[agent.id]}
            folder={short_folder(agent.folder)}
          />
        </ul>
      </.section>
      <.section :if={@fleet && @fleet.accounts != []} id="home-accounts" label="Accounts">
        <.tiles>
          <.account_tile
            :for={row <- @fleet.accounts}
            id={"home-account-" <> row.account.id}
            row={row}
            agents={@fleet.agents}
          />
        </.tiles>
      </.section>
      <.section :if={@fleet && @fleet.machines != []} id="home-machines" label="Machines">
        <.tiles>
          <.machine_tile
            :for={m <- @fleet.machines}
            id={"home-machine-" <> m.machine.id}
            m={m}
            fleet={@fleet}
          />
        </.tiles>
      </.section>
      <%!-- Using this Loopyard from other devices, at home and away: the
      two pages for it, and whether remote access is on. --%>
      <.section :if={@live_action == :index} id="home-remote" label="Your devices">
        <.rows>
          <%!-- Offered above, larger, to someone with one device. --%>
          <.row :if={!@one_device?} href={~p"/people/devices/new"} id="home-add-device">
            Add a device
            <:trail>
              <span class={["text-meta", quiet_class()]}>Phone, tablet or computer</span>
            </:trail>
          </.row>
          <.row href="/app/here" id="home-open-app" class="browser-only">
            Launch the app
            <:trail>
              <span class={["text-meta", quiet_class()]}>Mac, iPhone and iPad</span>
            </:trail>
          </.row>
          <.row href={~p"/remote"}>
            Remote access
            <:trail>
              <span class={[
                "text-meta",
                if(remote_up?(@remote), do: tone_class(:good), else: quiet_class())
              ]}>
                {remote_line(@remote)}
              </span>
            </:trail>
          </.row>
        </.rows>
      </.section>
      <%!-- Home has no column of agents, where this otherwise lives. --%>
      <.section
        :if={
          Enum.any?(@people, fn {name, _} -> not LoopyardWeb.Presence.same?(name, assigns[:me]) end)
        }
        id="people-here"
        label="People here"
      >
        <.rows>
          <.row
            :for={{name, ids} <- @people}
            href={if LoopyardWeb.Presence.same?(name, assigns[:me]), do: "/hello"}
          >
            <:icon><.lamp tone={:good} /></:icon>
            {name}
            <:trail>
              <span class={["text-meta", quiet_class()]}>
                {if LoopyardWeb.Presence.same?(name, assigns[:me]),
                  do: "you",
                  else: looking_at(ids, @agents)}
              </span>
            </:trail>
          </.row>
        </.rows>
      </.section>
    </.shell>
    """
  end
end
