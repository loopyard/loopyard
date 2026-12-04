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
      <.figures id="fleet-figures">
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
      </.figures>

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
        <.board
          rows={@fleet.agents}
          prefix="fleet-agent-"
          at={@fleet.at}
          accounts={@fleet.accounts}
          machines={@fleet.machines}
        />
      </.section>

      <.section id="fleet-accounts" label="Accounts">
        <.note :if={@fleet.accounts == []} class="px-3">No accounts yet.</.note>
        <.tiles>
          <.account_tile
            :for={row <- @fleet.accounts}
            id={"fleet-account-" <> row.account.id}
            row={row}
            agents={@fleet.agents}
          />
        </.tiles>
      </.section>

      <.section id="fleet-machines" label="Machines">
        <.tiles>
          <.machine_tile
            :for={m <- @fleet.machines}
            id={"fleet-machine-" <> m.machine.id}
            m={m}
            fleet={@fleet}
          />
        </.tiles>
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
