defmodule LoopyardWeb.AgentsLive do
  @moduledoc "The agents, under the groups the owner gave them, and the form that makes one."
  use LoopyardWeb, :live_view

  alias Loopyard.{Accounts, Agents, Folders, Machines}

  # The models offered when an agent is made. Once it is running, the list
  # comes from Claude itself.
  @models [
    {"Claude's default", ""},
    {"Fable", "claude-fable-5-2[1m]"},
    {"Opus", "opus"},
    {"Sonnet", "sonnet"},
    {"Haiku", "haiku"}
  ]

  @doc "The models offered before Claude has listed its own: `{name, value}`."
  def models, do: @models

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Agents.subscribe()
      Accounts.subscribe()
      Machines.subscribe()
      LoopyardWeb.Presence.subscribe()
    end

    {:ok,
     socket
     |> assign(page_title: "Agents", models: @models, people: LoopyardWeb.Presence.people())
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

    dir =
      (params["in"] || "~") |> Loopyard.Claude.expand(System.user_home() || "/") |> Path.expand()

    {:noreply,
     assign(socket,
       form: form,
       found: found(form, socket.assigns.machines),
       error: nil,
       dir: dir,
       inside: if(socket.assigns.live_action == :browse, do: Folders.inside(dir), else: [])
     )}
  end

  defp load(socket) do
    agents = Agents.list()

    assign(socket,
      agents: agents,
      statuses: Map.new(agents, &{&1.id, Agents.status(&1)}),
      accounts: Accounts.list(),
      machines: Machines.list(),
      groups: Agents.groups()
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

  # Folders are looked for on the machine Loopyard itself runs on; another
  # machine's cannot be seen from here.
  defp found(%{"machine_id" => id, "folder" => folder}, machines) do
    if Enum.any?(machines, &(&1.machine.id == id and &1.machine.local)),
      do: folder |> Kernel.||("") |> Folders.search() |> Enum.take(6),
      else: []
  end

  defp found(_form, _machines), do: []

  @impl true
  def handle_event("change", %{"agent" => form}, socket) do
    form = Map.merge(socket.assigns.form, form)
    {:noreply, assign(socket, form: form, found: found(form, socket.assigns.machines))}
  end

  # A folder picked from the list. What is inside it is shown next, so a
  # second pick goes a level down.
  def handle_event("folder", %{"path" => path}, socket) do
    form = Map.put(socket.assigns.form, "folder", path <> "/")
    {:noreply, assign(socket, form: form, found: found(form, socket.assigns.machines))}
  end

  def handle_event("create", %{"agent" => form}, socket) do
    form = Map.merge(socket.assigns.form, form)

    case Agents.create(Map.update(form, "folder", nil, &String.trim_trailing(&1 || "", "/"))) do
      {:ok, agent} -> {:noreply, push_navigate(socket, to: ~p"/agents/#{agent.id}")}
      {:error, text} -> {:noreply, assign(socket, form: form, error: text)}
    end
  end

  @impl true
  def handle_info({:agent_status, id, status}, socket),
    do: {:noreply, update(socket, :statuses, &Map.put(&1, id, status))}

  def handle_info(%{event: "presence_diff"}, socket),
    do: {:noreply, assign(socket, people: LoopyardWeb.Presence.people())}

  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  defp looking_at(ids, agents),
    do: agents |> Enum.filter(&(&1.id in ids)) |> Enum.map_join(", ", & &1.name)

  defp account_name(accounts, id),
    do: Enum.find_value(accounts, "no account", &(&1.id == id && &1.name))

  # Browsing starts where the typing had got to, if that is a folder.
  defp browse_from(typed) do
    typed = String.trim(typed || "")
    full = Loopyard.Claude.expand(typed, System.user_home() || "/")

    if String.starts_with?(typed, ["~", "/"]) and File.dir?(full),
      do: Folders.tilde(full),
      else: "~"
  end

  defp up(dir), do: Folders.tilde(Path.dirname(dir))

  # The folders from home (or the root) down to this one, each with its address.
  defp crumbs(dir) do
    home = System.user_home() || "/"

    {root, parts} =
      if dir == home or String.starts_with?(dir, home <> "/"),
        do: {"~", dir |> Path.relative_to(home) |> Path.split() |> Enum.reject(&(&1 == "."))},
        else: {"/", dir |> Path.split() |> Enum.reject(&(&1 == "/"))}

    {crumbs, _} =
      Enum.map_reduce(parts, root, fn part, at ->
        at = Path.join(at, part)
        {{part, at}, at}
      end)

    [{if(root == "~", do: "Home", else: "/"), root} | crumbs]
  end

  @impl true
  def render(%{live_action: :browse} = assigns) do
    ~H"""
    <.shell
      active={:agents}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
      narrow
      title="Choose a folder"
    >
      <nav aria-label="Path" class="flex flex-wrap items-center px-1 pb-3 text-body">
        <span :for={{{name, at}, i} <- Enum.with_index(crumbs(@dir))} class="inline-flex items-center">
          <span :if={i > 0} aria-hidden="true" class={faint_class()}>/</span>
          <.link
            patch={~p"/agents/new/browse?#{[in: at]}"}
            class={[
              "focus-ring inline-flex min-h-11 items-center rounded-lg px-2 md:min-h-9",
              hover_class()
            ]}
          >
            {name}
          </.link>
        </span>
      </nav>
      <.rows id="inside">
        <.row :if={@dir != "/"} patch={~p"/agents/new/browse?#{[in: up(@dir)]}"} tone={:quiet}>
          <:icon><span aria-hidden="true" class="inline-flex w-5 justify-center">‹</span></:icon>
          Up to {up(@dir)}
        </.row>
        <.row
          :for={name <- @inside}
          patch={~p"/agents/new/browse?#{[in: Folders.tilde(Path.join(@dir, name))]}"}
          chevron
        >
          <:icon><.folder_icon /></:icon>
          {name}
        </.row>
        <.row :if={@inside == []} tone={:quiet}>No folders in here.</.row>
      </.rows>
      <div class="pt-6">
        <.actions>
          <.link
            patch={~p"/agents/new?#{[folder: Folders.tilde(@dir) <> "/"]}"}
            class={button_class(:primary)}
          >
            Use this folder
          </.link>
          <.link patch={~p"/agents/new"} class={button_class(:quiet)}>Cancel</.link>
        </.actions>
      </div>
    </.shell>
    """
  end

  def render(%{live_action: :new} = assigns) do
    ~H"""
    <.shell
      active={:agents}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
      narrow
      title={if @form["group"] in [nil, ""], do: "New agent", else: "New agent in " <> @form["group"]}
    >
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
        class="space-y-8"
      >
        <.alert :if={@error}>{@error}</.alert>
        <%!-- Arrow keys move between the box and what was found (the Picker hook). --%>
        <div id="folder-picker" phx-hook="Picker">
          <.field label="Folder" hint="Where Claude works. A folder that is not there yet is made.">
            <span class="relative block">
              <span class="pointer-events-none absolute inset-y-0 left-3 flex items-center">
                <.folder_icon />
              </span>
              <input
                type="text"
                name="agent[folder]"
                value={@form["folder"]}
                class={[input_class(), "pl-10 font-mono"]}
                placeholder="A few letters of its name, or a path"
                autocomplete="off"
                autocapitalize="off"
                spellcheck="false"
                autofocus
                phx-debounce="80"
              />
            </span>
          </.field>
          <.rows id="found" class="mt-2">
            <.row :for={path <- @found} phx-click="folder" phx-value-path={path}>
              <:icon><.folder_icon /></:icon>
              <span class="font-medium">{Path.basename(path)}</span><span class={[
                "pl-3 font-mono text-meta",
                quiet_class()
              ]}>{Path.dirname(path)}</span>
            </.row>
            <.row
              patch={~p"/agents/new/browse?#{[in: browse_from(@form["folder"])]}"}
              tone={:link}
              chevron
            >
              Browse folders
            </.row>
          </.rows>
        </div>
        <div>
          <.choice
            label="Account"
            name="agent[account_id]"
            value={@form["account_id"]}
            options={for account <- @accounts, do: {account.name, account.id, usage(account)}}
          />
          <.link
            navigate={~p"/accounts"}
            class="focus-ring inline-flex min-h-11 items-center text-body text-brand-iris md:min-h-9 dark:text-brand-iris-bright"
          >
            Add or look at accounts
          </.link>
        </div>
        <.choice
          :if={length(@machines) > 1}
          label="Machine"
          name="agent[machine_id]"
          value={@form["machine_id"]}
          options={
            for m <- @machines,
                do: {m.machine.name, m.machine.id, if(!m.attached, do: "offline")}
          }
        />
        <input
          :if={length(@machines) <= 1}
          type="hidden"
          name="agent[machine_id]"
          value={@form["machine_id"]}
        />
        <.choice label="Model" name="agent[model]" value={@form["model"]} options={@models} />
        <%!-- Asked only once there are groups to choose from; the plus beside a
        group's heading arrives with that group chosen. --%>
        <.choice
          :if={@groups != []}
          label="Group"
          name="agent[group]"
          value={@form["group"] || ""}
          options={[{"None", ""} | Enum.map(@groups, &{&1, &1})]}
        />
        <.actions>
          <.button type="submit" kind={:primary}>Create agent</.button>
          <.link navigate={~p"/"} class={button_class(:quiet)}>Cancel</.link>
        </.actions>
      </form>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <.shell active={:agents} socket={@socket} me={assigns[:me]} flash={@flash} title="Agents">
      <.note :if={@accounts == []} class="px-3">
        Start by adding a Claude account. Then make an agent: one conversation with Claude Code, working in a folder on this machine.
      </.note>
      <.note :if={@accounts != [] and @agents == []} class="px-3">
        No agents yet. An agent is one conversation with Claude Code, working in a folder on one of your accounts.
      </.note>
      <.tiles :if={@agents == []}>
        <.add_tile
          to={if @accounts == [], do: ~p"/accounts/new", else: ~p"/agents/new"}
          label={if @accounts == [], do: "Add an account", else: "New agent"}
        />
      </.tiles>
      <.section
        :for={{group, agents} <- by_group(@agents)}
        id={"group-" <> if(group == "", do: "none", else: group)}
        label={if group != "", do: group}
      >
        <.tiles>
          <.strip
            :for={agent <- agents}
            to={~p"/agents/#{agent.id}"}
            name={agent.name}
            status={@statuses[agent.id]}
            fields={[short_folder(agent.folder), account_name(@accounts, agent.account_id)]}
          />
        </.tiles>
      </.section>
      <.section :if={@agents != []}>
        <.tiles><.add_tile to={~p"/agents/new"} label="New agent" /></.tiles>
      </.section>
      <%!-- A phone has no left column, where this otherwise lives. --%>
      <.section
        :if={Enum.any?(@people, fn {name, _} -> name != assigns[:me] end)}
        id="people-here"
        label="People here"
        class="md:hidden"
      >
        <.rows>
          <.row :for={{name, ids} <- @people} href={if name == assigns[:me], do: "/hello"}>
            <:icon>
              <span class={["h-2 w-2 rounded-full", lamp_class(:good)]} aria-hidden="true"></span>
            </:icon>
            {name}
            <:trail>
              <span class={["text-meta", quiet_class()]}>
                {if name == assigns[:me], do: "you", else: looking_at(ids, @agents)}
              </span>
            </:trail>
          </.row>
        </.rows>
      </.section>
    </.shell>
    """
  end
end
