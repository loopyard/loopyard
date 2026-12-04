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
    end

    {:ok, socket |> assign(page_title: "Agents", models: @models) |> load()}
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

  def handle_info(_changed, socket), do: {:noreply, load(socket)}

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
    <.shell active={:agents} socket={@socket} me={assigns[:me]} flash={@flash} narrow>
      <.page_title title="Choose a folder" />
      <nav aria-label="Path" class="flex flex-wrap items-center px-1 pb-3 text-body">
        <span :for={{{name, at}, i} <- Enum.with_index(crumbs(@dir))} class="inline-flex items-center">
          <span :if={i > 0} aria-hidden="true" class="text-neutral-400">/</span>
          <.link
            patch={~p"/agents/new/browse?#{[in: at]}"}
            class="focus-ring inline-flex min-h-11 items-center rounded-lg px-2 hover:bg-black/5 md:min-h-9 dark:hover:bg-white/10"
          >
            {name}
          </.link>
        </span>
      </nav>
      <ul class={box_class()} id="inside">
        <li :if={@dir != "/"}>
          <.link
            patch={~p"/agents/new/browse?#{[in: up(@dir)]}"}
            class="focus-ring flex min-h-11 items-center gap-3 px-3 py-2 text-body text-neutral-500 hover:bg-black/5 dark:text-neutral-400 dark:hover:bg-white/10"
          >
            <span aria-hidden="true" class="inline-flex w-5 justify-center">‹</span>
            <span class="min-w-0 flex-1 truncate">Up to {up(@dir)}</span>
          </.link>
        </li>
        <li :for={name <- @inside}>
          <.link
            patch={~p"/agents/new/browse?#{[in: Folders.tilde(Path.join(@dir, name))]}"}
            class="focus-ring flex min-h-11 items-center gap-3 px-3 py-2 text-body hover:bg-black/5 dark:hover:bg-white/10"
          >
            <.folder_icon />
            <span class="min-w-0 flex-1 truncate">{name}</span>
            <span aria-hidden="true" class="text-neutral-400">›</span>
          </.link>
        </li>
        <li :if={@inside == []} class="px-3 py-3 text-body text-neutral-500 dark:text-neutral-400">
          No folders in here.
        </li>
      </ul>
      <div class="flex items-center gap-2 pt-6">
        <.link
          patch={~p"/agents/new?#{[folder: Folders.tilde(@dir) <> "/"]}"}
          class={button_class(:primary)}
        >
          Use this folder
        </.link>
        <.link patch={~p"/agents/new"} class={button_class(:quiet)}>Cancel</.link>
      </div>
    </.shell>
    """
  end

  def render(%{live_action: :new} = assigns) do
    ~H"""
    <.shell active={:agents} socket={@socket} me={assigns[:me]} flash={@flash} narrow>
      <.page_title title="New agent" />
      <p :if={@accounts == []} class="mb-6 px-3 text-body">
        An agent runs on a Claude account.
        <.link navigate={~p"/accounts"} class="text-brand-iris underline dark:text-brand-iris-bright">Add an account</.link>
        first.
      </p>
      <form
        :if={@accounts != []}
        id="new-agent"
        phx-change="change"
        phx-submit="create"
        class="space-y-8"
      >
        <p :if={@error} role="alert" class="text-body text-brand-rose dark:text-brand-rose-bright">
          {@error}
        </p>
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
          <ul class={[box_class(), "mt-2"]} id="found">
            <li :for={path <- @found}>
              <button
                type="button"
                phx-click="folder"
                phx-value-path={path}
                class="focus-ring flex min-h-11 w-full items-center gap-3 px-3 py-2 text-left hover:bg-black/5 dark:hover:bg-white/10"
              >
                <.folder_icon />
                <span class="flex-none text-body font-medium">{Path.basename(path)}</span>
                <span class="min-w-0 flex-1 truncate font-mono text-meta text-neutral-500 dark:text-neutral-400">
                  {Path.dirname(path)}
                </span>
              </button>
            </li>
            <li>
              <.link
                patch={~p"/agents/new/browse?#{[in: browse_from(@form["folder"])]}"}
                class="focus-ring flex min-h-11 items-center gap-3 px-3 py-2 text-body text-brand-iris hover:bg-black/5 dark:text-brand-iris-bright dark:hover:bg-white/10"
              >
                <span class="min-w-0 flex-1">Browse folders</span>
                <span aria-hidden="true">›</span>
              </.link>
            </li>
          </ul>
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
        <div class="flex items-center gap-2">
          <.button type="submit" kind={:primary}>Create agent</.button>
          <.link navigate={~p"/"} class={button_class(:quiet)}>Cancel</.link>
        </div>
      </form>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <.shell active={:agents} socket={@socket} me={assigns[:me]} flash={@flash}>
      <.page_title title="Agents" />
      <p :if={@accounts == []} class="px-3 text-body text-neutral-600 dark:text-neutral-300">
        Start by adding a Claude account. Then make an agent: one conversation with Claude Code, working in a folder on this machine.
      </p>
      <p
        :if={@accounts != [] and @agents == []}
        class="px-3 text-body text-neutral-600 dark:text-neutral-300"
      >
        No agents yet. An agent is one conversation with Claude Code, working in a folder on one of your accounts.
      </p>
      <ul :if={@agents == []} class={tiles_class()}>
        <.add_tile
          to={if @accounts == [], do: ~p"/accounts/new", else: ~p"/agents/new"}
          label={if @accounts == [], do: "Add an account", else: "New agent"}
        />
      </ul>
      <section
        :for={{group, agents} <- by_group(@agents)}
        class="pt-8 first:pt-0"
        id={"group-" <> if(group == "", do: "none", else: group)}
      >
        <.group_label :if={group != ""} label={group} />
        <ul class={tiles_class()}>
          <li :for={agent <- agents} class="min-w-0">
            <.link
              navigate={~p"/agents/#{agent.id}"}
              class={[tile_class(), "focus-ring hover:bg-black/5 dark:hover:bg-white/10"]}
            >
              <span class="flex items-center gap-3">
                <span class="min-w-0 flex-1 truncate text-lead font-semibold">{agent.name}</span>
                <.status status={@statuses[agent.id]} />
              </span>
              <span class="flex items-center gap-2 pt-2 text-meta text-neutral-500 dark:text-neutral-400">
                <.folder_icon class="h-4 w-4" />
                <span class="min-w-0 truncate font-mono">{short_folder(agent.folder)}</span>
              </span>
              <span class="pt-1 text-meta text-neutral-500 dark:text-neutral-400">
                {account_name(@accounts, agent.account_id)}
              </span>
            </.link>
          </li>
        </ul>
      </section>
      <ul :if={@agents != []} class={[tiles_class(), "pt-8"]}>
        <.add_tile to={~p"/agents/new"} label="New agent" />
      </ul>
    </.shell>
    """
  end
end
