defmodule LoopyardWeb.ProcessLive do
  @moduledoc """
  An agent's process: whether Claude Code is up for it, where, how big, what
  it has going and what it has spent, kept current. Stopping the process and
  archiving the agent live here, a step away from the conversation, since
  neither is wanted until something is wrong.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Agents, Fleet}

  @every 3_000

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    if connected?(socket), do: Process.send_after(self(), :look, @every)
    {:ok, socket |> assign(id: id, app: LoopyardWeb.Shell.app?(socket)) |> load()}
  end

  defp load(socket) do
    fleet = Fleet.snapshot()
    row = Enum.find(fleet.agents, &(&1.agent.id == socket.assigns.id))

    assign(socket,
      row: row && Map.put(row, :fleet_at, fleet.at),
      account: row && Enum.find(fleet.accounts, &(&1.account.id == row.agent.account_id)),
      machine: row && Enum.find(fleet.machines, &(&1.machine.id == row.agent.machine_id)),
      page_title: if(row, do: row.agent.name <> " · Process", else: "Process")
    )
  end

  @impl true
  def handle_info(:look, socket) do
    Process.send_after(self(), :look, @every)
    was = socket.assigns.row
    socket = load(socket)

    # Its agent went while this was open (archived from its settings): a
    # page of a place goes home rather than stand saying there is none.
    if was && !socket.assigns.row,
      do: {:noreply, LoopyardWeb.Shell.done(socket)},
      else: {:noreply, socket}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event("stop", _params, socket) do
    case Agents.stop(socket.assigns.id) do
      {:error, text} -> {:noreply, put_flash(socket, :error, text)}
      _ -> {:noreply, load(socket)}
    end
  end

  def handle_event("archive", _params, socket) do
    Agents.archive(socket.assigns.id)
    {:noreply, LoopyardWeb.Shell.done(socket)}
  end

  defp started(%{proc: %{"started_at" => at}}) when is_integer(at),
    do: at |> DateTime.from_unix!() |> Calendar.strftime("%-d %b, %H:%M UTC")

  defp started(_row), do: nil

  defp children(%{proc: %{"children" => n}}) when is_integer(n) and n > 0, do: to_string(n)
  defp children(_row), do: nil

  @impl true
  def render(%{row: nil} = assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:agents}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title="Process"
      back={~p"/"}
      back_label="Agents"
    >
      <.note>There is no such agent.</.note>
    </.shell>
    """
  end

  def render(assigns) do
    {word, tone} = process_state(assigns.row)
    assigns = assign(assigns, word: word, tone: tone)

    ~H"""
    <%!-- A window of its own (a sheet on a phone), opened from the agent's
    column: nothing pushed over the conversation, and closing it is going
    back. --%>
    <.window
      app={@app}
      back={~p"/agents/#{@id}"}
      back_label={"Back to " <> @row.agent.name}
      title="Process"
      named={@row.agent.name <> " · Process"}
      facts={@row.agent.name}
      flash={@flash}
    >
      <:status><.status status={@row.status} /></:status>
      <.figures id="process-figures">
        <.annunciator label="Process" tone={@tone != :quiet && @tone}>
          {@word}
          <:note>{process_line(@row) || "Nothing to report"}</:note>
        </.annunciator>
        <.annunciator label="API estimate, 24 h">
          {count(@row.spent.tokens_day)} tokens
          <:note>{api_cost(@row.spent, :day) || "No estimate"}</:note>
        </.annunciator>
      </.figures>
      <.section label="Details">
        <.facts
          id="process-facts"
          facts={[
            {"Process id", @row.proc && to_string(@row.proc["os_pid"]), :literal},
            {"Started", started(@row)},
            {"Memory", @row.proc && memory(@row.proc["rss_kb"])},
            {"Children", children(@row)},
            {"Inside it", @row.going > 0 && "#{@row.going} running"},
            {"Machine", @machine && @machine.machine.name},
            {"Folder", Loopyard.Agents.full_folder(@row.agent), :literal},
            {"Account", @account && @account.account.name},
            {"Model", @row.model && model_name(@row.model)},
            {"Context", context(@row.meter)}
          ]}
        />
      </.section>
      <.section gutter>
        <.note :if={@row.status.phase != :idle} small quiet>
          Stopping keeps the conversation. Your next message starts a new process.
        </.note>
        <.actions>
          <.button phx-click="stop" disabled={@row.status.phase == :idle}>Stop the process</.button>
          <.button
            kind={:danger}
            phx-click="archive"
            data-confirm={"Archive #{@row.agent.name}? Its process is stopped and it leaves the list."}
          >Archive agent</.button>
        </.actions>
      </.section>
    </.window>
    """
  end
end
