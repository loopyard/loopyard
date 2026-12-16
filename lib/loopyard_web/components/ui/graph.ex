defmodule LoopyardWeb.UI.Graph do
  @moduledoc """
  The small graphs, one set for the whole app: a fill (how much of a thing
  is used, one rounded bar) and a spark (readings over time, bars side by
  side a hair apart, filling whatever width they are given). Both come in
  the brand's ink and are drawn one of two ways:

    * `look={:calm}`, where a person is at work (an agent's page): grey,
      and in colour only under a pointer resting on the graph or on the row
      it is in (`graph-host`). A graph whose `tone` is exceptional (`:warn`,
      `:bad`) is in its colour always: that is what colour is for.
    * `look={:vivid}`, where a person looks over many things at once (the
      rail, the accounts): in colour, and nothing changes under a pointer.
    * `look={:still}`, a spark of what has stopped: grey, so colour is left
      to what is going now.

  The heights and fills are the server's; nothing here moves on its own.
  """
  use Phoenix.Component

  import LoopyardWeb.UI.Look, only: [lamp_class: 1, quiet_class: 0]

  @exceptional [:warn, :bad]

  attr :used, :any, required: true, doc: "how full, 0 to 1; nil leaves the track empty"
  attr :tone, :atom, default: nil, doc: "only when exceptional: `:warn` or `:bad`"
  attr :look, :atom, default: :calm, values: [:calm, :vivid]
  attr :label, :string, required: true, doc: "what it measures, for a reader"
  attr :class, :any, default: nil, doc: "where it sits and how wide: never its look"
  attr :rest, :global

  @doc "How much of a thing is used: one rounded bar on its track."
  def fill(assigns) do
    assigns = assign(assigns, percent: assigns.used && round(min(max(assigns.used, 0), 1) * 100))

    ~H"""
    <span
      class={[
        "block h-1.5 overflow-hidden rounded-full bg-black/10 dark:bg-white/15",
        calm(@look, @tone),
        @class
      ]}
      role="meter"
      aria-label={@label}
      aria-valuemin="0"
      aria-valuemax="100"
      aria-valuenow={@percent}
      {@rest}
    >
      <span
        :if={@percent && @percent > 0}
        class={["block h-full min-w-1.5 rounded-full", ink(@tone, @look)]}
        style={"width: #{@percent}%"}
      ></span>
    </span>
    """
  end

  attr :bars, :list,
    required: true,
    doc: "heights 0 to 1, oldest first; or `%{h: 0 to 1, title: words}` to name each"

  attr :tone, :atom, default: nil, doc: "only when exceptional: `:warn` or `:bad`"
  attr :look, :atom, default: :calm, values: [:calm, :vivid, :still]

  attr :live, :boolean,
    default: false,
    doc: "the newest bar breathes, never too low to see: it is still going"

  attr :label, :string, default: nil, doc: "what it shows, for a reader; none: it is decoration"
  attr :class, :any, default: "h-4 w-full", doc: "its size: never its look"
  attr :rest, :global

  @doc """
  Readings over time, oldest at the left and now at the right, as every
  spark line and chart reads: a bar each, side by side a hair apart, as
  many as are given across whatever width there is, each rising from the
  baseline as far as its reading. A bar with nothing is a stub in the
  track's shade.
  """
  def spark(assigns) do
    # Not reversed to read "newest first" beside words (tried Dec 10 2026):
    # time runs left to right in every chart people know, and the axis
    # labels ("7 days ago", "Now") say so.
    bars = Enum.map(assigns.bars, fn b -> if is_map(b), do: b, else: %{h: b, title: nil} end)

    assigns = assign(assigns, bars: bars, count: length(bars))

    ~H"""
    <span
      class={["flex items-end gap-px", calm(@look, @tone), @class]}
      role={@label && "img"}
      aria-label={@label}
      aria-hidden={!@label && "true"}
      {@rest}
    >
      <span
        :for={{bar, i} <- Enum.with_index(@bars)}
        title={bar.title}
        class={[
          "min-w-0 flex-1 rounded-[1px]",
          if((bar.h || 0) > 0 or (@live and i == @count - 1),
            do: ink(@tone, @look),
            else: "bg-black/10 dark:bg-white/15"
          ),
          (@live and i == @count - 1) && "activity-now"
        ]}
        style={"height: max(#{if @live and i == @count - 1, do: "30%", else: "2px"}, #{Float.round(min(max((bar.h || 0) * 1.0, 0.0), 1.0) * 100, 1)}%)"}
      ></span>
    </span>
    """
  end

  attr :bars, :list,
    required: true,
    doc: "`%{h: 0 to 1, title: words}`, oldest first, the newest ending now"

  attr :peak, :string, default: nil, doc: "the tallest bar's figure, written over it"
  attr :from, :string, required: true, doc: "when the first bar starts, in words"
  attr :to, :string, default: "Now"
  attr :every, :integer, default: nil, doc: "a tick on the baseline every so many bars, from now"
  attr :tone, :atom, default: nil, doc: "only when exceptional: `:warn` or `:bad`"
  attr :label, :string, required: true, doc: "what it shows, for a reader"
  attr :class, :any, default: nil, doc: "where it sits: it is always as wide as its column"
  attr :rest, :global

  @doc """
  A stretch of time as a chart across its column's whole width: a bar for
  each reading, side by side, rising from one hairline as far as it went,
  against the tallest, whose figure is written over it so the heights have
  a scale. A reading of nothing is the hairline alone. Under it, when it
  starts and now; on the hairline a tick between days. Each bar says its
  stretch and figure to a pointer resting anywhere in its column.
  """
  def timeline(assigns) do
    bars =
      Enum.map(assigns.bars, fn bar ->
        h = min(max((bar.h || 0) * 1.0, 0.0), 1.0)
        %{bar | h: Float.round(h * 100, 1)}
      end)

    count = length(bars)
    top = bars |> Enum.with_index() |> Enum.max_by(fn {b, i} -> {b.h, i} end, fn -> nil end)
    peak_at = top && elem(top, 0).h > 0 && elem(top, 1)

    ticks =
      if assigns.every && count > 0,
        do: for(k <- (count - assigns.every)..1//-assigns.every, k > 0, do: k / count),
        else: []

    assigns =
      assign(assigns,
        bars: bars,
        count: count,
        peak_at: assigns.peak && peak_at,
        ticks: ticks
      )

    ~H"""
    <div class={["w-full", @class]} role="img" aria-label={@label} {@rest}>
      <%!-- The tallest bar's figure, over it: from its left edge when it is
      in the left half, else to its right edge, so it never runs off. --%>
      <p
        :if={@peak_at}
        aria-hidden="true"
        class={[
          "flex pb-minor text-meta tabular-nums leading-none",
          quiet_class(),
          @peak_at < @count / 2 && "justify-start",
          @peak_at >= @count / 2 && "justify-end"
        ]}
        style={
          if @peak_at < @count / 2,
            do: "padding-left: #{at(@peak_at, @count)}",
            else: "padding-right: #{at(@count - @peak_at - 1, @count)}"
        }
      >
        {@peak}
      </p>
      <div class="flex h-10 items-end gap-minor md:h-12" aria-hidden="true">
        <span
          :for={bar <- @bars}
          title={bar.title}
          class="flex h-full min-w-0 flex-1 items-end justify-center"
        >
          <span
            :if={bar.h > 0}
            class={["w-full max-w-6 rounded-t-sm", ink(@tone, :vivid)]}
            style={"height: max(2px, #{bar.h}%)"}
          ></span>
        </span>
      </div>
      <div class="relative h-px bg-black/15 dark:bg-white/20" aria-hidden="true">
        <span
          :for={x <- @ticks}
          class="absolute top-0 h-1 w-px bg-black/15 dark:bg-white/20"
          style={"left: calc(#{at_fraction(x)} - 1px)"}
        ></span>
      </div>
      <p class={["flex justify-between pt-minor text-meta", quiet_class()]} aria-hidden="true">
        <span>{@from}</span><span>{@to}</span>
      </p>
    </div>
    """
  end

  @doc """
  An account's own shade of the brand's ink, by its place in the list: the
  same on every graph that splits the week by account, so a slice of the
  bar and a layer of the stacked spark are known as one account's without
  a key.
  """
  def shade(0), do: "bg-brand-iris dark:bg-brand-iris-bright"
  def shade(1), do: "bg-brand-iris/70 dark:bg-brand-iris-bright/70"
  def shade(2), do: "bg-brand-iris/45 dark:bg-brand-iris-bright/45"
  def shade(3), do: "bg-brand-iris/25 dark:bg-brand-iris-bright/25"
  def shade(:rest), do: "bg-neutral-400/60 dark:bg-neutral-500/60"
  def shade(n), do: shade(rem(n, 4))

  @doc """
  An account's limits as they are shown wherever its use is: the week, the
  5 hours, then any a model has of its own (a new model's week), each
  `%{name, used, resets_at}`. The credit past the plan is not one of them.
  Rings and bars draw them in this order, outermost and topmost first.
  """
  def limits(windows) do
    windows
    |> Enum.reject(&(&1.name == "seven_day_overage_included" or not is_number(&1.used)))
    |> Enum.sort_by(fn w ->
      case w.name do
        "seven_day" -> {0, ""}
        "five_hour" -> {1, ""}
        name -> {2, name}
      end
    end)
  end

  @doc """
  The colour of a kind of limit, the same in every ring and bar, so one is
  told from another before anything is read: the week iris, the 5 hours
  sky, a model's own week fuchsia, a model's own 5 hours teal. Nearly
  spent it is amber, and spent red, whichever it is. `:stroke` for a ring,
  `:fill` for a bar or a swatch.
  """
  def limit_color(name, used, kind \\ :fill)

  def limit_color(_name, used, kind) when is_number(used) and used >= 1,
    do:
      pick(
        kind,
        "stroke-brand-rose dark:stroke-brand-rose-bright",
        "bg-brand-rose dark:bg-brand-rose-bright"
      )

  def limit_color(_name, used, kind) when is_number(used) and used >= 0.9,
    do:
      pick(
        kind,
        "stroke-brand-amber dark:stroke-brand-amber-bright",
        "bg-brand-amber dark:bg-brand-amber-bright"
      )

  def limit_color("seven_day", _used, kind),
    do:
      pick(
        kind,
        "stroke-brand-iris dark:stroke-brand-iris-bright",
        "bg-brand-iris dark:bg-brand-iris-bright"
      )

  def limit_color("five_hour", _used, kind),
    do: pick(kind, "stroke-sky-500 dark:stroke-sky-400", "bg-sky-500 dark:bg-sky-400")

  def limit_color("five_hour_" <> _, _used, kind),
    do: pick(kind, "stroke-teal-500 dark:stroke-teal-400", "bg-teal-500 dark:bg-teal-400")

  def limit_color(_name, _used, kind),
    do:
      pick(
        kind,
        "stroke-fuchsia-500 dark:stroke-fuchsia-400",
        "bg-fuchsia-500 dark:bg-fuchsia-400"
      )

  attr :name, :string, required: true, doc: "the limit's name: its colour"
  attr :used, :any, required: true, doc: "0 to 1"
  attr :label, :string, required: true
  attr :class, :any, default: "h-1.5"

  @doc "One limit as a bar in its colour (`limit_color/3`), filled as far as is used."
  def limit_bar(assigns) do
    assigns = assign(assigns, pct: Float.round(min(max(assigns.used || 0, 0), 1) * 100.0, 1))

    ~H"""
    <span
      role="meter"
      aria-label={@label}
      aria-valuenow={round(@pct)}
      aria-valuemin="0"
      aria-valuemax="100"
      class={["block w-full overflow-hidden rounded-full bg-black/10 dark:bg-white/15", @class]}
    >
      <span class={["block h-full rounded-full", limit_color(@name, @used)]} style={"width: #{@pct}%"}></span>
    </span>
    """
  end

  defp pick(:stroke, stroke, _fill), do: stroke
  defp pick(_kind, _stroke, fill), do: fill

  @doc "The shades on a coloured card: white, thinning."
  def white_shade(0), do: "bg-white"
  def white_shade(1), do: "bg-white/70"
  def white_shade(2), do: "bg-white/45"
  def white_shade(3), do: "bg-white/30"
  def white_shade(:rest), do: "bg-white/15"
  def white_shade(n), do: white_shade(rem(n, 4))

  @doc "The same shade as a line's ink, for rings."
  def stroke_shade(0), do: "stroke-brand-iris dark:stroke-brand-iris-bright"
  def stroke_shade(1), do: "stroke-brand-iris/70 dark:stroke-brand-iris-bright/70"
  def stroke_shade(2), do: "stroke-brand-iris/45 dark:stroke-brand-iris-bright/45"
  def stroke_shade(3), do: "stroke-brand-iris/25 dark:stroke-brand-iris-bright/25"
  def stroke_shade(n), do: stroke_shade(rem(n, 4))

  attr :series, :list,
    required: true,
    doc: "one list of readings per account, oldest first, all the same length"

  attr :names, :list, default: [], doc: "each series' name, for a pointer resting on a bar"

  attr :keys, :list,
    default: nil,
    doc: "each series' shade (`shade/1`): by default its place in the list"

  attr :label, :string, required: true
  attr :class, :any, default: "h-5 w-full"
  attr :on_colour, :boolean, default: false, doc: "drawn on a coloured card: white shades"

  @doc """
  All the inference at once: a bar for each stretch of time, now at the
  right as `spark/1` draws, each stacked from every account's share in its
  own shade, all against the busiest stretch. Nothing moves on its own.
  """
  def stack_spark(assigns) do
    columns =
      case assigns.series do
        [] -> []
        series -> series |> Enum.zip() |> Enum.map(&Tuple.to_list/1)
      end

    peak = columns |> Enum.map(&Enum.sum/1) |> Enum.max(fn -> 0 end)

    assigns =
      assign(assigns,
        columns:
          Enum.map(columns, fn col ->
            col
            |> Enum.with_index()
            |> Enum.map(fn {v, i} -> {i, if(peak > 0, do: v / peak, else: 0)} end)
          end)
      )

    ~H"""
    <span class={["flex items-end gap-px", @class]} role="img" aria-label={@label}>
      <span
        :for={col <- @columns}
        class="flex h-full min-w-0 flex-1 flex-col-reverse overflow-hidden rounded-[1px]"
      >
        <span
          :if={Enum.all?(col, fn {_, h} -> h <= 0 end)}
          class={[
            "block h-[2px] flex-none",
            if(@on_colour, do: "bg-white/20", else: "bg-black/10 dark:bg-white/15")
          ]}
        ></span>
        <span
          :for={{i, h} <- col}
          :if={h > 0}
          title={Enum.at(@names, i)}
          class={[
            "block flex-none",
            (@on_colour && white_shade(if(@keys, do: Enum.at(@keys, i), else: i))) ||
              shade(if(@keys, do: Enum.at(@keys, i), else: i))
          ]}
          style={"height: #{Float.round(h * 100, 1)}%"}
        ></span>
      </span>
    </span>
    """
  end

  # Where the `i`th of `n` bars starts across a row of them 2px apart
  # (`gap-minor`): exact at any width, without measuring it.
  defp at(i, n), do: at_fraction(i / n)
  defp at_fraction(f), do: "calc((100% + 2px) * #{Float.round(f * 1.0, 4)})"

  # The brand's ink, or the exception's colour.
  attr :arcs, :list,
    required: true,
    doc: "`{length out of 100, stroke class}`, laid end to end clockwise from the top"

  attr :r, :any, default: 15, doc: "the radius, in a 36-unit square"
  attr :width, :any, default: 4, doc: "the line's width, in the same units"
  attr :track, :any, default: "stroke-black/10 dark:stroke-white/15"
  attr :round, :boolean, default: false, doc: "round ends (one arc alone)"
  attr :class, :any, default: nil, doc: "its size and place"
  attr :rest, :global
  slot :inner_block, doc: "in the hole, centred"

  @doc """
  A ring: its track, and arcs along it. The one drawing under every ring
  (the week on Home, an account's week, the mark atop the agents); each
  says what its arcs are.
  """
  def donut(assigns) do
    {arcs, _} =
      Enum.map_reduce(assigns.arcs, 0.0, fn {len, class}, at ->
        {%{at: at, len: len, class: class}, at + len}
      end)

    assigns = assign(assigns, drawn: Enum.filter(arcs, &(&1.len > 0)))

    ~H"""
    <span class={["relative flex flex-none items-center justify-center", @class]} {@rest}>
      <svg
        viewBox="0 0 36 36"
        class="absolute inset-0 h-full w-full -rotate-90"
        fill="none"
        aria-hidden="true"
      >
        <circle cx="18" cy="18" r={@r} stroke-width={@width} class={@track} />
        <circle
          :for={arc <- @drawn}
          cx="18"
          cy="18"
          r={@r}
          stroke-width={@width}
          stroke-linecap={@round && "round"}
          pathLength="100"
          stroke-dasharray={"#{Float.round(arc.len * 1.0, 2)} 100"}
          stroke-dashoffset={arc.at > 0 && -Float.round(arc.at, 2)}
          class={arc.class}
        />
      </svg>
      {render_slot(@inner_block)}
    </span>
    """
  end

  @doc """
  Equal slices of a ring, one a part, each drawn as far as that part is
  used (0 to 1): `{used, stroke class}` in, `donut` arcs out.
  """
  def slices(parts) do
    n = max(length(parts), 1)
    Enum.map(parts, fn {used, class} -> {min(max(used || 0, 0), 1) / n * 100, class} end)
  end

  defp ink(tone, _look) when tone in @exceptional, do: lamp_class(tone)
  defp ink(_tone, :still), do: "bg-neutral-400 dark:bg-neutral-500"
  defp ink(_tone, _look), do: lamp_class(:live)

  # Calm is grey until a pointer rests on it (app.css `.graph-calm`); an
  # exception is never greyed.
  defp calm(:calm, tone) when tone not in @exceptional, do: "graph-calm"
  defp calm(_look, _tone), do: nil
end
