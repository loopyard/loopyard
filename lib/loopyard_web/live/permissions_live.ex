defmodule LoopyardWeb.PermissionsLive do
  @moduledoc """
  What every coding agent may do without asking, on every machine: the
  rules each kind of agent starts with (`Loopyard.AgentSettings`). A rule
  is named by what it covers, answered in a word, and taken out by an
  owner; reading and measuring is put back in one press. They are the
  agents' own, so they are reached from the agents and from Settings, not
  from the machines.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{AgentSettings, People}

  @kinds Loopyard.AgentVersions.kinds()

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: AgentSettings.subscribe()

    {:ok,
     socket
     |> assign(page_title: "Permissions", owner?: People.owner?(socket.assigns.person))
     |> load()}
  end

  @impl true
  def handle_info({:agent_settings, _kind}, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  # A rule taken out of the settings every coding agent starts with: named
  # by what it is, never by its place in the list.
  @impl true
  def handle_event("remove_rule", %{"kind" => kind, "list" => list, "rule" => json}, socket)
      when kind in @kinds do
    with true <- socket.assigns.owner?,
         true <- list in AgentSettings.lists(),
         {:ok, rule} <- Jason.decode(json),
         {:ok, rule} <- AgentSettings.valid(rule) do
      AgentSettings.remove(kind, list, rule)
    end

    {:noreply, load(socket)}
  end

  def handle_event("add_reading", %{"kind" => kind}, socket) when kind in @kinds do
    if socket.assigns.owner?,
      do: AgentSettings.add(kind, "never_ask", AgentSettings.reading())

    {:noreply, load(socket)}
  end

  @doc "The rules of each kind of coding agent: `{kind, name, [{list, rule}]}`."
  def kinds do
    for kind <- @kinds do
      provider = Loopyard.Inference.Providers.fetch(kind)
      entry = AgentSettings.get(kind)
      rules = for list <- AgentSettings.lists(), rule <- entry[list], do: {list, rule}
      {kind, provider.cli, rules}
    end
  end

  @doc "How the page names the rules in a word, for a row that leads to it."
  def summary do
    case Enum.sum(for {_, _, rules} <- kinds(), do: length(rules)) do
      0 -> "Every command asks first"
      1 -> "1 rule"
      n -> "#{n} rules"
    end
  end

  defp load(socket), do: assign(socket, kinds: kinds())

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      flash={@flash}
      socket={@socket}
      me={assigns[:person]}
      title="Permissions"
      back={~p"/activity"}
      back_label="Agents"
      active={:fleet}
      narrow
    >
      <p class={["max-w-2xl px-mid text-body", quiet_class()]}>
        What every agent may do without asking you, on every machine. These come before a
        machine's own settings file.
      </p>
      <.section
        :for={{kind, name, rules} <- @kinds}
        id={"agent-rules-" <> kind}
        label={name}
      >
        <.rows>
          <li
            :for={{list, rule} <- rules}
            id={"agent-rule-#{kind}-#{list}-#{:erlang.phash2(rule)}"}
            class="flex min-h-11 items-center gap-mid px-mid py-near"
          >
            <span class="min-w-0 flex-1">
              <span class={["block truncate text-body", rule["command"] && "literal"]}>
                {AgentSettings.describe(rule)}
              </span>
              <span class={["block text-meta", quiet_class()]}>{rule_line(rule)}</span>
            </span>
            <span class={["flex-none text-meta", answer_tone(list)]}>{answer_word(list)}</span>
            <.button
              :if={@owner?}
              small
              phx-click="remove_rule"
              phx-value-kind={kind}
              phx-value-list={list}
              phx-value-rule={Jason.encode!(rule)}
              aria-label={"Remove " <> AgentSettings.describe(rule)}
            >
              Remove
            </.button>
          </li>
          <li :if={rules == []} class={["flex min-h-11 items-center px-mid text-body", quiet_class()]}>
            Every command asks first.
          </li>
        </.rows>
        <div
          :if={@owner? and !Enum.any?(rules, &match?({_, %{"reading" => true}}, &1))}
          class="px-mid pt-near"
        >
          <.button phx-click="add_reading" phx-value-kind={kind}>
            Never ask for reading and measuring
          </.button>
        </div>
      </.section>
      <.note :if={!@owner?} small quiet class="px-mid pt-major">
        Only an owner can change these.
      </.note>
    </.shell>
    """
  end

  defp answer_word("never_ask"), do: "Never asks"
  defp answer_word("always_ask"), do: "Always asks"
  defp answer_word("refuse"), do: "Refused"

  defp answer_tone("refuse"), do: tone_class(:bad)
  defp answer_tone(_), do: quiet_class()

  defp rule_line(%{"reading" => true}),
    do: "ls, du, cat, grep, find, git status and the like, anywhere. Writing still asks."

  defp rule_line(%{"command" => _}), do: "This command with anything after it"
  defp rule_line(%{"tool" => _}), do: "Every use of this tool"
end
