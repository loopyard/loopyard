defmodule LoopyardWeb.AgentVitalsLive do
  @moduledoc """
  What an agent's process takes, beside it: the machine it is on, then CPU
  and memory, each a line over the last half hour and its figure now. A LiveView of its own inside the agent's
  page, so a runner's report every few seconds redraws these rows and nothing
  else. Empty while the agent has no process up.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Machines, Vitals}
  alias LoopyardWeb.UI

  @impl true
  def mount(_params, %{"id" => id}, socket) do
    if connected?(socket), do: Vitals.subscribe()
    {:ok, socket |> assign(id: id) |> look(), layout: false}
  end

  defp look(socket) do
    agent = Vitals.agent(socket.assigns.id)
    machine = agent && Machines.get(agent.machine)
    up = match?(%{now: true}, agent)
    history = (agent && agent.history) || []

    assign(socket,
      machine: agent && agent.machine,
      up: up,
      machine_name: machine && machine.name,
      cpu: up && UI.Vitals.core_share(agent.cpu),
      memory: up && UI.Words.memory(agent.rss_kb),
      cpu_line: line(history, :cpu),
      memory_line: line(history, :rss_kb)
    )
  end

  # The last half hour of one figure as a polyline across a 100 by 20 box,
  # its highest at the top; nil with fewer than two readings.
  defp line(history, key) do
    points = for %{at: at} = p <- history, is_number(p[key]), do: {at, p[key]}

    case points do
      [_, _ | _] ->
        {first, _} = hd(points)
        {last, _} = List.last(points)
        span = max(last - first, 1)
        top = points |> Enum.map(&elem(&1, 1)) |> Enum.max() |> max(1)

        Enum.map_join(points, " ", fn {at, v} ->
          x = Float.round((at - first) / span * 100, 2)
          y = Float.round(19 - v / top * 18, 2)
          "#{x},#{y}"
        end)

      _ ->
        nil
    end
  end

  # Only a report from the machine it is on, or any while it is on none.
  @impl true
  def handle_info({:vitals, id}, %{assigns: %{machine: machine}} = socket)
      when machine in [nil, id],
      do: {:noreply, look(socket)}

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <%!-- The process at a glance; the whole of it a tap away. --%>
    <.link
      :if={@up}
      navigate={~p"/agents/#{@id}/process"}
      data-shell="push"
      data-agent-vitals
      title="This agent's process"
      class={["focus-ring -mx-3 block rounded-lg px-3 py-2", hover_class()]}
    >
      <dl class="space-y-1.5 text-meta">
        <div :if={@machine_name} class="flex items-baseline gap-3">
          <dt class={["w-14 flex-none", quiet_class()]}>Machine</dt>
          <dd class="min-w-0 flex-1 truncate">{@machine_name}</dd>
          <dd aria-hidden="true" class={["flex-none", faint_class()]}>›</dd>
        </div>
        <.vital label="CPU" figure={@cpu} line={@cpu_line} />
        <.vital label="Memory" figure={@memory} line={@memory_line} />
      </dl>
    </.link>
    """
  end

  attr :label, :string, required: true
  attr :figure, :string, default: nil
  attr :line, :string, default: nil

  # One figure, the way it has gone over the last half hour, and what it is now.
  defp vital(assigns) do
    ~H"""
    <div class="flex items-center gap-3" data-vital={@label}>
      <dt class={["w-14 flex-none", quiet_class()]}>{@label}</dt>
      <dd class="min-w-0 flex-1">
        <svg
          :if={@line}
          viewBox="0 0 100 20"
          preserveAspectRatio="none"
          class={["block h-5 w-full overflow-visible", tone_class(:live)]}
          role="img"
          aria-label={@label <> " over the last 30 minutes"}
        >
          <polyline
            points={@line}
            fill="none"
            stroke="currentColor"
            stroke-width="1.5"
            stroke-linejoin="round"
            stroke-linecap="round"
            vector-effect="non-scaling-stroke"
          />
        </svg>
      </dd>
      <dd class="w-16 flex-none text-right tabular-nums">{@figure || "–"}</dd>
    </div>
    """
  end
end
