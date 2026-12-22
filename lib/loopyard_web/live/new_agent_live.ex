defmodule LoopyardWeb.NewAgentLive do
  @moduledoc "Pick a workspace and a model before starting an agent."
  use LoopyardWeb, :live_view

  import LoopyardWeb.UI.Home

  alias Loopyard.{Accounts, Agents, Folders, Machines}
  alias Loopyard.Inference.{Catalog, Providers}
  alias LoopyardWeb.Models

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Agents.subscribe()
      Accounts.subscribe()
      Machines.subscribe()
    end

    {:ok, socket |> assign(page_title: "New agent") |> load()}
  end

  defp load(socket) do
    assign(socket, agents: Agents.list(), machines: Machines.list(), accounts: Accounts.list())
  end

  @impl true
  def handle_params(params, _uri, socket) do
    form =
      socket.assigns[:form] ||
        %{
          "folder" => nil,
          "machine_id" => default_machine(socket.assigns.machines),
          "account_id" => first_id(socket.assigns.accounts),
          "model" => ""
        }

    # "Start an agent here", from a machine's page or the machine just
    # allowed: that machine, and a folder of its own, not the one typed for
    # another; the folder's box is where the typing goes next.
    form =
      with id when is_binary(id) <- params["machine"],
           true <- id != form["machine_id"],
           true <- Enum.any?(socket.assigns.machines, &(&1.machine.id == id)) do
        Map.merge(form, %{"machine_id" => id, "folder" => nil})
      else
        _ -> form
      end

    form =
      if is_binary(params["folder"]), do: Map.put(form, "folder", params["folder"]), else: form

    socket = assign(socket, focus: is_binary(params["machine"]))

    # The plus beside a group's heading makes the agent in that group.
    form = if is_binary(params["group"]), do: Map.put(form, "group", params["group"]), else: form

    {:noreply, socket |> assign(error: nil, browsing: false) |> choose(form)}
  end

  # What has been chosen, and what follows from it: the models the account
  # offers (one is always chosen, so nothing is left to a default nobody can
  # see) and the folder being looked at.
  defp choose(socket, form, refresh \\ false) do
    # Typing a folder or changing a radio should not ask a running agent
    # for a fresh session summary. Refresh on account/catalog changes.
    {models, first} =
      if !refresh && socket.assigns[:form] &&
           socket.assigns.form["account_id"] == form["account_id"] &&
           socket.assigns.form["machine_id"] == form["machine_id"] do
        socket.assigns.catalog
      else
        models_for(form["account_id"], socket.assigns, form["machine_id"])
      end

    values = for model <- models, !model.limit, do: model.value

    form =
      if form["model"] in values,
        do: form,
        else: Map.put(form, "model", first && first.value)

    roots = roots(form["machine_id"])
    # Only a new choice of machine needs a starting folder. An empty
    # string is intentional while editing and must survive other changes.
    form =
      Map.update!(form, "folder", &(&1 || starting_folder(form, roots, socket.assigns.machines)))

    machine = Enum.find(socket.assigns.machines, &(&1.machine.id == form["machine_id"]))
    account = Enum.find(socket.assigns.accounts, &(&1.id == form["account_id"]))

    socket
    |> assign(
      form: form,
      models: models,
      roots: roots,
      machine: machine,
      account: account,
      catalog: {models, first}
    )
    |> locate()
  end

  defp starting_folder(form, [root | _], machines) do
    path =
      if local?(form, machines),
        do: Folders.tilde(root),
        else: far_tilde(root, form["machine_id"])

    String.trim_trailing(path, "/") <> "/"
  end

  defp starting_folder(_form, [], _machines), do: ""
  defp starting_folder(%{"machine_id" => nil}, _, _machines), do: ""
  defp starting_folder(_form, _roots, _machines), do: "~/"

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

  # Live choices belong to the selected account. Use its own catalog before
  # launch. An agent on the chosen machine is asked first: machines update
  # their CLI on their own, so one may offer models another does not yet.
  defp models_for(account_id, assigns, machine_id) do
    account = Accounts.get(account_id || "")
    provider = Providers.for_account(account)

    listed =
      assigns.agents
      |> Enum.sort_by(&(&1.machine_id != machine_id))
      |> Enum.find_value([], fn agent ->
        with true <- agent.account_id == account_id,
             true <- Agents.status(agent).phase in [:ready, :working],
             %{
               agent: %{account_id: ^account_id},
               session: %{draining: false, provider: kind},
               models: [_ | _] = models
             } <- Agents.summary(agent.id),
             true <- kind == provider.kind do
          models
        else
          _ -> nil
        end
      end)

    {options, first} = Catalog.initial(provider, listed)
    options = Enum.map(options, &Map.put(&1, :limit, Models.limit(account, &1.title)))
    preferred = Enum.find(options, &(&1.value == first.value && !&1.limit))
    {options, preferred || Enum.find(options, &(!&1.limit))}
  end

  # Directory reads and the first name search can be slow. Only read while
  # browsing, and keep at most one lookup alive as the user types.
  defp locate(socket) do
    %{form: form, roots: roots, machines: machines, browsing: browsing} = socket.assigns
    typed = String.trim(form["folder"])
    key = {form["machine_id"], roots, typed, browsing}

    if socket.assigns[:location_key] == key do
      socket
    else
      socket =
        if prev = socket.assigns[:location_key],
          do: cancel_async(socket, {:folders, prev}),
          else: socket

      socket = assign(socket, location_key: key)

      cond do
        not local?(form, machines) ->
          assign(socket, place: %{mode: :far})

        typed == "" or not browsing ->
          assign(socket, place: %{mode: :closed})

        true ->
          socket
          |> assign(place: %{mode: :loading})
          |> start_async({:folders, key}, fn ->
            if path?(typed),
              do: place(typed, roots),
              else: %{mode: :search, found: Folders.search(typed, home(), roots)}
          end)
      end
    end
  end

  @impl true
  def handle_async({:folders, key}, result, socket) do
    if socket.assigns.location_key == key do
      place =
        case result do
          {:ok, found} -> found
          {:exit, _} -> %{mode: :failed}
        end

      {:noreply, assign(socket, place: place)}
    else
      {:noreply, socket}
    end
  end

  defp path?(typed), do: typed == "~" or String.starts_with?(typed, ["~/", "/"])

  # Where the folder box has got to. A path is followed a folder at a time:
  # the folder it names (or, part-way through a name, the one it is in) and
  # the folders inside that match. Anything else is looked for by name.
  defp place(typed, roots) do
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
      |> Enum.sort_by(&{not String.starts_with?(String.downcase(&1), part), String.downcase(&1)})

    type =
      case File.stat(full) do
        {:ok, stat} -> stat.type
        _ -> nil
      end

    %{
      mode: :path,
      dir: dir,
      rest: rest,
      kids: kids,
      full: full,
      there: type == :directory,
      file: type == :regular,
      allowed: allowed?(full, roots)
    }
  end

  defp allowed?(_path, nil), do: true

  defp allowed?(path, roots),
    do:
      Enum.any?(
        roots,
        &(path == &1 or String.starts_with?(path, String.trim_trailing(&1, "/") <> "/"))
      )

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
  def handle_event("change", %{"agent" => changes} = params, socket) do
    previous = socket.assigns.form
    form = Map.merge(previous, changes)
    switched = previous["machine_id"] != form["machine_id"]

    reset =
      switched and
        (params["_target"] == ["agent", "machine_id"] or form["folder"] == previous["folder"])

    form = if reset, do: Map.put(form, "folder", nil), else: form

    browsing =
      not reset and local?(form, socket.assigns.machines) and
        (params["_target"] == ["agent", "folder"] or previous["folder"] != form["folder"])

    {:noreply, socket |> assign(error: nil, browsing: browsing) |> choose(form)}
  end

  def handle_event("browse", _, socket) do
    {:noreply, socket |> assign(browsing: true) |> locate()}
  end

  def handle_event("done", _, socket) do
    {:noreply, socket |> assign(browsing: false) |> locate()}
  end

  # A folder picked from the list. What is inside it is shown next, so a
  # second pick goes a level down.
  def handle_event("folder", %{"path" => path} = params, socket) do
    # The box is told directly: a box being typed in keeps its own text
    # through an update, and a phone leaves it in focus when a row is tapped.
    %{form: form, machines: machines, agents: agents, roots: roots} = socket.assigns
    here = local?(form, machines)

    if params["machine"] == form["machine_id"] &&
         (here || path in recent_folders(agents, form, roots)) do
      shown = if here, do: Folders.tilde(path), else: path
      folder = String.trim_trailing(shown, "/") <> "/"

      {:noreply,
       socket
       |> assign(
         error: nil,
         browsing: here && params["use"] != "yes",
         form: Map.put(form, "folder", folder)
       )
       |> locate()
       |> push_event("folder", %{path: folder, machine: form["machine_id"]})}
    else
      {:noreply, socket}
    end
  end

  # A second submit can already be in the socket while the first
  # navigation is on its way to the phone.
  def handle_event("create", _, %{assigns: %{created: true}} = socket), do: {:noreply, socket}

  # A fast tap can submit the new radio with the previous machine's text
  # while the reply that replaces the folder input is still in flight.
  def handle_event(
        "create",
        %{"agent" => %{"machine_id" => id}, "folder_machine" => previous},
        socket
      )
      when id != previous do
    {:noreply, assign(socket, error: "The machine changed. Check the folder and try again.")}
  end

  def handle_event("create", %{"agent" => form}, socket) do
    form = Map.merge(socket.assigns.form, form)
    folder = String.trim(form["folder"] || "")

    path = if String.match?(folder, ~r|^/+$|), do: "/", else: String.trim_trailing(folder, "/")

    {models, _} = models_for(form["account_id"], socket.assigns, form["machine_id"])

    with :ok <- check_folder(path, form, socket.assigns.machines),
         true <- Enum.any?(models, &(&1.value == form["model"] and !&1.limit)),
         {:ok, agent} <- Agents.create(Map.put(form, "folder", path)) do
      {:noreply, socket |> assign(created: true) |> push_navigate(to: ~p"/agents/#{agent.id}")}
    else
      false ->
        {:noreply,
         socket
         |> assign(error: "The model choices changed. Choose a model again.")
         |> choose(form, true)}

      {:error, text} ->
        {:noreply, socket |> assign(error: text) |> choose(form)}
    end
  end

  defp check_folder("", _form, _machines), do: {:error, "Choose a folder."}

  defp check_folder(path, form, machines) do
    cond do
      !path?(path) ->
        {:error, "Choose a folder from the results or enter a path starting with ~/ or /."}

      local?(form, machines) ->
        # A missing folder may be created on the first message. A file
        # or a path through one cannot become a workspace.
        case File.stat(Loopyard.Inference.Context.expand(path, home())) do
          {:ok, %{type: :directory}} -> :ok
          {:error, :enoent} -> :ok
          {:error, :enotdir} -> {:error, "Part of that path is a file. Choose a folder."}
          {:ok, _} -> {:error, "That path is a file. Choose a folder."}
          {:error, _} -> {:error, "Couldn’t open that folder. Check the path and permissions."}
        end

      true ->
        :ok
    end
  end

  # The form follows changes to its choices. Vitals, activity and presence
  # in the rest of the app have no bearing on an unfinished draft.
  @impl true
  def handle_info({resource, :changed}, socket)
      when resource in [:agents, :accounts, :machines] do
    {:noreply, socket |> load() |> choose(socket.assigns.form, true)}
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  # The folder above, when agents may work there.
  defp up(dir, roots) do
    above = Path.dirname(dir)
    if above != dir and allowed?(above, roots), do: above
  end

  # Recent projects belong to the selected machine. A different machine
  # may have an identically named folder with entirely different contents.
  defp recent_folders(agents, form, roots) do
    home =
      case Machines.get(form["machine_id"]) do
        %{home: home} when is_binary(home) -> home
        _ -> home()
      end

    agents
    |> Enum.filter(&(&1.machine_id == form["machine_id"]))
    |> Enum.sort_by(&(&1.active_at || &1.created_at), :desc)
    |> Enum.map(&Folders.tilde(&1.folder, home))
    |> Enum.uniq()
    |> Enum.filter(&(path?(&1) and &1 != "~" and Machines.allows?(roots, &1, home)))
    |> Enum.take(3)
  end

  defp recent_shortcuts(assigns) do
    ~H"""
    <div
      role="group"
      aria-label="Recent folders"
      class="flex min-w-0 items-center gap-minor overflow-x-auto"
    >
      <span class={["pr-minor text-meta", quiet_class()]}>Recent</span>
      <.button
        :for={path <- @recent}
        kind={:quiet}
        class="!min-h-11 min-w-11 max-w-full gap-minor !px-near"
        title={path}
        aria-label={path}
        phx-click="folder"
        phx-value-path={path}
        phx-value-machine={@machine}
        phx-value-use="yes"
      >
        <.line_icon name={:folder} class="hidden size-4 min-[384px]:block" />
        <span class="truncate text-meta">
          {if Enum.count(@recent, &(Path.basename(&1) == Path.basename(path))) > 1,
            do: path,
            else: Path.basename(path)}
        </span>
      </.button>
    </div>
    """
  end

  defp machine_face(assigns) do
    ~H"""
    <.line_icon name={:laptop} class={["size-5", quiet_class()]} />
    <span class="min-w-0 flex-1 truncate font-medium">{@row.machine.name}</span>
    <span :if={!@row.attached} class={["text-meta", tone_class(:warn)]}>Offline</span>
    """
  end

  # Under a machine's name in the choice: what it is and how it is linked,
  # so two of one name are told apart; its link's trouble only when there
  # is some, and Offline in place of it all when it is away.
  defp machine_line(assigns) do
    row = assigns.row

    assigns =
      assign(assigns,
        words:
          [row.machine.local && "This machine", machine_link(row), machine_made(row.facts)]
          |> Enum.filter(&(is_binary(&1) and &1 != ""))
          |> Enum.join(" · "),
        unsteady: row.attached && Loopyard.WireWatch.word(row.machine.id)
      )

    ~H"""
    <span class={["block truncate text-meta", quiet_class()]}>
      <span :if={!@row.attached} class={tone_class(:warn)}>Offline</span><span :if={@row.attached}>{@words}</span><span
        :if={@unsteady}
        class={tone_class(:warn)}
      >{" · " <> @unsteady}</span>
    </span>
    """
  end

  defp workspace(assigns) do
    ~H"""
    <div :if={length(@machines) == 1 && @machine} class="flex min-h-11 items-center gap-near px-mid">
      <input
        type="radio"
        class="sr-only"
        tabindex="-1"
        aria-label="Machine"
        name="agent[machine_id]"
        value={@machine.machine.id}
        checked
      />
      <.machine_face row={@machine} />
    </div>
    <.picker_field
      :if={length(@machines) > 1 || !@machine}
      id="new-machine"
      label="Machine"
      value={@machine && @machine.machine.name}
    >
      <:face :if={@machine}>
        <.machine_face row={@machine} />
      </:face>
      <fieldset>
        <legend class="sr-only">Machine</legend>
        <label
          :for={row <- @machines}
          id={"new-machine-" <> row.machine.id}
          class={[
            "flex min-h-11 cursor-pointer items-center gap-mid rounded-lg px-mid py-near",
            hover_class()
          ]}
        >
          <input
            type="radio"
            name="agent[machine_id]"
            value={row.machine.id}
            checked={row.machine.id == @form["machine_id"]}
            class="size-4 flex-none accent-brand-iris"
          />
          <%!-- As tall as the name and its line, centred beside them. --%>
          <span class="flex size-10 flex-none items-center justify-center">
            <.line_icon name={:laptop} class={["size-9", quiet_class()]} weight="1.25" />
          </span>
          <span class="min-w-0 flex-1">
            <span class="block truncate font-medium">{row.machine.name}</span>
            <.machine_line row={row} />
          </span>
        </label>
      </fieldset>
    </.picker_field>
    """
  end

  defp account_picker(assigns) do
    ~H"""
    <.picker_field id="new-account" label="Account" value={@account && @account.name}>
      <:face :if={@account}>
        <Models.account_face account={@account} name={@account.name} />
      </:face>
      <fieldset>
        <legend class="sr-only">Account</legend>
        <label
          :for={row <- LoopyardWeb.AgentAccountLive.choices(@accounts)}
          class={[
            "flex min-h-11 cursor-pointer items-start gap-mid rounded-lg px-mid py-mid",
            hover_class()
          ]}
        >
          <input
            type="radio"
            name="agent[account_id]"
            value={row.account.id}
            checked={@account && row.account.id == @account.id}
            class="mt-minor size-4 flex-none accent-brand-iris"
          />
          <.provider_mark icon={Providers.for_account(row.account)[:icon]} />
          <.account_use
            class="flex-1"
            name={row.account.name}
            used={row.used}
            word={row.word}
            limits={row.limits}
            strong
          />
        </label>
      </fieldset>
      <.text_link
        :if={@manage}
        navigate={~p"/inference"}
        class="inline-flex min-h-11 items-center px-mid"
      >
        Manage accounts
      </.text_link>
    </.picker_field>
    """
  end

  defp folder_step(assigns) do
    ~H"""
    <div id="folder-picker" data-machine={@form["machine_id"]} data-browsing={@browsing}>
      <div class="flex items-center gap-minor">
        <span class="relative block min-w-0 flex-1">
          <span class="pointer-events-none absolute inset-y-0 left-3 flex items-center">
            <.folder_icon />
          </span>
          <.input
            name="agent[folder]"
            value={@form["folder"]}
            aria-label="Folder"
            literal
            class="pl-apart md:!min-h-11"
            placeholder={if @place.mode == :far, do: "~/Projects", else: "Path or folder name"}
            autocomplete="off"
            autocapitalize="off"
            enterkeyhint="done"
            spellcheck="false"
            phx-debounce="120"
            data-take={@focus}
          />
        </span>
        <.button
          :if={@place.mode != :far}
          kind={:quiet}
          class="md:!min-h-11"
          phx-click={if @browsing, do: "done", else: "browse"}
          aria-expanded={to_string(@browsing)}
          aria-controls="found-pop"
        >
          {if @browsing, do: "Done", else: "Browse"}
        </.button>
      </div>
      <input type="hidden" name="folder_machine" value={@form["machine_id"]} />
      <.recent_shortcuts
        :if={!@browsing && @recent != []}
        recent={@recent}
        machine={@form["machine_id"]}
      />
      <p :if={@place.mode == :far} id="far-note" class={["pt-near text-meta", quiet_class()]}>
        Type its path on {@machine}: the project must already be there.
      </p>
      <div
        :if={@browsing && @place.mode != :far}
        id="found-pop"
        class="pt-near"
        data-query={@form["folder"]}
      >
        <div :if={
          @recent != [] && @place.mode in [:closed, :path] &&
            (@place.mode == :closed ||
               (@place.rest == "" && (@place.dir == home() || !up(@place.dir, @roots))))
        }>
          <.group_label label="Recent folders" />
          <.rows id="recent">
            <.folder_result :for={path <- @recent} path={path} machine={@form["machine_id"]} />
          </.rows>
        </div>
        <p :if={@place.mode == :closed} class={["px-mid py-near text-meta", quiet_class()]}>
          Search by name or type a path starting with ~/ or /.
        </p>
        <p
          :if={@place.mode == :failed}
          role="alert"
          class={["px-mid py-near text-meta", tone_class(:bad)]}
        >
          Folder search failed. Enter the full path.
        </p>
        <p
          :if={@place.mode == :loading}
          role="status"
          class={["px-mid py-near text-meta", quiet_class()]}
        >
          Searching folders…
        </p>
        <p
          :if={@place.mode == :path}
          id="found-where"
          class={["px-mid pb-minor pt-near text-meta", quiet_class()]}
        >
          Folders on {@machine}
        </p>
        <.rows :if={@place.mode == :path} id="found" class="max-h-64 overflow-y-auto">
          <.row
            :if={up = up(@place.dir, @roots)}
            phx-click="folder"
            phx-value-path={up}
            phx-value-machine={@form["machine_id"]}
            tone={:quiet}
          >
            <:icon><.folder_icon /></:icon>
            <span class="literal">..</span>
          </.row>
          <.row
            :for={name <- @place.kids}
            phx-click="folder"
            phx-value-path={Path.join(@place.dir, name)}
            phx-value-machine={@form["machine_id"]}
            chevron
          >
            <:icon><.folder_icon /></:icon>
            {name}
          </.row>
          <.row :if={@place.kids == [] && @place.there} tone={:quiet}>
            {if @place.rest == "", do: "No folders in here.", else: "Nothing in here is called that."}
          </.row>
        </.rows>
        <.rows
          :if={@place.mode == :search}
          id="found"
          class="max-h-64 overflow-y-auto"
        >
          <.folder_result :for={path <- @place.found} path={path} machine={@form["machine_id"]} />
          <.row :if={@place.found == []} tone={:quiet}>No folder with that in its name.</.row>
        </.rows>
      </div>
      <p
        :if={@place.mode == :path and not (@place.allowed and @place.there)}
        id="folder-note"
        class="pt-near text-meta"
      >
        <span :if={@place.allowed && @place.file} class={tone_class(:bad)}>
          That path is a file. Choose a folder.
        </span>
        <span :if={@place.allowed && !@place.file} class={quiet_class()}>
          Not there yet. Your first message creates this folder.
        </span>
        <span :if={not @place.allowed} class={tone_class(:bad)}>
          This machine's agents may only work in {Enum.map_join(@roots, ", ", &Folders.tilde/1)}.
        </span>
      </p>
    </div>
    """
  end

  defp folder_result(assigns) do
    ~H"""
    <.row phx-click="folder" phx-value-path={@path} phx-value-machine={@machine} phx-value-use="yes">
      <:icon><.folder_icon /></:icon>
      {Path.basename(@path)}
      <span class={["literal block truncate text-meta", quiet_class()]}>{Path.dirname(@path)}</span>
    </.row>
    """
  end

  @impl true
  def render(assigns) do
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
          An agent needs an inference account.
          <.text_link navigate={~p"/inference"}>Add an account</.text_link>
          first.
        </p>
        <p :if={@accounts != [] and @machines == []} class="px-mid text-body">
          <.text_link navigate={~p"/machines/new"}>Add a machine</.text_link> to run your first agent.
        </p>
        <form
          :if={@accounts != [] and @machines != []}
          id="new-agent"
          phx-hook="Picker"
          phx-change="change"
          phx-submit="create"
          class="px-mid"
        >
          <.section>
            <.group_label label="Workspace" flush />
            <div data-picker-group class="-mx-mid">
              <.workspace machines={@machines} machine={@machine} form={@form} />
              <div data-picker-caption class="px-mid">
                <.folder_step
                  form={@form}
                  place={@place}
                  roots={@roots}
                  machine={if @machine, do: @machine.machine.name, else: "that machine"}
                  focus={@focus}
                  browsing={@browsing}
                  recent={recent_folders(@agents, @form, @roots)}
                />
              </div>
            </div>
          </.section>
          <.section>
            <.group_label label="Inference" flush />
            <div data-picker-group class="-mx-mid">
              <.account_picker accounts={@accounts} account={@account} manage={@agents != []} />
              <div :if={@account} data-picker-caption class="px-mid pt-near">
                <Models.model_grid
                  id="new-model"
                  name="agent[model]"
                  label="Model"
                  options={@models}
                  value={@form["model"]}
                />
              </div>
            </div>
          </.section>
          <div class="pt-major">
            <.alert :if={@error}>{@error}</.alert>
            <.actions>
              <.button
                type="submit"
                kind={:primary}
                class="grow md:!min-h-11"
                disabled={is_nil(@form["model"]) or is_nil(@account) or is_nil(@machine)}
                phx-disable-with="Creating…"
              >
                Create agent
              </.button>
              <.link
                navigate={~p"/"}
                data-shell="dismiss"
                class={[button_class(:quiet), "browser-only md:!min-h-11"]}
              >
                Cancel
              </.link>
            </.actions>
          </div>
        </form>
      </LoopyardWeb.JoinHTML.setup>
    </.shell>
    """
  end
end
