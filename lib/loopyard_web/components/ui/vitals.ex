defmodule LoopyardWeb.UI.Vitals do
  @moduledoc """
  What a machine and its agents take in CPU and memory, from
  `Loopyard.Vitals`: the figures now and a line over the last half hour.

  CPU is said as a share of one core for an agent (a tree busy on two cores
  is 200%, as `top` says it) and as a share of the whole machine for a
  machine, with the cores it has.
  """
  use LoopyardWeb, :html

  @window :timer.minutes(30)
  @w 300
  @h 32

  attr :vitals, :map, required: true, doc: "`Loopyard.Vitals.machine/1`"

  attr :agents, :list,
    required: true,
    doc: "`{name, path, Loopyard.Vitals.agent/1}` for each agent"

  @doc """
  A machine's CPU and memory over the last half hour, then each agent's,
  those taking the most memory first.
  """
  def machine_vitals(assigns) do
    ~H"""
    <div class="max-w-3xl space-y-6">
      <div class="grid grid-cols-1 gap-x-6 gap-y-4 md:grid-cols-2">
        <.reading label="CPU" value={machine_cpu(@vitals)}>
          <.spark
            points={@vitals.history}
            key={:cpu}
            top={@vitals.cpus && @vitals.cpus * 100}
            end_at={@vitals.at}
            label="CPU, last 30 minutes"
            say={&percent_of(&1, @vitals.cpus)}
          />
          <:note>{headroom_cpus(@vitals)}</:note>
        </.reading>
        <.reading label="Memory" value={machine_memory(@vitals)}>
          <.spark
            points={@vitals.history}
            key={:mem_used_kb}
            top={@vitals.mem_total_kb}
            end_at={@vitals.at}
            label="Memory in use, last 30 minutes"
            say={&memory/1}
          />
          <:note :if={@vitals.mem_available_kb}>
            {memory(@vitals.mem_available_kb)} available
          </:note>
        </.reading>
      </div>
      <div
        :for={{name, path, agent} <- @agents}
        id={"vitals-" <> agent.id}
        class="grid grid-cols-1 gap-x-6 gap-y-2 md:grid-cols-2"
      >
        <.link navigate={path} class="focus-ring col-span-full min-w-0 truncate text-body">
          {name}
          <span :if={!agent.now} class={quiet_class()}>· stopped</span>
        </.link>
        <.reading label="CPU" value={agent.now && core_share(agent.cpu)}>
          <.spark
            points={agent.history}
            key={:cpu}
            top={100}
            end_at={@vitals.at}
            label={name <> " CPU, last 30 minutes"}
            say={&core_share/1}
          />
        </.reading>
        <.reading label="Memory" value={agent.now && memory(agent.rss_kb)}>
          <.spark
            points={agent.history}
            key={:rss_kb}
            end_at={@vitals.at}
            label={name <> " memory, last 30 minutes"}
            say={&memory/1}
          />
          <:note :if={agent.now && agent.procs}>{processes(agent.procs)}</:note>
        </.reading>
      </div>
      <.note :if={@agents == []} quiet>No agent has run here in the last half hour.</.note>
    </div>
    """
  end

  attr :points, :list, required: true
  attr :key, :atom, required: true
  attr :end_at, :integer, required: true, doc: "the right edge, ms"
  attr :top, :any, default: nil, doc: "the top of the scale; at least the highest point"
  attr :label, :string, required: true
  attr :say, :any, required: true, doc: "a figure in words"

  @doc """
  A line over the last half hour, the newest at the right edge. Where nothing
  was measured (the agent was not running, the runner was away) the line
  breaks. Its title says the highest and the latest figure.
  """
  def spark(assigns) do
    known =
      for %{at: at} = p <- assigns.points, is_number(p[assigns.key]), do: {at, p[assigns.key]}

    peak = known |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 0 end)
    top = max(assigns.top || 0, peak)

    assigns =
      assign(assigns,
        w: @w,
        h: @h,
        lines: lines(known, assigns.end_at, if(top > 0, do: top, else: 1)),
        title:
          case known do
            [] ->
              "Not measured yet"

            _ ->
              "Highest #{assigns.say.(peak)} · latest #{assigns.say.(elem(List.last(known), 1))}"
          end
      )

    ~H"""
    <svg
      viewBox={"0 0 #{@w} #{@h}"}
      preserveAspectRatio="none"
      class="block h-8 w-full overflow-visible"
      role="img"
      aria-label={@label <> ": " <> @title}
    >
      <title>{@title}</title>
      <line
        x1="0"
        y1={@h}
        x2={@w}
        y2={@h}
        class="stroke-neutral-300 dark:stroke-neutral-700"
        stroke-width="1"
        vector-effect="non-scaling-stroke"
      />
      <polyline
        :for={line <- @lines}
        points={line}
        fill="none"
        class={tone_class(:live)}
        stroke="currentColor"
        stroke-width="2"
        stroke-linejoin="round"
        stroke-linecap="round"
        vector-effect="non-scaling-stroke"
      />
    </svg>
    """
  end

  # Runs of points no further apart than a few reports, as SVG point lists.
  # A run of one point is drawn as a short dash so it shows.
  defp lines(known, end_at, top) do
    start = end_at - @window

    known
    |> Enum.filter(fn {at, _} -> at >= start end)
    |> Enum.chunk_while(
      [],
      fn {at, _} = p, acc ->
        case acc do
          [{last, _} | _] when at - last > 45_000 -> {:cont, Enum.reverse(acc), [p]}
          _ -> {:cont, [p | acc]}
        end
      end,
      fn
        [] -> {:cont, []}
        acc -> {:cont, Enum.reverse(acc), []}
      end
    )
    |> Enum.map(fn run ->
      run =
        if length(run) == 1, do: [{elem(hd(run), 0) - 10_000, elem(hd(run), 1)} | run], else: run

      Enum.map_join(run, " ", fn {at, v} ->
        x = Float.round((at - start) / @window * @w, 1)
        y = Float.round(@h - min(v / top, 1.0) * (@h - 2), 1)
        "#{x},#{y}"
      end)
    end)
  end

  @doc "An agent's share of one core, as `12%`, or nil."
  def core_share(cpu) when is_number(cpu), do: "#{round(cpu)}%"
  def core_share(_), do: nil

  defp percent_of(cpu, cpus) when is_number(cpu) and is_integer(cpus) and cpus > 0,
    do: "#{round(cpu / cpus)}%"

  defp percent_of(cpu, _cpus), do: core_share(cpu)

  defp machine_cpu(%{cpu: cpu, cpus: cpus}) when is_number(cpu) and is_integer(cpus),
    do: "#{percent_of(cpu, cpus)} of #{cpus} cores"

  defp machine_cpu(%{load: load, cpus: cpus}) when is_number(load) and is_integer(cpus),
    do: "load #{load_average(load)} on #{cpus} cores"

  defp machine_cpu(%{load: load}) when is_number(load), do: "load #{load_average(load)}"
  defp machine_cpu(_), do: nil

  defp headroom_cpus(%{headroom: %{cpus: free}, cpu: cpu}) when is_number(free) do
    "#{free} cores free" <> if(cpu, do: "", else: ", by the load")
  end

  defp headroom_cpus(_), do: "Measured while an agent runs here"

  defp machine_memory(%{mem_used_kb: used, mem_total_kb: total})
       when is_integer(used) and is_integer(total),
       do: "#{memory(used)} of #{memory(total)}"

  defp machine_memory(_), do: nil

  @doc """
  An agent's use in one line: `CPU 12% · RAM 480 MB on studio`, or nil while
  it has no process up.
  """
  def agent_line(%{now: true} = agent, machine_name) do
    [
      agent.cpu && "CPU #{core_share(agent.cpu)}",
      memory(agent.rss_kb) && "RAM #{memory(agent.rss_kb)}"
    ]
    |> Enum.filter(& &1)
    |> case do
      [] -> nil
      parts -> Enum.join(parts, " · ") <> if(machine_name, do: " on #{machine_name}", else: "")
    end
  end

  def agent_line(_agent, _machine_name), do: nil
end
