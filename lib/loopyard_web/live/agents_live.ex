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

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Agents.subscribe()
      Accounts.subscribe()
      Machines.subscribe()
    end

    {:ok, socket |> assign(page_title: "Agents", models: @models) |> load()}
  end

  @impl true
  def handle_params(_params, _uri, socket) do
    form = %{
      "folder" => "~/",
      "machine_id" => default_machine(socket.assigns.machines),
      "account_id" => first_id(socket.assigns.accounts)
    }

    {:noreply,
     assign(socket,
       form: form,
       suggestions: suggestions(form, socket.assigns.machines),
       error: nil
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

  defp suggestions(%{"machine_id" => id, "folder" => folder}, machines) do
    if Enum.any?(machines, &(&1.machine.id == id and &1.machine.local)),
      do: Folders.suggest(folder || ""),
      else: []
  end

  defp suggestions(_form, _machines), do: []

  @impl true
  def handle_event("change", %{"agent" => form}, socket),
    do:
      {:noreply,
       assign(socket, form: form, suggestions: suggestions(form, socket.assigns.machines))}

  def handle_event("folder", %{"path" => path}, socket) do
    form = Map.put(socket.assigns.form, "folder", path <> "/")

    {:noreply,
     assign(socket, form: form, suggestions: suggestions(form, socket.assigns.machines))}
  end

  def handle_event("create", %{"agent" => form}, socket) do
    case Agents.create(Map.update(form, "folder", nil, &String.trim_trailing(&1 || "", "/"))) do
      {:ok, agent} -> {:noreply, push_navigate(socket, to: ~p"/agents/#{agent.id}")}
      {:error, text} -> {:noreply, assign(socket, form: form, error: text)}
    end
  end

  @impl true
  def handle_info({:agent_status, id, status}, socket),
    do: {:noreply, update(socket, :statuses, &Map.put(&1, id, status))}

  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  # Agents under their group label; the ones without a group come first.
  defp grouped(agents) do
    agents
    |> Enum.group_by(&(&1.group || ""))
    |> Enum.sort_by(fn {group, _} -> {group != "", String.downcase(group)} end)
  end

  defp account_name(accounts, id),
    do: Enum.find_value(accounts, "no account", &(&1.id == id && &1.name))

  @impl true
  def render(%{live_action: :new} = assigns) do
    ~H"""
    <.shell active={:agents} flash={@flash}>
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
        class="space-y-6 px-3"
      >
        <p :if={@error} role="alert" class="text-body text-brand-rose dark:text-brand-rose-bright">
          {@error}
        </p>
        <div>
          <.field label="Folder" hint="Where Claude works. A folder that is not there yet is made.">
            <input
              type="text"
              name="agent[folder]"
              value={@form["folder"]}
              class={input_class()}
              autocomplete="off"
              autocapitalize="off"
              spellcheck="false"
              phx-debounce="150"
            />
          </.field>
          <div :if={@suggestions != []} class="flex flex-wrap gap-1 pt-2">
            <button
              :for={path <- @suggestions}
              type="button"
              phx-click="folder"
              phx-value-path={path}
              class="focus-ring inline-flex min-h-11 items-center rounded-lg bg-black/5 px-3 font-sans text-body dark:bg-white/10"
            >
              {Path.basename(path)}
            </button>
          </div>
        </div>
        <.field label="Account">
          <select name="agent[account_id]" class={input_class()}>
            <option
              :for={account <- @accounts}
              value={account.id}
              selected={@form["account_id"] == account.id}
            >
              {account.name}{if usage(account), do: " · " <> usage(account)}
            </option>
          </select>
        </.field>
        <.field :if={length(@machines) > 1} label="Machine">
          <select name="agent[machine_id]" class={input_class()}>
            <option
              :for={m <- @machines}
              value={m.machine.id}
              selected={@form["machine_id"] == m.machine.id}
            >
              {m.machine.name}{if !m.attached, do: " · offline"}
            </option>
          </select>
        </.field>
        <input
          :if={length(@machines) <= 1}
          type="hidden"
          name="agent[machine_id]"
          value={@form["machine_id"]}
        />
        <.field label="Model">
          <select name="agent[model]" class={input_class()}>
            <option :for={{label, value} <- @models} value={value} selected={@form["model"] == value}>
              {label}
            </option>
          </select>
        </.field>
        <.field label="Name" hint="Optional. The folder's name is used otherwise.">
          <input
            type="text"
            name="agent[name]"
            value={@form["name"]}
            class={input_class()}
            autocomplete="off"
          />
        </.field>
        <.field
          label="Group"
          hint="Optional. Any label you like; agents with the same one are listed together."
        >
          <input
            type="text"
            name="agent[group]"
            value={@form["group"]}
            list="groups"
            class={input_class()}
            autocomplete="off"
          />
          <datalist id="groups"><option :for={group <- @groups} value={group}></option></datalist>
        </.field>
        <div class="flex gap-3">
          <.button type="submit" kind={:primary}>Create agent</.button>
          <.link navigate={~p"/"} class="focus-ring inline-flex min-h-11 items-center px-4 text-body">Cancel</.link>
        </div>
      </form>
    </.shell>
    """
  end

  def render(assigns) do
    ~H"""
    <.shell active={:agents} flash={@flash}>
      <.page_title title="Agents">
        <:action>
          <.link
            navigate={if @accounts == [], do: ~p"/accounts", else: ~p"/agents/new"}
            class="focus-ring inline-flex min-h-11 items-center rounded-lg bg-brand-iris px-4 text-body font-medium text-white hover:bg-brand-iris-deep"
          >
            {if @accounts == [], do: "Add an account", else: "New agent"}
          </.link>
        </:action>
      </.page_title>
      <p :if={@accounts == []} class="px-3 text-body text-neutral-600 dark:text-neutral-300">
        Start by adding a Claude account. Then make an agent: one conversation with Claude Code, working in a folder on this machine.
      </p>
      <p
        :if={@accounts != [] and @agents == []}
        class="px-3 text-body text-neutral-600 dark:text-neutral-300"
      >
        No agents yet. An agent is one conversation with Claude Code, working in a folder on one of your accounts.
      </p>
      <section
        :for={{group, agents} <- grouped(@agents)}
        class="pt-6 first:pt-0"
        id={"group-" <> if(group == "", do: "none", else: group)}
      >
        <.group_label :if={group != ""} label={group} />
        <ul class="space-y-px">
          <li :for={agent <- agents}>
            <.link
              navigate={~p"/agents/#{agent.id}"}
              class="focus-ring flex min-h-row items-center gap-3 rounded-lg px-3 py-2 hover:bg-black/5 dark:hover:bg-white/10"
            >
              <span class="min-w-0 flex-1">
                <span class="block truncate text-body font-medium">{agent.name}</span>
                <span class="block truncate text-meta text-neutral-500 dark:text-neutral-400">
                  {short_folder(agent.folder)} · {account_name(@accounts, agent.account_id)}
                </span>
              </span>
              <.status status={@statuses[agent.id]} />
            </.link>
          </li>
        </ul>
      </section>
    </.shell>
    """
  end
end
