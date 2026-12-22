defmodule LoopyardWeb.UI.Vitals do
  @moduledoc """
  A machine as its page shows it, from `Loopyard.Vitals` and its runner's
  facts: what it is (its portrait), what it has and what it used over the
  last half hour (a chart each for CPU, memory and disk), and what is using
  it (its agents, ranked).

  Every chart is drawn here on the server as a few SVG paths, however many
  samples there are: the half hour is about 180 of them a series. What is
  used is what is shown, as every meter in Loopyard shows it.

  On this page CPU is a share of the whole machine, so an agent's figure adds
  up with the machine's; elsewhere an agent's is a share of one core
  (`core_share/1`), as `top` says it.
  """
  use LoopyardWeb, :html

  @window :timer.minutes(30)
  # Reports come every ten seconds: further apart than this, the runner was
  # away or the agent was not running, and the line breaks.
  @gap 45_000
  @w 600
  @h 200

  # --- the portrait ---

  attr :m, :map, required: true, doc: "a row of `Loopyard.Machines.list/0`"
  attr :vitals, :map, default: nil, doc: "`Loopyard.Vitals.machine/1`"
  attr :up, :integer, default: 0, doc: "its agents with a process up"
  attr :processes, :integer, default: 0, doc: "the processes under them"

  @doc """
  The machine itself: drawn, named as its maker names it, and what it has
  (cores, memory, storage, system, how long it has been up, its agents).
  """
  def portrait(assigns) do
    facts = assigns.m.facts
    vitals = assigns.vitals || %{}

    assigns =
      assign(assigns,
        model: facts["model"],
        chip: facts["chip"],
        kind: machine_kind(facts),
        shape: shape(facts),
        specs:
          [
            cores_spec(vitals[:cpus] || facts["cores"], facts),
            vitals[:mem_total_kb] &&
              {"Memory", round_memory(vitals.mem_total_kb),
               vitals[:mem_used_kb] && "#{memory(vitals.mem_used_kb)} in use"},
            vitals[:disk_total_kb] &&
              {"Storage", storage(vitals.disk_total_kb),
               vitals[:disk_free_kb] && "#{storage(vitals.disk_free_kb)} free"},
            facts["system"] && {"System", facts["system"], machine_kind(facts)},
            is_integer(facts["booted_at"]) &&
              {"Up", uptime(System.system_time(:second) - facts["booted_at"]),
               "since it last started"},
            assigns.m.attached &&
              {"Agents", "#{assigns.up} running",
               if(assigns.up > 0, do: "#{processes(assigns.processes)} under them")}
          ]
          |> Enum.filter(& &1)
      )

    ~H"""
    <section id="machine-portrait" class={["rounded-lg px-mid py-major md:px-major", surface_class()]}>
      <div class="flex items-center gap-major md:gap-major">
        <.machine_drawing shape={@shape} tone={if @m.attached, do: :good, else: :bad} />
        <div class="min-w-0">
          <p class="break-words text-title font-semibold">{@model || @kind || "A machine"}</p>
          <p :if={@chip} class={["break-words text-lead", soft_class()]}>{@chip}</p>
        </div>
      </div>
      <dl
        :if={@specs != []}
        class="mt-major grid grid-cols-2 gap-x-mid gap-y-major md:grid-cols-3 2xl:grid-cols-6"
      >
        <div :for={{label, figure, note} <- @specs} class="min-w-0">
          <dt class="placard truncate">{label}</dt>
          <dd class="truncate text-title font-semibold tabular-nums" title={figure}>{figure}</dd>
          <dd :if={note} class={["break-words text-meta", quiet_class()]}>{note}</dd>
        </div>
      </dl>
    </section>
    """
  end

  defp cores_spec(nil, _facts), do: nil

  defp cores_spec(cores, facts) do
    note =
      case {facts["performance_cores"], facts["efficiency_cores"]} do
        {p, e} when is_integer(p) and is_integer(e) -> "#{p} performance · #{e} efficiency"
        _ -> "logical"
      end

    {"Cores", "#{cores}", note}
  end

  # Which drawing: the maker's name says the shape, else a server.
  defp shape(facts) do
    model = String.downcase(facts["model"] || "")

    cond do
      model =~ "studio" -> :studio
      model =~ "mini" -> :mini
      model =~ "book" -> :laptop
      model =~ "imac" -> :display
      model =~ "mac pro" -> :tower
      facts["os"] == "unix/darwin" -> :mini
      true -> :server
    end
  end

  attr :shape, :atom, required: true
  attr :tone, :atom, required: true, doc: "its light: lit while its runner is attached"

  # The machine in a few lines, its light in its state's colour.
  defp machine_drawing(assigns) do
    ~H"""
    <svg
      viewBox="0 0 64 64"
      class={["h-20 w-20 flex-none md:h-28 md:w-28", soft_class()]}
      fill="none"
      stroke="currentColor"
      stroke-width="1.5"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <%= case @shape do %>
        <% :studio -> %>
          <rect x="9" y="20" width="46" height="28" rx="6" />
          <path d="M14 48.5h36" />
          <path d="M21 40h5M29 40h5" />
          <circle cx="47" cy="40" r="1.6" class={tone_class(@tone)} fill="currentColor" stroke="none" />
        <% :mini -> %>
          <rect x="8" y="30" width="48" height="14" rx="4" />
          <path d="M13 44.5h38" />
          <circle cx="49" cy="37" r="1.4" class={tone_class(@tone)} fill="currentColor" stroke="none" />
        <% :laptop -> %>
          <rect x="13" y="14" width="38" height="27" rx="2" />
          <path d="M5 45h54l-3 4H8z" />
          <circle cx="32" cy="17" r="0.9" class={tone_class(@tone)} fill="currentColor" stroke="none" />
        <% :display -> %>
          <rect x="7" y="10" width="50" height="34" rx="3" />
          <path d="M7 38h50M28 44l-2 10h12l-2-10M23 54h18" />
          <circle cx="32" cy="41" r="1" class={tone_class(@tone)} fill="currentColor" stroke="none" />
        <% :tower -> %>
          <rect x="18" y="8" width="28" height="48" rx="3" />
          <path d="M23 13v38M28 13v38M33 13v38M38 13v38" />
          <circle cx="41" cy="11" r="1" class={tone_class(@tone)} fill="currentColor" stroke="none" />
        <% _server -> %>
          <rect x="8" y="14" width="48" height="11" rx="2" />
          <rect x="8" y="27" width="48" height="11" rx="2" />
          <rect x="8" y="40" width="48" height="11" rx="2" />
          <path d="M14 19.5h14M14 32.5h14M14 45.5h14" />
          <circle
            cx="50"
            cy="19.5"
            r="1.4"
            class={tone_class(@tone)}
            fill="currentColor"
            stroke="none"
          />
      <% end %>
    </svg>
    """
  end

  # --- the half hour ---

  @doc """
  What a machine and the agents on it took, over the half hour, as the charts
  draw it: each series a list of `{at, value}`, oldest first. `cpu` is the
  machine's CPU (else its load) and `cpu_agents` what its agents' process
  trees took of it, both in percent of one core; memory the same in kB; disk
  what is written. An agent's part is never drawn above the whole.
  """
  def series(vitals, agents) do
    history = vitals.history
    cpu = for p <- history, is_number(p[:cpu]), do: {p.at, p.cpu}

    {cpu, cpu_by} =
      if cpu == [] do
        {for(p <- history, is_number(p[:load]), do: {p.at, p.load * 100}), :load}
      else
        {cpu, :cpu}
      end

    mem = for p <- history, is_integer(p[:mem_used_kb]), do: {p.at, p.mem_used_kb}

    %{
      cpu: cpu,
      cpu_by: cpu_by,
      cpu_agents: if(cpu_by == :cpu, do: part(cpu, sum(agents, :cpu)), else: []),
      mem: mem,
      mem_agents: part(mem, sum(agents, :rss_kb)),
      disk: for(p <- history, is_integer(p[:disk_used_kb]), do: {p.at, p.disk_used_kb})
    }
  end

  defp sum(agents, key) do
    for agent <- agents, p <- agent.history, is_number(p[key]), reduce: %{} do
      acc -> Map.update(acc, p.at, p[key], &(&1 + p[key]))
    end
  end

  defp part(whole, by_at), do: for({at, v} <- whole, do: {at, min(Map.get(by_at, at, 0), v)})

  @bucket 30_000
  @buckets div(@window, @bucket)
  @held div(:timer.minutes(5), @bucket)

  attr :vitals, :map, required: true, doc: "`Loopyard.Vitals.machine/1`, with `per_cpu`"

  @doc """
  Each core's half hour as a strip, one row a core: the darker, the busier,
  half a minute a cell, its use now at the end. Any five minutes in which a
  core averaged 90% or more are rose (`Vitals.overloaded?/1`), so a core held
  high reads as one long rose run and a moment's peak as a dark cell only. The figure now is rose while it
  is held. The sum of all cores and the load average never colour anything.

  Each row is one element painted with a gradient, not a cell an element:
  a machine of 24 cores is 24 strips, not 1,440 boxes.
  """
  def cores(assigns) do
    v = assigns.vitals
    now = v.per_cpu || []
    held = v[:held_per_cpu] || []
    cells = cells(v.history, length(now), v.at)

    rows =
      for {busy, i} <- Enum.with_index(now) do
        row = Enum.map(cells, &(&1 && Enum.at(&1, i)))
        held_at = Enum.at(held, i)
        hot_cells = hot_cells(row, Loopyard.Vitals.overloaded?(held_at))

        %{
          n: i + 1,
          busy: busy,
          held: held_at,
          hot: Loopyard.Vitals.overloaded?(held_at),
          hot_minutes: Enum.count(hot_cells, & &1) * @bucket / 60_000,
          paint: paint(row, hot_cells)
        }
      end

    assigns = assign(assigns, rows: rows, any_hot: Enum.any?(rows, &(&1.hot_minutes > 0)))

    ~H"""
    <div
      :if={@rows != []}
      id="machine-cores"
      class={["rounded-lg px-mid pb-mid pt-mid", surface_class()]}
    >
      <ul class="grid grid-cols-[auto_1fr_auto] items-center gap-x-mid gap-y-minor [--core:#525252] [--hot:#e11d48] dark:[--core:#d4d4d4] dark:[--hot:#fb7185]">
        <li
          :for={r <- @rows}
          class="contents"
          aria-label={core_words(r)}
          data-core={r.n}
          data-hot={r.hot && "true"}
        >
          <span class={["text-meta leading-none tabular-nums", quiet_class()]} aria-hidden="true">
            {r.n}
          </span>
          <span
            class="block h-3 rounded-sm bg-black/[0.04] dark:bg-white/[0.06]"
            style={"background-image: #{r.paint}"}
            aria-hidden="true"
          ></span>
          <span
            class={[
              "min-w-[3ch] text-right text-meta leading-none tabular-nums",
              r.hot && "font-semibold text-rose-600 dark:text-rose-400"
            ]}
            title={r.hot && "Held over 90% for five minutes"}
            aria-hidden="true"
          >
            {r.busy}%
          </span>
        </li>
      </ul>
      <div
        class={["grid grid-cols-[auto_1fr_auto] gap-x-mid pt-minor text-meta", quiet_class()]}
        aria-hidden="true"
      >
        <span class="invisible tabular-nums">{length(@rows)}</span>
        <span class="flex justify-between">
          <span>30 min ago</span>
          <span>15 min ago</span>
          <span>Now</span>
        </span>
        <span class="invisible min-w-[3ch] tabular-nums">100%</span>
      </div>
      <p :if={@any_hot} class="flex items-center gap-near pt-mid text-meta">
        <span class="h-2.5 w-2.5 flex-none rounded-sm bg-rose-600 dark:bg-rose-400" aria-hidden="true"></span>
        <span class={quiet_class()}>Held over 90% for five minutes</span>
      </p>
    </div>
    """
  end

  defp core_words(r) do
    "Core #{r.n}: #{r.busy}%" <>
      if(r.held, do: ", #{r.held}% over five minutes", else: "") <>
      if(r.hot_minutes > 0,
        do: ", held over 90% for #{minutes(r.hot_minutes)} of the last half hour",
        else: ""
      )
  end

  defp minutes(m) when m < 1, do: "under a minute"
  defp minutes(m) when m == 1, do: "a minute"
  defp minutes(m), do: "#{round(m)} minutes"

  # The half hour in cells of half a minute, oldest first: each the average
  # use of every core over the reports in it, or nil where none came (or a
  # report counted another number of cores).
  defp cells(history, n, end_at) do
    start = end_at - @window

    sums =
      for %{at: at, per_cpu: [_ | _] = cores} <- history,
          length(cores) == n,
          at > start,
          reduce: %{} do
        acc ->
          b = min(div(at - start - 1, @bucket), @buckets - 1)
          Map.update(acc, b, {cores, 1}, fn {s, c} -> {Enum.zip_with(s, cores, &+/2), c + 1} end)
      end

    for b <- 0..(@buckets - 1) do
      case sums do
        %{^b => {s, c}} -> Enum.map(s, &(&1 / c))
        _ -> nil
      end
    end
  end

  # A cell is rose where it lies in five minutes that were all measured and
  # averaged 90% or more, so a core held high is one rose run from where it
  # began. The last five minutes follow `held_per_cpu`, as the figure does.
  defp hot_cells(row, held_now?) do
    n = length(row)

    held =
      for i <- (@held - 1)..(n - 1)//1,
          window = Enum.slice(row, i + 1 - @held, @held),
          Enum.all?(window, &is_number/1),
          Loopyard.Vitals.overloaded?(Enum.sum(window) / @held),
          j <- (i + 1 - @held)..i,
          into: MapSet.new(),
          do: j

    for {use, i} <- Enum.with_index(row) do
      if i >= n - @held, do: held_now? and is_number(use), else: MapSet.member?(held, i)
    end
  end

  # A row as a CSS gradient of hard stops, a run of like cells one stop. Use
  # is taken in tenths so that a steady core is a few stops, not sixty.
  defp paint(row, hot_cells) do
    step = 100 / @buckets

    row
    |> Enum.zip(hot_cells)
    |> Enum.map(fn
      {nil, _} -> :none
      {use, hot} -> {hot, min(round(use / 10), 10)}
    end)
    |> Enum.with_index()
    |> Enum.chunk_by(&elem(&1, 0))
    |> Enum.map_join(",", fn [{shade, i} | _] = run ->
      from = Float.round(i * step, 2)
      to = Float.round((i + length(run)) * step, 2)
      "#{shade_colour(shade)} #{from}% #{to}%"
    end)
    |> then(&"linear-gradient(to right,#{&1})")
  end

  defp shade_colour(:none), do: "transparent"

  defp shade_colour({true, tenths}),
    do: "color-mix(in srgb,var(--hot) #{50 + tenths * 5}%,transparent)"

  defp shade_colour({false, 0}), do: "color-mix(in srgb,var(--core) 6%,transparent)"

  defp shade_colour({false, tenths}),
    do: "color-mix(in srgb,var(--core) #{8 + tenths * 7}%,transparent)"

  attr :id, :string, required: true
  attr :label, :string, required: true, doc: "what is measured"
  attr :figure, :string, default: nil, doc: "the figure now"
  attr :of, :string, default: nil, doc: "what the figure is out of, after it"
  attr :tone, :atom, default: nil, doc: "the figure's state, said only when it is a warning"
  attr :end_at, :integer, required: true, doc: "the right edge, ms"
  attr :top, :any, required: true, doc: "the top of the scale"
  attr :whole, :list, required: true, doc: "`{at, value}`, oldest first"
  attr :part, :list, default: [], doc: "the agents' part of it, drawn under it in their colour"
  attr :ticks, :list, default: [], doc: "`{share of the top, words}` for lines across"
  attr :say, :any, required: true, doc: "a value in words, for a reader"

  slot :plot, doc: "drawn instead of the chart, under the same heading and legend"

  attr :legend, :list,
    default: [],
    doc: "`{swatch, label, figure}`; swatch :part, :whole or :free"

  @doc """
  A chart of the half hour, as wide as the page: the whole as a quiet area,
  the agents' part of it in their colour, a line where the scale is cut and a
  mark on the latest figure. Breaks where nothing was measured.
  """
  def chart(assigns) do
    top = max(assigns.top || 0, Enum.max(Enum.map(assigns.whole, &elem(&1, 1)), fn -> 0 end))
    top = if top > 0, do: top, else: 1
    whole = shapes(assigns.whole, assigns.end_at, top)
    known = Enum.filter(assigns.whole, fn {at, _} -> at >= assigns.end_at - @window end)
    peak = known |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> nil end)

    latest =
      case List.last(known) do
        {at, v} when assigns.end_at - at <= @gap -> point({at, v}, assigns.end_at, top)
        _ -> nil
      end

    assigns =
      assign(assigns,
        w: @w,
        h: @h,
        whole_shapes: whole,
        # Nothing to draw while the agents take nothing: no line along the floor.
        part_shapes:
          if(Enum.any?(assigns.part, fn {_, v} -> v > 0 end),
            do: shapes(assigns.part, assigns.end_at, top),
            else: []
          ),
        latest: latest,
        description:
          case known do
            [] ->
              "Not measured yet"

            _ ->
              "highest #{assigns.say.(peak)}, latest #{assigns.say.(elem(List.last(known), 1))}"
          end
      )

    ~H"""
    <section id={@id} class="pt-major first:pt-0">
      <div class="flex flex-wrap items-baseline gap-x-mid px-mid pb-mid">
        <h2 class="placard">{@label}</h2>
        <p class="ml-auto whitespace-nowrap">
          <span class={["text-hero font-semibold tabular-nums", @tone && tone_class(@tone)]}>
            {@figure || "–"}
          </span>
          <span :if={@of} class={["text-body", quiet_class()]}>{@of}</span>
        </p>
      </div>
      {render_slot(@plot)}
      <div :if={@plot == []} class={["rounded-lg px-mid pb-mid pt-mid", surface_class()]}>
        <div class="relative h-40 md:h-52">
          <svg
            viewBox={"0 0 #{@w} #{@h}"}
            preserveAspectRatio="none"
            class="absolute inset-0 h-full w-full overflow-visible"
            role="img"
            aria-label={"#{@label}, last 30 minutes: #{@description}"}
          >
            <line
              :for={{share, _} <- @ticks}
              x1="0"
              x2={@w}
              y1={y_of(share)}
              y2={y_of(share)}
              class="stroke-black/10 dark:stroke-white/10"
              stroke-dasharray="3 4"
              vector-effect="non-scaling-stroke"
            />
            <line
              x1="0"
              x2={@w}
              y1={@h}
              y2={@h}
              class="stroke-black/20 dark:stroke-white/20"
              vector-effect="non-scaling-stroke"
            />
            <g class="text-neutral-500 dark:text-neutral-400">
              <path
                :for={{_line, area} <- @whole_shapes}
                d={area}
                fill="currentColor"
                fill-opacity="0.16"
              />
              <path
                :for={{line, _area} <- @whole_shapes}
                d={line}
                fill="none"
                stroke="currentColor"
                stroke-width="1.5"
                stroke-linejoin="round"
                vector-effect="non-scaling-stroke"
              />
            </g>
            <g :if={@part_shapes != []} class={tone_class(:live)}>
              <path
                :for={{_line, area} <- @part_shapes}
                d={area}
                fill="currentColor"
                fill-opacity="0.35"
              />
              <path
                :for={{line, _area} <- @part_shapes}
                d={line}
                fill="none"
                stroke="currentColor"
                stroke-width="2"
                stroke-linejoin="round"
                vector-effect="non-scaling-stroke"
              />
            </g>
          </svg>
          <span
            :for={{share, words} <- @ticks}
            class={[
              "pointer-events-none absolute left-0 -translate-y-full pb-minor text-meta tabular-nums",
              quiet_class()
            ]}
            style={"top: #{Float.round((1 - share) * 100, 2)}%"}
          >
            {words}
          </span>
          <%!-- The latest figure, marked where the line ends. HTML, not SVG:
          a circle in a stretched drawing would be an oval. --%>
          <span
            :if={@latest}
            class="pointer-events-none absolute h-2.5 w-2.5 -translate-x-1/2 -translate-y-1/2 rounded-full bg-neutral-700 ring-2 ring-white dark:bg-neutral-200 dark:ring-brand-ink"
            style={"left: #{elem(@latest, 0)}%; top: #{elem(@latest, 1)}%"}
            aria-hidden="true"
          ></span>
          <p
            :if={@whole_shapes == []}
            class={["absolute inset-0 flex items-center justify-center text-body", quiet_class()]}
          >
            Not measured yet
          </p>
        </div>
        <div class={["flex justify-between pt-minor text-meta", quiet_class()]} aria-hidden="true">
          <span>30 min ago</span>
          <span>15 min ago</span>
          <span>Now</span>
        </div>
      </div>
      <dl :if={@legend != []} class="flex flex-wrap gap-x-major gap-y-near px-mid pt-mid">
        <div :for={{swatch, label, figure} <- @legend} class="flex items-center gap-near">
          <span
            :if={Enum.any?(@legend, &elem(&1, 0))}
            class={["h-2.5 w-2.5 flex-none rounded-sm", swatch_class(swatch)]}
            aria-hidden="true"
          ></span>
          <dt class={["text-meta", quiet_class()]}>{label}</dt>
          <dd class="text-meta font-semibold tabular-nums">{figure}</dd>
        </div>
      </dl>
    </section>
    """
  end

  defp swatch_class(:part), do: lamp_class(:live)
  defp swatch_class(:whole), do: "bg-neutral-400 dark:bg-neutral-500"
  defp swatch_class(:free), do: "bg-black/10 dark:bg-white/15"
  defp swatch_class(nil), do: "invisible"

  defp y_of(share), do: Float.round(@h - share * @h, 1)

  # Each run of points as `{line, area}` path data in the chart's box.
  defp shapes(points, end_at, top) do
    points
    |> runs(end_at)
    |> Enum.map(fn run ->
      xy = Enum.map(run, &xy(&1, end_at, top, @w, @h))
      {x0, _} = hd(xy)
      {xn, _} = List.last(xy)
      line = "M" <> Enum.map_join(xy, " L", fn {x, y} -> "#{x},#{y}" end)
      {line, "M#{x0},#{@h} L" <> String.slice(line, 1..-1//1) <> " L#{xn},#{@h} Z"}
    end)
  end

  # Runs of measured points in the window, no further apart than a few
  # reports. A run of one point is drawn a report wide so that it shows.
  defp runs(points, end_at) do
    start = end_at - @window

    points
    |> Enum.filter(fn {at, v} -> at >= start and is_number(v) end)
    |> Enum.chunk_while(
      [],
      fn {at, _} = p, acc ->
        case acc do
          [{last, _} | _] when at - last > @gap -> {:cont, Enum.reverse(acc), [p]}
          _ -> {:cont, [p | acc]}
        end
      end,
      fn
        [] -> {:cont, []}
        acc -> {:cont, Enum.reverse(acc), []}
      end
    )
    |> Enum.map(fn
      [{at, v}] -> [{at - 10_000, v}, {at, v}]
      run -> run
    end)
  end

  defp xy({at, v}, end_at, top, w, h) do
    x = max(at - (end_at - @window), 0) / @window * w
    y = h - min(v / top, 1.0) * h
    {Float.round(x / 1, 1), Float.round(y / 1, 1)}
  end

  # Where a point lies, in percent of the box across and down.
  defp point(p, end_at, top), do: xy(p, end_at, top, 100, 100)

  # --- what is using it ---

  attr :machine, :map, required: true, doc: "`Loopyard.Vitals.machine/1`, with `cpus` known"
  attr :agents, :list, required: true, doc: "`{name, path, Loopyard.Vitals.agent/1}`"
  attr :series, :map, required: true, doc: "`series/2`"

  @doc """
  What is using the machine: its agents with a process up, by CPU and by
  memory, each with its half hour, and then everything else on it.
  """
  def users(assigns) do
    up = for {_, _, %{now: true}} = row <- assigns.agents, do: row
    m = assigns.machine
    s = assigns.series

    rest = fn whole, part ->
      parts = Map.new(part)
      for {at, v} <- whole, do: {at, max(v - Map.get(parts, at, 0), 0)}
    end

    cpu_rest = if s.cpu_by == :cpu, do: rest.(s.cpu, s.cpu_agents), else: []
    mem_rest = rest.(s.mem, s.mem_agents)

    by_cpu =
      up
      |> Enum.sort_by(fn {_, _, a} -> -(a.cpu || 0) end)
      |> Enum.map(fn {name, path, a} ->
        %{
          name: name,
          path: path,
          value: a.cpu,
          figure: machine_share(a.cpu, m.cpus),
          note: core_share(a.cpu) && "#{core_share(a.cpu)} of a core",
          points: for(p <- a.history, do: {p.at, p.cpu})
        }
      end)

    by_mem =
      up
      |> Enum.sort_by(fn {_, _, a} -> -(a.rss_kb || 0) end)
      |> Enum.map(fn {name, path, a} ->
        %{
          name: name,
          path: path,
          value: a.rss_kb,
          figure: memory(a.rss_kb),
          note: a.procs && processes(a.procs),
          points: for(p <- a.history, do: {p.at, p.rss_kb})
        }
      end)

    assigns =
      assign(assigns,
        up: up,
        lists:
          for {label, id, rows, rest} <- [
                {"By CPU", "users-cpu", by_cpu,
                 cpu_rest != [] &&
                   %{
                     name: "Everything else",
                     figure: machine_share(elem(List.last(cpu_rest), 1), m.cpus),
                     note: "the system and other apps",
                     points: cpu_rest
                   }},
                {"By memory", "users-memory", by_mem,
                 mem_rest != [] &&
                   %{
                     name: "Everything else",
                     figure: memory(elem(List.last(mem_rest), 1)),
                     note: "the system and other apps",
                     points: mem_rest
                   }}
              ] do
            {label, id, rows, rest, rows |> Enum.flat_map(& &1.points) |> top_of()}
          end
      )

    ~H"""
    <div class="grid grid-cols-1 gap-x-major gap-y-major lg:grid-cols-2">
      <div
        :for={{label, id, rows, rest, top} <- @lists}
        :if={rows != [] or rest}
        id={id}
        class="min-w-0"
      >
        <h3 class="placard truncate px-mid pb-minor">{label}</h3>
        <div class={box_class()}>
          <.user
            :for={{row, rank} <- Enum.with_index(rows, 1)}
            row={row}
            rank={rank}
            end_at={@machine.at}
            top={top}
          />
          <.user :if={rest} row={rest} end_at={@machine.at} top={top_of(rest.points)} quiet />
        </div>
      </div>
    </div>
    <.note :if={@up == []} quiet class="px-mid pt-mid">No agent has a process up here.</.note>
    """
  end

  defp top_of(points), do: points |> Enum.map(&(elem(&1, 1) || 0)) |> Enum.max(fn -> 0 end)

  attr :id, :string, default: nil
  attr :rows, :list, required: true, doc: "`%{name:, note:, figure:, points: [{at, value}]}`"
  attr :end_at, :integer, required: true, doc: "the right edge, ms"

  @doc """
  Figures that are not shares of one whole, each with its own half hour
  as a line on its own scale (the wire's round trip, bytes, messages): the
  same rows as `users/1`, unranked.
  """
  def series_rows(assigns) do
    ~H"""
    <div id={@id} class={box_class()}>
      <.user
        :for={row <- @rows}
        row={row}
        end_at={@end_at}
        top={top_of(row.points)}
        unranked
      />
    </div>
    """
  end

  attr :row, :map, required: true
  attr :rank, :integer, default: nil
  attr :end_at, :integer, required: true
  attr :top, :any, required: true
  attr :quiet, :boolean, default: false, doc: "not an agent: everything else on the machine"
  attr :unranked, :boolean, default: false, doc: "in a list with no places: no place column"

  defp user(assigns) do
    assigns =
      assign(assigns,
        lines: assigns.row.points |> runs(assigns.end_at) |> Enum.map(&spark_line(&1, assigns)),
        class: [
          "grid min-h-14 items-center gap-x-mid px-mid py-near",
          if(assigns.unranked, do: "grid-cols-series", else: "grid-cols-ranked"),
          assigns.quiet && "border-t border-black/5 dark:border-white/10"
        ]
      )

    ~H"""
    <.link
      :if={@row[:path]}
      navigate={@row.path}
      class={[@class, "focus-ring", hover_class()]}
    >
      <.user_parts row={@row} rank={@rank} lines={@lines} quiet={@quiet} unranked={@unranked} />
    </.link>
    <div :if={!@row[:path]} class={@class}>
      <.user_parts row={@row} rank={@rank} lines={@lines} quiet={@quiet} unranked={@unranked} />
    </div>
    """
  end

  defp user_parts(assigns) do
    ~H"""
    <span :if={!@unranked} class={["text-meta tabular-nums", quiet_class()]}>{@rank}</span>
    <span class="min-w-0">
      <span class={["block truncate text-body", @quiet && soft_class()]}>{@row.name}</span>
      <span :if={@row.note} class={["block truncate text-meta", quiet_class()]}>{@row.note}</span>
    </span>
    <svg
      viewBox="0 0 100 24"
      preserveAspectRatio="none"
      class={[
        "h-6 w-16 overflow-visible md:w-24",
        if(@quiet, do: "text-neutral-400 dark:text-neutral-500", else: tone_class(:live))
      ]}
      aria-hidden="true"
    >
      <polyline
        :for={line <- @lines}
        points={line}
        fill="none"
        stroke="currentColor"
        stroke-width="1.5"
        stroke-linejoin="round"
        stroke-linecap="round"
        vector-effect="non-scaling-stroke"
      />
    </svg>
    <span class="text-right text-body font-semibold tabular-nums">{@row.figure || "–"}</span>
    """
  end

  defp spark_line(run, %{end_at: end_at, top: top}) do
    top = if top > 0, do: top, else: 1

    Enum.map_join(run, " ", fn p ->
      {x, y} = xy(p, end_at, top, 100, 22)
      "#{x},#{y + 1}"
    end)
  end

  # --- words ---

  @doc "An agent's share of one core, as `12%`, or nil."
  def core_share(cpu) when is_number(cpu), do: "#{round(cpu)}%"
  def core_share(_), do: nil

  @doc "CPU in percent of one core as a share of the whole machine: `34%`, `1.2%`, or nil."
  def machine_share(cpu, cpus) when is_number(cpu) and is_integer(cpus) and cpus > 0 do
    case cpu / cpus do
      share when share >= 0.05 and share < 9.95 -> "#{Float.round(share, 1)}%"
      share -> "#{round(share)}%"
    end
  end

  def machine_share(cpu, _cpus), do: core_share(cpu)

  @doc "A disk's size given in kB, as its maker says it: `1 TB`, `388 GB`."
  def storage(kb) when is_integer(kb) and kb > 0 do
    bytes = kb * 1024

    cond do
      bytes >= 999_500_000_000 -> trim("#{Float.round(bytes / 1.0e12, 1)}") <> " TB"
      bytes >= 1.0e9 -> "#{round(bytes / 1.0e9)} GB"
      true -> "#{round(bytes / 1.0e6)} MB"
    end
  end

  def storage(_), do: nil

  defp trim(number), do: String.replace_suffix(number, ".0", "")

  @doc "Memory as a machine's maker says it, whole where it is: `64 GB`, `12.5 GB`."
  def round_memory(kb), do: kb |> memory() |> then(&(&1 && String.replace(&1, ".0 ", " ")))

  @doc "How long a machine has been up, from seconds: `40 min`, `5 h`, `3 days`."
  def uptime(seconds) when is_integer(seconds) do
    case max(seconds, 0) do
      s when s < 3_600 -> "#{max(div(s, 60), 1)} min"
      s when s < 172_800 -> "#{div(s, 3_600)} h"
      s -> "#{div(s, 86_400)} days"
    end
  end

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
