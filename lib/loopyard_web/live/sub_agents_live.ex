defmodule LoopyardWeb.SubAgentsLive do
  @moduledoc """
  All of an agent's sub-agents, drawn as who started whom and when each
  worked (`LoopyardWeb.UI.Family`), a graph for each batch it sent out,
  the newest first. A reading of its conversation that follows it live; each
  one leads to its own page (`LoopyardWeb.TaskLive`).
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Agents, Inference.SubAgents}

  # While one works its bar grows; the seconds beside it tick by themselves.
  @every 2_000
  # Sub-agents drawn before more are asked for.
  @shown 40

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Loopyard.id?(id) && Agents.sub_agents(id) do
      %{agent: %{archived: false} = agent, runs: runs} ->
        if connected?(socket) do
          Agents.subscribe(id)
          Process.send_after(self(), :tick, @every)
        end

        {:ok,
         socket
         |> assign(id: id, agent: agent, runs: runs, shown: @shown)
         |> assign(app: LoopyardWeb.Shell.app?(socket), page_title: "Sub-agents · #{agent.name}")
         |> draw()}

      _ ->
        {:ok,
         socket
         |> put_flash(:error, "That agent does not exist.")
         |> push_navigate(to: ~p"/")}
    end
  end

  defp draw(socket) do
    now = Loopyard.now()

    {batches, more} =
      socket.assigns.runs |> SubAgents.batches(now) |> SubAgents.first(socket.assigns.shown)

    assign(socket,
      now: now,
      counts: SubAgents.counts(socket.assigns.runs),
      more: more,
      batches: batches
    )
  end

  @impl true
  def handle_info(:tick, socket) do
    Process.send_after(self(), :tick, @every)
    {:noreply, if(socket.assigns.counts.going > 0, do: draw(socket), else: socket)}
  end

  def handle_info({:agent_items, _id, items}, socket) do
    case SubAgents.changed(socket.assigns.runs, items) do
      same when same == socket.assigns.runs -> {:noreply, socket}
      runs -> {:noreply, socket |> assign(runs: runs) |> draw()}
    end
  end

  # Rewound: what came after that point is no longer of this conversation.
  def handle_info({:agent_rewound, id}, socket) do
    case Agents.sub_agents(id) do
      %{runs: runs} -> {:noreply, socket |> assign(runs: runs) |> draw()}
      _ -> {:noreply, socket}
    end
  end

  def handle_info({:agent_view, id}, socket) do
    case Agents.get(id) do
      %{archived: false} = agent -> {:noreply, assign(socket, agent: agent)}
      _ -> {:noreply, Hyperkit.Shell.close(socket)}
    end
  end

  def handle_info({:agent_archived, _id}, socket),
    do: {:noreply, Hyperkit.Shell.close(socket)}

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event("more", _params, socket),
    do: {:noreply, socket |> update(:shown, &(&1 + @shown)) |> draw()}

  defp facts(agent, %{all: 0}), do: agent.name

  defp facts(agent, %{all: all, going: going}) do
    [agent.name, going > 0 && "#{going} working", "#{all} in all"]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.window
      app={@app}
      back={~p"/agents/#{@id}"}
      back_label={"Back to " <> @agent.name}
      title="Sub-agents"
      facts={facts(@agent, @counts)}
      flash={@flash}
      follow={false}
    >
      <.empty :if={@batches == []} title="No sub-agents yet">
        When {@agent.name} hands part of its work to a sub-agent, each one is drawn here: who started it, what it is doing and how long it takes.
        <:try>Use sub-agents to look through the whole project for slow queries.</:try>
      </.empty>
      <.section :for={batch <- @batches} gutter>
        <LoopyardWeb.UI.Family.family
          id={"family-#{batch.from}"}
          batch={batch}
          now={@now}
          base={~p"/agents/#{@id}"}
        />
      </.section>
      <div :if={@more > 0} class="flex justify-center py-major">
        <.button id="earlier" phx-click="more">Show earlier</.button>
      </div>
    </.window>
    """
  end
end
