defmodule LoopyardWeb.AgentsLive do
  @moduledoc "The agents, under the groups the owner gave them, and the form that makes one."
  use LoopyardWeb, :live_view

  alias Loopyard.{Accounts, Agents, Folders, Machines}

  # The models offered when no agent on the account has yet asked Claude for
  # its own list. Named with their versions, which is what they are today:
  # once any agent on the account is up, Claude's list replaces this.
  @models [
    %{value: "sonnet", title: "Sonnet 5.5", line: "Efficient for routine tasks"},
    %{value: "opus", title: "Opus 5.5", line: "Best for everyday, complex tasks"},
    %{
      value: "claude-fable-5-2[1m]",
      title: "Fable 5.2",
      line: "Most capable, for the hardest and longest tasks"
    },
    %{value: "haiku", title: "Haiku 5.5", line: "Fastest for quick answers"}
  ]

  @doc "The models offered before Claude has listed its own."
  def models, do: @models

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Agents.subscribe()
      Accounts.subscribe()
      Machines.subscribe()
      Loopyard.Ports.subscribe()
      LoopyardWeb.Presence.subscribe()
    end

    {:ok,
     socket
     |> assign(page_title: "Agents", people: LoopyardWeb.Presence.people())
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

  # What has been chosen, and what follows from it: the models the account
  # offers (one is always chosen, so nothing is left to a default nobody can
  # see) and the folder being looked at.
  defp choose(socket, form) do
    models = models_for(form["account_id"], socket.assigns)
    values = Enum.map(models, & &1.value)

    form =
      if form["model"] in values,
        do: form,
        else: Map.put(form, "model", Enum.find(models, hd(models), & &1[:note]).value)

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
  # each model once, by its name and version, the account's default marked.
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

    default = Enum.find_value(listed, &(&1.value == "default" && &1[:resolved]))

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
          line: line,
          note: default && model[:resolved] == default && "Claude's default"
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
      ports: Loopyard.Ports.list()
    )
  end

  # One line under each place on a phone's home page: how it stands now.
  defp standing(assigns) do
    states = Map.values(assigns.statuses)
    asking = Enum.count(states, &(&1[:waiting] == true))
    working = Enum.count(states, &(&1[:phase] == :working))

    %{
      "fleet" =>
        cond do
          asking > 0 -> "#{asking} #{if asking == 1, do: "needs", else: "need"} you"
          working > 0 -> "#{working} working"
          true -> "All quiet"
        end,
      "accounts" => count(assigns.accounts, "account"),
      "machines" => count(assigns.machines, "machine"),
      "ports" => if(assigns.ports == [], do: "None open", else: "#{length(assigns.ports)} open")
    }
  end

  defp count([_], word), do: "1 " <> word
  defp count(list, word), do: "#{length(list)} #{word}s"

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
    {:noreply, choose(socket, Map.put(socket.assigns.form, "folder", folder))}
  end

  def handle_event("create", %{"agent" => form}, socket) do
    form = Map.merge(socket.assigns.form, form)

    case Agents.create(Map.update(form, "folder", nil, &String.trim_trailing(&1 || "", "/"))) do
      {:ok, agent} -> {:noreply, push_navigate(socket, to: ~p"/agents/#{agent.id}")}
      {:error, text} -> {:noreply, socket |> assign(error: text) |> choose(form)}
    end
  end

  @impl true
  def handle_info({:agent_status, id, status}, socket),
    do: {:noreply, update(socket, :statuses, &Map.put(&1, id, status))}

  def handle_info(%{event: "presence_diff"}, socket),
    do: {:noreply, assign(socket, people: LoopyardWeb.Presence.people())}

  def handle_info(_changed, socket) do
    socket = load(socket)
    {:noreply, if(socket.assigns[:form], do: choose(socket, socket.assigns.form), else: socket)}
  end

  defp looking_at(ids, agents),
    do: agents |> Enum.filter(&(&1.id in ids)) |> Enum.map_join(", ", & &1.name)

  defp account_name(accounts, id),
    do: Enum.find_value(accounts, "no account", &(&1.id == id && &1.name))

  # The folders from the top of what may be used down to this one.
  defp crumbs(dir, roots) do
    top =
      Enum.find(roots || [], &allowed?(dir, [&1])) ||
        if(allowed?(dir, [home()]), do: home(), else: "/")

    parts = dir |> Path.relative_to(top) |> Path.split() |> Enum.reject(&(&1 in [".", "/"]))

    {crumbs, _} =
      Enum.map_reduce(parts, top, fn part, at ->
        at = Path.join(at, part)
        {{part, at}, at}
      end)

    [{Folders.tilde(top), top} | crumbs]
  end

  # Where other agents on this machine already work, most recent first.
  defp used(agents, machine_id, roots) do
    agents
    |> Enum.filter(&(&1.machine_id == machine_id and is_binary(&1.folder)))
    |> Enum.map(& &1.folder)
    |> Enum.uniq()
    |> Enum.filter(&allowed?(Path.expand(Loopyard.Claude.expand(&1, home())), roots))
    |> Enum.take(5)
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
        do: %{value: account.id, title: account.name, line: usage(account)}
      )

  attr :form, :map, required: true
  attr :place, :map, required: true
  attr :roots, :any, required: true
  attr :agents, :list, required: true

  # One box and one list: what is typed is a path being walked, a folder at a
  # time, and the list is what is inside where it has got to. Arrow keys move
  # between the box and the list (the Picker hook).
  defp folder_step(assigns) do
    assigns =
      assign(assigns, used: used(assigns.agents, assigns.form["machine_id"], assigns.roots))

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
      <p :if={@place.mode == :far} class={["pt-2 text-meta", quiet_class()]}>
        Folders on another machine cannot be looked through from here. Type the path.
      </p>
      <nav
        :if={@place.mode == :path}
        aria-label="Path"
        class="flex flex-wrap items-center pt-1 text-meta"
      >
        <span
          :for={{{name, at}, i} <- Enum.with_index(crumbs(@place.dir, @roots))}
          class="inline-flex items-center"
        >
          <span :if={i > 0} aria-hidden="true" class={faint_class()}>/</span>
          <button
            type="button"
            phx-click="folder"
            phx-value-path={at}
            class={[
              "focus-ring literal inline-flex min-h-11 items-center rounded-md px-1.5 md:min-h-8",
              hover_class()
            ]}
          >
            {name}
          </button>
        </span>
      </nav>
      <.rows :if={@place.mode == :path} id="found" class="max-h-72 overflow-y-auto">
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
      <.rows :if={@place.mode == :search} id="found" class="mt-2">
        <.row :for={path <- @place.found} phx-click="folder" phx-value-path={path} chevron>
          <:icon><.folder_icon /></:icon>
          <span class="literal">{Path.basename(path)}</span><span class={[
            "literal pl-3 text-meta",
            quiet_class()
          ]}>{Path.dirname(path)}</span>
        </.row>
        <.row :if={@place.found == []} tone={:quiet}>No folder with that in its name.</.row>
      </.rows>
      <p :if={@place.mode == :path} id="working-in" class="pt-3 text-body">
        <span :if={@place.allowed and @place.there}>
          Claude will work in <span class="literal font-semibold">{Folders.tilde(@place.full)}</span>
        </span>
        <span :if={@place.allowed and not @place.there}>
          <span class="literal font-semibold">{Folders.tilde(@place.full)}</span>
          is not there yet. It is made when the agent is.
        </span>
        <span :if={not @place.allowed} class={tone_class(:bad)}>
          This machine's agents may only work in {Enum.map_join(@roots, ", ", &Folders.tilde/1)}.
        </span>
      </p>
      <p :if={@used != []} class="flex flex-wrap items-center gap-2 pt-3">
        <span class="placard">Used before</span>
        <button
          :for={folder <- @used}
          type="button"
          phx-click="folder"
          phx-value-path={folder}
          class={[
            "focus-ring literal inline-flex min-h-11 items-center rounded-md px-2 text-meta md:min-h-8",
            inset_class(),
            hover_class()
          ]}
        >
          {folder}
        </button>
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
          <.folder_step form={@form} place={@place} roots={@roots} agents={@agents} />
        </.step>
        <.step n={3} label="Account" hint="Whose Claude plan it spends.">
          <.pick
            label="Account"
            name="agent[account_id]"
            value={@form["account_id"]}
            options={account_options(@accounts)}
          />
          <.text_link
            navigate={~p"/accounts"}
            class="mt-2 inline-flex min-h-11 items-center md:min-h-9"
          >
            Add or look at accounts
          </.text_link>
        </.step>
        <.step n={4} label="Model" hint="Which Claude does the work. It can be changed later.">
          <.pick label="Model" name="agent[model]" value={@form["model"]} options={@models} />
        </.step>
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
    <.shell
      active={:agents}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
      title="Agents"
      home
      facts={standing(assigns)}
    >
      <:action>
        <.link
          navigate={if @accounts == [], do: ~p"/accounts/new", else: ~p"/agents/new"}
          class={button_class(:primary)}
        >
          {if @accounts == [], do: "Add an account", else: "New agent"}
        </.link>
      </:action>
      <.note :if={@accounts == []} class="px-3">
        Start by adding a Claude account. Then make an agent: one conversation with Claude Code, working in a folder on this machine.
      </.note>
      <.note :if={@accounts != [] and @agents == []} class="px-3">
        No agents yet. An agent is one conversation with Claude Code, working in a folder on one of your accounts.
      </.note>
      <.section
        :for={{group, agents} <- by_group(@agents)}
        id={"group-" <> if(group == "", do: "none", else: group)}
        label={if group != "", do: group}
      >
        <.tiles>
          <.agent_tile
            :for={agent <- agents}
            to={~p"/agents/#{agent.id}"}
            name={agent.name}
            status={@statuses[agent.id]}
            folder={short_folder(agent.folder)}
            account={account_name(@accounts, agent.account_id)}
          />
        </.tiles>
      </.section>
      <%!-- A phone has no left column, where this otherwise lives. --%>
      <.section
        :if={
          Enum.any?(@people, fn {name, _} -> not LoopyardWeb.Presence.same?(name, assigns[:me]) end)
        }
        id="people-here"
        label="People here"
        class="md:hidden"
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
