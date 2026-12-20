defmodule LoopyardWeb.AgentsLive do
  @moduledoc "The agents, under the groups the owner gave them, and the form that makes one."
  use LoopyardWeb, :live_view

  import LoopyardWeb.UI.Home

  alias Loopyard.{Accounts, Agents, Fleet, Folders, Machines}

  @doc "The default agent's initial models."
  def models, do: models(nil)

  @doc "Initial choices before the harness reports its model list."
  def models(account), do: Loopyard.Inference.Providers.for_account(account).models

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
     |> assign(remote: Loopyard.Remote.status(), through?: LoopyardWeb.Remote.relayed?(socket))
     # A browser starts on the agents, as the app's sidebar is (on a phone
     # the column is the whole page); Home is `/home`, one step in from
     # their top. The app keeps Home as its start, with its own switcher.
     |> assign(app: LoopyardWeb.Shell.app?(socket))
     |> assign(
       page_title: if(socket.assigns.live_action == :new, do: "New agent", else: loopyard_name()),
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

    # "Start an agent here", from a machine's page or the machine just
    # allowed: that machine, and a folder of its own, not the one typed for
    # another; the folder's box is where the typing goes next.
    form =
      with id when is_binary(id) <- params["machine"],
           true <- id != form["machine_id"],
           true <- Enum.any?(socket.assigns.machines, &(&1.machine.id == id)) do
        Map.merge(form, %{"machine_id" => id, "folder" => ""})
      else
        _ -> form
      end

    socket = assign(socket, focus: is_binary(params["machine"]))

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
      cond do
        String.trim(form["folder"] || "") != "" ->
          form

        local?(form, socket.assigns.machines) ->
          Map.put(form, "folder", Folders.tilde(hd(roots || [home()])) <> "/")

        # Another machine: where its agents may start, as that machine
        # writes it.
        match?([_ | _], roots) ->
          Map.put(form, "folder", far_tilde(hd(roots), form["machine_id"]) <> "/")

        # One whose runner has not said yet (just allowed, still
        # attaching): its home, where the command lets agents start.
        is_binary(form["machine_id"]) ->
          Map.put(form, "folder", "~/")

        true ->
          form
      end

    assign(socket,
      form: form,
      models: models,
      roots: roots,
      place: place(form, roots, socket.assigns.machines)
    )
  end

  defp home, do: System.user_home() || "/"

  # A folder on another machine, with that machine's home as ~.
  defp far_tilde(path, machine_id) do
    case Machines.get(machine_id) do
      %{home: home} when is_binary(home) and home != "" ->
        cond do
          path == home -> "~"
          String.starts_with?(path, home <> "/") -> "~" <> String.replace_prefix(path, home, "")
          true -> path
        end

      _ ->
        path
    end
  end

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

    if options == [], do: models(Accounts.get(account_id || "")), else: options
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
        full = typed |> Loopyard.Inference.Context.expand(home()) |> Path.expand()

        # As any autocomplete: what is typed after the last / narrows the
        # folders beside it, those that start with it first; a folder's own
        # are listed once its / is typed (or it is picked). A whole name
        # typed used to list what is inside it instead, and the list seemed
        # not to follow the typing at all.
        {dir, rest} =
          if String.ends_with?(typed, "/") or typed == "~",
            do: {full, ""},
            else: {Path.dirname(full), Path.basename(full)}

        part = String.downcase(rest)

        kids =
          dir
          |> Folders.inside(roots)
          |> Enum.filter(&String.contains?(String.downcase(&1), part))
          |> Enum.sort_by(
            &{not String.starts_with?(String.downcase(&1), part), String.downcase(&1)}
          )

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

  # Each account as every list of them shows it (`account_use`): the week
  # used, as a bar; when it starts again under it.
  defp account_options(accounts) do
    for %{account: account, used: used, word: word, limits: limits} <-
          LoopyardWeb.AgentAccountLive.choices(),
        Enum.any?(accounts, &(&1.id == account.id)) do
      %{
        value: account.id,
        title: account.name,
        used: used,
        word: word,
        limits: limits,
        line: resets(account)
      }
    end
  end

  defp resets(account) do
    with %{resets_at: at} <- Enum.find(Accounts.windows(account), &(&1.name == "seven_day")),
         at when at != nil <- until(at) do
      "Resets " <> at
    else
      _ -> nil
    end
  end

  attr :form, :map, required: true
  attr :place, :map, required: true
  attr :roots, :any, required: true
  attr :machine, :string, required: true
  attr :focus, :boolean, default: false, doc: "the box takes the typing as the form opens"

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
          class="pl-apart"
          placeholder="A path, or a few letters of a folder's name"
          autocomplete="off"
          autocapitalize="off"
          spellcheck="false"
          phx-debounce="80"
          data-take={@focus}
        />
      </span>
      <p :if={@place.mode == :far} id="far-note" class={["pt-near text-meta", quiet_class()]}>
        Type its path on {@machine}: the project must already be there.
      </p>
      <%!-- The folders that match, under the box while it is being typed
      in: with a mouse it is a list that drops down over the page and goes
      away again (app.css); on a touch screen it stays in the page. --%>
      <div :if={@place.mode != :far} id="found-pop" class="mt-near">
        <p id="found-where" class={["px-mid pb-minor pt-near text-meta", quiet_class()]}>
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
              "literal pl-mid text-meta",
              quiet_class()
            ]}>{Path.dirname(path)}</span>
          </.row>
          <.row :if={@place.found == []} tone={:quiet}>No folder with that in its name.</.row>
        </.rows>
      </div>
      <p
        :if={@place.mode == :path and not (@place.allowed and @place.there)}
        id="folder-note"
        class="pt-mid text-meta"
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
      panes={assigns[:panes] == true}
      active={:agents}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      narrow
      centered={@agents == []}
      present="sheet"
      title={if @form["group"] in [nil, ""], do: "New agent", else: "New agent in " <> @form["group"]}
    >
      <LoopyardWeb.JoinHTML.setup show={@agents == [] and @accounts != []} at={4}>
        <p :if={@accounts == []} class="mb-major px-mid text-body">
          An agent runs on a Claude or Codex account.
          <.text_link navigate={~p"/inference"}>Add an account</.text_link>
          first.
        </p>
        <form
          :if={@accounts != []}
          id="new-agent"
          phx-change="change"
          phx-submit="create"
          class="space-y-apart"
        >
          <.alert :if={@error}>{@error}</.alert>
          <%!-- Where first (the machine, then the folder on it), then who
          thinks, then whose subscription pays: each account with its week as
          a bar, as every list of accounts shows it. --%>
          <.step n={1} label="Where" hint="Choose a machine and a working folder.">
            <.pick
              label="Machine"
              name="agent[machine_id]"
              value={@form["machine_id"]}
              options={machine_options(@machines)}
            />
            <div class="pt-mid">
              <.folder_step
                form={@form}
                place={@place}
                roots={@roots}
                machine={machine_name(@form, @machines)}
                focus={assigns[:focus] == true}
              />
            </div>
          </.step>
          <.step n={2} label="Model" hint="Choose a model. You can change it later.">
            <.pick label="Model" name="agent[model]" value={@form["model"]} options={@models} />
          </.step>
          <.step n={3} label="Account" hint="The subscription it runs on. It can be moved later.">
            <.pick
              label="Account"
              name="agent[account_id]"
              value={@form["account_id"]}
              options={account_options(@accounts)}
            />
            <%!-- Not while setting up: the one account there is was just made. --%>
            <.text_link
              :if={@agents != []}
              navigate={~p"/inference"}
              class="mt-mid inline-flex min-h-11 items-center px-mid md:min-h-9"
            >
              Use a different account
            </.text_link>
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
      panes={assigns[:panes] == true}
      active={:agents}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title={loopyard_name()}
      home={@app or @live_action != :home}
      list_first={not @app and @live_action == :index}
      settings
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
      <.empty :if={@accounts == []} id="home-empty" title="Connect an account">
        Agents run on your Claude or ChatGPT subscription.
        <:action>
          <.link navigate={~p"/accounts/new"} data-shell="push" class={button_class(:primary)}>
            Connect
          </.link>
        </:action>
      </.empty>
      <.empty :if={@accounts != [] and @agents == []} id="home-empty" title="No agents yet">
        An agent is one conversation with Claude or Codex, working in a folder on this machine.
        Give it something to do, then put the phone down: it keeps going, and asks here when
        it needs you.
        <:action>
          <.link navigate={~p"/agents/new"} data-shell="sheet" class={button_class(:primary)}>
            New agent
          </.link>
        </:action>
      </.empty>
      <%!-- Home: each thing Loopyard has, drawn so it is known at a
      glance, each heading opening the whole of it. --%>
      <div :if={@fleet} id="home-summaries" class="space-y-apart pb-major">
        <.home_cards
          :if={@accounts != []}
          fleet={@fleet}
          remote={@remote}
          through?={@through?}
          device={assigns[:device]}
          ports={@ports}
        />
        <.home_agents :if={@accounts != []} fleet={@fleet} people={@people} me={assigns[:person]} />
        <.home_machines :if={@accounts != [] and length(@fleet.machines) > 1} fleet={@fleet} />
        <.home_apps :if={!@app} />
        <.home_reach
          remote={@remote}
          here={assigns[:device]}
          devices={@devices}
          ports={@ports}
          others={max(length(Loopyard.People.list()) - 1, 0)}
        />
        <.home_grow :if={@accounts != []} />
      </div>
      <.fleet_advice :if={@fleet && @agents != []} id="home-advice" fleet={@fleet} />
    </.shell>
    """
  end
end
