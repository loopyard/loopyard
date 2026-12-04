defmodule LoopyardWeb.FleetLive do
  @moduledoc """
  The fleet in one look, for a window that is left open: every agent with its
  status, account, model and the Claude process behind it; every account with
  its limits; every machine. It keeps itself current, and every row opens the
  thing it is about at that thing's own address.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Accounts, Agents, Fleet, Machines}

  # Often enough that "3 min ago" stays true when nothing else changes.
  @every 5_000

  # Changes that arrive close together are read once.
  @settle 250

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Agents.subscribe()
      Accounts.subscribe()
      Machines.subscribe()
      Process.send_after(self(), :tick, @every)
    end

    {:ok, socket |> assign(due: false) |> look()}
  end

  defp look(socket) do
    fleet = Fleet.snapshot()
    assign(socket, fleet: fleet, due: false, page_title: title(fleet.agents))
  end

  # What a tab left in the background says about the fleet.
  defp title(agents) do
    case {waiting(agents), working(agents)} do
      {0, 0} -> "Fleet"
      {0, n} -> "Fleet · #{n} working"
      {1, _} -> "Fleet · 1 needs you"
      {n, _} -> "Fleet · #{n} need you"
    end
  end

  @impl true
  def handle_info(:tick, socket) do
    Process.send_after(self(), :tick, @every)
    {:noreply, look(socket)}
  end

  def handle_info(:look, socket), do: {:noreply, look(socket)}

  def handle_info(_changed, %{assigns: %{due: true}} = socket), do: {:noreply, socket}

  def handle_info(_changed, socket) do
    Process.send_after(self(), :look, @settle)
    {:noreply, assign(socket, due: true)}
  end

  # --- what the rows say ---

  defp working(agents), do: Enum.count(agents, &(tone(&1.status) == :live))
  defp waiting(agents), do: Enum.count(agents, & &1.status.waiting)
  defp tone(status), do: status |> status_words() |> elem(1)

  defp account(accounts, id), do: Enum.find(accounts, &(&1.account.id == id))

  defp model(model) when model in [nil, ""], do: "Claude's default"
  defp model(model), do: String.replace_prefix(model, "claude-", "")

  # The process behind an agent, in a word and a tone.
  defp health(%{health: :offline}), do: {"Machine offline", :bad}
  defp health(%{health: :none}), do: {"Not running", :quiet}
  defp health(%{health: :unreported}), do: {"Running", :quiet}
  defp health(%{health: {:quiet, seconds}}), do: {"Quiet for #{lasting(seconds)}", :warn}

  defp health(%{health: :ok, proc: proc, fleet_at: now}) do
    case proc["started_at"] do
      at when is_integer(at) -> {"Up #{lasting(div(now, 1000) - at)}", :good}
      _ -> {"Up", :good}
    end
  end

  defp process(%{proc: nil, health: :none}), do: "Starts when needed"
  defp process(%{proc: nil, health: :unreported}), do: "No report from its machine yet"
  defp process(%{proc: nil}), do: nil

  defp process(%{proc: proc}) do
    children =
      case proc["children"] do
        1 -> "1 child process"
        n when is_integer(n) and n > 1 -> "#{n} child processes"
        _ -> nil
      end

    ["pid #{proc["os_pid"]}", memory(proc["rss_kb"]), children]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  defp machine_note(m) do
    [m.machine.local && "This machine", m.attached && vitals(m.vitals, m.facts)]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
    |> then(&if(&1 == "", do: nil, else: &1))
  end

  defp account_state(:out), do: {"At its limit", :bad}
  defp account_state(:low), do: {"Running low", :warn}
  defp account_state(:ok), do: {"Has room", :good}
  defp account_state(:unknown), do: {"Not used yet", :quiet}

  defp on_it(%{agents: 0}), do: "No agents"
  defp on_it(%{agents: 1}), do: "1 agent"
  defp on_it(%{agents: n}), do: "#{n} agents"

  # The fullest limit window of any account: `{account row, window}` or nil.
  defp fullest(accounts) do
    for(row <- accounts, window <- Enum.take(row.windows, 1), do: {row, window})
    |> Enum.max_by(fn {_row, window} -> window.used end, fn -> nil end)
  end

  # Whether another account is needed, in a sentence. `{tone, text, link?}`.
  defp advice(:none), do: nil
  defp advice(:first), do: {:quiet, "No accounts yet. An agent runs on a Claude account.", true}

  defp advice({:all_out, resets_at}) do
    wait = if resets_at, do: " The first one resets #{until(resets_at)}.", else: ""
    {:bad, "Every account is at its limit.#{wait} Add another to keep agents working.", true}
  end

  defp advice(:all_low) do
    {:warn,
     "Every account is over #{round(Fleet.low() * 100)}% of a limit. " <>
       "Add another before agents have to stop.", true}
  end

  defp advice({:stranded, rows, to}) do
    names = Enum.map_join(rows, ", ", & &1.account.name)
    agents = rows |> Enum.map(& &1.agents) |> Enum.sum()
    is = if length(rows) == 1, do: "is at its limit", else: "are at their limits"

    {:warn,
     "#{names} #{is} with #{if agents == 1, do: "1 agent", else: "#{agents} agents"} on it. " <>
       "#{to.account.name} has room: move them from each agent's page.", false}
  end

  # --- the table's own pieces ---

  attr :class, :string, default: nil
  slot :inner_block, required: true
  slot :note

  # One fact about a row, with a quieter line under it. A name is cut short
  # when it is long; what is said about it wraps, so none of it is lost.
  defp cell(assigns) do
    ~H"""
    <div class={["min-w-0", @class]}>
      <p class="truncate text-body">{render_slot(@inner_block)}</p>
      <p :if={@note != []} class={["break-words text-meta", quiet_class()]}>
        {render_slot(@note)}
      </p>
    </div>
    """
  end

  attr :names, :list, required: true

  # The names of the columns, on a screen wide enough to have columns.
  defp columns(assigns) do
    ~H"""
    <div
      class={["placard hidden grid-cols-6 gap-x-4 px-3 pb-1.5 lg:grid", quiet_class()]}
      aria-hidden="true"
    >
      <span :for={{name, class} <- @names} class={class}>{name}</span>
    </div>
    """
  end

  slot :inner_block, required: true

  # The lines of a table, nearly touching.
  defp lines(assigns) do
    ~H"""
    <ul class="space-y-px">{render_slot(@inner_block)}</ul>
    """
  end

  attr :id, :string, required: true
  attr :to, :string, required: true
  attr :grid, :boolean, default: true, doc: "on the columns; otherwise a name and a state"
  slot :inner_block, required: true

  # One line of a table: the whole of it opens what it is about.
  defp line(assigns) do
    ~H"""
    <li id={@id}>
      <.link
        navigate={@to}
        class={[
          "focus-ring rounded-lg px-3",
          if(@grid,
            do: "grid grid-cols-2 gap-x-4 gap-y-2 py-3 lg:grid-cols-6",
            else: "flex min-h-row items-center gap-3 py-2"
          ),
          hover_class()
        ]}
      >
        {render_slot(@inner_block)}
      </.link>
    </li>
    """
  end

  # --- the page ---

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        working: working(assigns.fleet.agents),
        waiting: Enum.filter(assigns.fleet.agents, & &1.status.waiting),
        up: Enum.count(assigns.fleet.agents, & &1.proc),
        fullest: fullest(assigns.fleet.accounts),
        advice: advice(assigns.fleet.advice)
      )

    ~H"""
    <.shell active={:fleet} socket={@socket} me={assigns[:me]} flash={@flash} title="Fleet">
      <div id="fleet-figures" class="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <.annunciator label="Working" tone={@working > 0 && :live}>
          {@working} of {length(@fleet.agents)}
          <:note>{@up} {if @up == 1, do: "process", else: "processes"} up</:note>
        </.annunciator>
        <.annunciator label="Need you" tone={@waiting != [] && :ask}>
          {length(@waiting)}
          <:note>
            {if @waiting == [],
              do: "Nothing is waiting",
              else: Enum.map_join(@waiting, ", ", & &1.agent.name)}
          </:note>
        </.annunciator>
        <.annunciator label="Spent in 24 hours">
          {money(@fleet.spent.day)}
          <:note>{money(@fleet.spent.hour)} in the last hour</:note>
        </.annunciator>
        <.annunciator
          label="Fullest limit"
          tone={@fullest && elem(@fullest, 1).used >= Fleet.low() && :warn}
        >
          <%= if @fullest do %>
            {percent(elem(@fullest, 1).used)}%
          <% else %>
            None yet
          <% end %>
          <:note>
            <%= if @fullest do %>
              {elem(@fullest, 0).account.name} · {window_name(elem(@fullest, 1).name)}
            <% else %>
              Shows after an agent's first turn
            <% end %>
          </:note>
        </.annunciator>
      </div>

      <p
        :if={@advice}
        id="fleet-advice"
        role="status"
        class={["px-3 pt-6 text-body font-medium", tone_class(elem(@advice, 0))]}
      >
        {elem(@advice, 1)}
        <%!-- Underlined in the sentence's own colour: here colour is the state. --%>
        <.link :if={elem(@advice, 2)} navigate={~p"/accounts"} class="underline">
          Add an account
        </.link>
      </p>

      <.section id="fleet-agents" label="Agents">
        <.note :if={@fleet.agents == []} class="px-3">
          No agents yet. <.text_link navigate={~p"/"}>Make one</.text_link>
          and it shows here with its process and what it spends.
        </.note>
        <.columns
          :if={@fleet.agents != []}
          names={[
            {"Agent", nil},
            {"Status", nil},
            {"Account", nil},
            {"Model", nil},
            {"Process", nil},
            {"Spent", "text-right"}
          ]}
        />
        <.lines>
          <.line
            :for={row <- @fleet.agents}
            id={"fleet-agent-" <> row.agent.id}
            to={~p"/agents/#{row.agent.id}"}
          >
            <div class="col-span-2 flex items-start gap-3 lg:contents">
              <.cell class="flex-1">
                <span class="font-medium">{row.agent.name}</span>
                <:note>{short_folder(row.agent.folder)}</:note>
              </.cell>
              <div class="min-w-0 text-right lg:text-left">
                <p class="flex min-h-6 items-center justify-end lg:justify-start">
                  <.status status={row.status} />
                </p>
                <p :if={ago(row.status.at)} class={["truncate text-meta", quiet_class()]}>
                  {ago(row.status.at)}{if row.going > 0, do: " · #{row.going} inside"}
                </p>
              </div>
            </div>
            <% on = account(@fleet.accounts, row.agent.account_id) %>
            <.cell>
              {(on && on.account.name) || "No account"}
              <:note :if={on}>
                <span :if={on.state == :out} class={tone_class(:bad)}>At its limit</span>
                <span :if={on.state != :out}>{usage(on.account) || "Not used yet"}</span>
              </:note>
            </.cell>
            <.cell>
              {model(row.model)}
              <:note :if={context(row.meter)}>{context(row.meter)}</:note>
            </.cell>
            <% {word, tone} = health(Map.put(row, :fleet_at, @fleet.at)) %>
            <.cell>
              <span class={["font-medium", tone_class(tone)]}>{word}</span>
              <:note :if={process(row)}>{process(row)}</:note>
            </.cell>
            <.cell class="text-right">
              {money(row.spent.day)} in 24 h
              <:note>{count(row.spent.tokens)} tokens</:note>
            </.cell>
          </.line>
        </.lines>
      </.section>

      <.section id="fleet-accounts" label="Accounts">
        <.note :if={@fleet.accounts == []} class="px-3">No accounts yet.</.note>
        <.columns
          :if={@fleet.accounts != []}
          names={[
            {"Account", nil},
            {"Limits", "col-span-3"},
            {"Agents", nil},
            {"Spent", "text-right"}
          ]}
        />
        <.lines>
          <.line
            :for={row <- @fleet.accounts}
            id={"fleet-account-" <> row.account.id}
            to={~p"/accounts"}
          >
            <% {word, tone} = account_state(row.state) %>
            <div class="col-span-2 flex items-center gap-3 lg:col-span-1 lg:block">
              <p class="min-w-0 flex-1 truncate text-body font-medium">{row.account.name}</p>
              <.state label={word} tone={tone} />
            </div>
            <div class="col-span-2 space-y-2 lg:col-span-3">
              <.note :if={row.windows == []} small quiet>
                No usage reported yet. It shows after an agent's first turn on this account.
              </.note>
              <.meter :for={window <- row.windows} window={window} />
            </div>
            <.cell>
              {on_it(row)}
              <:note :if={row.agents > 0}>{row.working} working</:note>
            </.cell>
            <.cell class="text-right">
              {money(row.spent.day)} in 24 h
              <:note>{money(row.spent.week)} in 7 days</:note>
            </.cell>
          </.line>
        </.lines>
      </.section>

      <.section id="fleet-machines" label="Machines">
        <.lines>
          <.line
            :for={m <- @fleet.machines}
            id={"fleet-machine-" <> m.machine.id}
            to={~p"/machines"}
            grid={false}
          >
            <.cell class="flex-1">
              <span class="font-medium">{m.machine.name}</span>
              <:note :if={machine_note(m)}>{machine_note(m)}</:note>
            </.cell>
            <.state
              label={if m.attached, do: "Attached", else: "Offline"}
              tone={if m.attached, do: :good, else: :bad}
            />
          </.line>
        </.lines>
      </.section>

      <.section gutter>
        <.note small quiet>
          Spent is what Claude Code says each turn would have cost at API prices. On a subscription
          it is a measure of use, not a bill.
        </.note>
      </.section>
    </.shell>
    """
  end
end
