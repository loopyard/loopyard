defmodule LoopyardWeb.UI.Home do
  @moduledoc """
  Home: each thing Loopyard has, drawn so it is known at a glance, and each
  leading to the whole of it. The agents as a field of pills, inference as a
  ring for each account, a machine as a chip with its cores lit as they
  work, and how this Loopyard is reached: remote access, your devices, the
  ports. Not boxes: each has a shape of its own, under a heading that opens
  its page.
  """
  use Phoenix.Component
  use LoopyardWeb, :verified_routes

  import LoopyardWeb.UI.Look
  import LoopyardWeb.UI.Words
  import LoopyardWeb.UI.Graph
  import LoopyardWeb.UI.Vitals, only: [storage: 1]

  import LoopyardWeb.UI.Display,
    only: [
      line_icon: 1,
      busy_tone: 1,
      week_used_share: 1,
      app_icon: 1,
      app_store_badge: 1
    ]

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :to, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  @doc "One thing on Home: its name, which opens its page, then its picture."
  def home_section(assigns) do
    ~H"""
    <section id={@id} class={["min-w-0", @class]}>
      <%!-- The heading is the way in, its › right after it, as a
      section's is in the system's own apps. --%>
      <h2 class="mb-mid px-mid">
        <.link
          navigate={@to}
          data-shell="push"
          class="focus-ring group inline-flex items-baseline gap-minor text-lead font-semibold"
        >
          {@label}
          <span
            class={[quiet_class(), "group-hover:text-neutral-900 dark:group-hover:text-neutral-100"]}
            aria-hidden="true"
          >
            ›
          </span>
        </.link>
      </h2>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :fleet, :map, required: true
  attr :remote, :any, required: true
  attr :through?, :boolean, default: false, doc: "whether this page came through the relay"
  attr :device, :any, default: nil, doc: "the device in hand"
  attr :ports, :integer, default: 0

  @doc """
  The fleet at a glance, as the system's apps lead their home: a row of
  large cards, each a picture in colour of one part of it, its name and
  one figure over it, the whole card the way in. On a phone they slide.
  """
  def home_cards(assigns) do
    agents = assigns.fleet.agents
    tone = fn row -> row.status |> status_words() |> elem(1) end
    busy = agents |> Enum.filter(&(&1.spent.day > 0)) |> Enum.sort_by(&(-&1.spent.day))
    {top, rest} = Enum.split(busy, 4)

    series =
      Enum.map(top, & &1.hours) ++
        if(rest != [], do: [rest |> Enum.map(& &1.hours) |> sum_hours()], else: [])

    rows = assigns.fleet.accounts

    rings =
      for {row, i} <- Enum.with_index(rows) do
        week = Enum.find(row.windows, &(&1.name == "seven_day"))
        %{name: row.account.name, used: week && week.used, i: i}
      end

    pool = pool(assigns.fleet.machines)

    assigns =
      assign(assigns,
        working: Enum.count(agents, &(tone.(&1) == :live)),
        asking: Enum.count(agents, &(tone.(&1) == :ask)),
        all: length(agents),
        series: series,
        keys: Enum.to_list(0..(length(top) - 1)//1) ++ if(rest != [], do: [:rest], else: []),
        leader: List.first(top),
        week: week_used_share(Enum.map(rows, & &1.account)),
        rings: rings,
        resets:
          rows
          |> Enum.flat_map(fn row -> Enum.filter(row.windows, &(&1.name == "seven_day")) end)
          |> Enum.map(& &1.resets_at)
          |> Enum.filter(&is_integer/1)
          |> Enum.min(fn -> nil end)
          |> until(),
        pool: pool,
        # The machine whose disk is lowest, when it is low: agents stall
        # when a disk fills, so it takes the card over.
        short:
          assigns.fleet.machines
          |> Enum.map(fn m ->
            {m.machine.name || m.machine.id, disk(Loopyard.Vitals.machine(m.machine.id) || %{})}
          end)
          |> Enum.filter(fn {_, d} -> d && d.tone end)
          |> Enum.sort_by(fn {_, d} -> d.free_kb end)
          |> List.first(),
        machines: length(assigns.fleet.machines),
        # How the device in hand is connected now, in the words its own
        # page uses: by how this page came, else by where it came from.
        route:
          if(assigns.through?,
            do: "Through the relay",
            else:
              case assigns.device && LoopyardWeb.UI.Devices.route(assigns.device) do
                {_, words} -> words
                _ -> "Direct"
              end
          )
      )

    ~H"""
    <div
      id="home-cards"
      class="-mx-mid flex snap-x snap-mandatory scroll-px-6 gap-mid overflow-x-auto px-major pb-near md:mx-0 md:grid md:grid-cols-2 md:overflow-visible md:px-mid xl:grid-cols-4"
    >
      <%!-- First, and the same number as the badge atop the column: the
      week's inference used, the anchor everything else is read against. --%>
      <.big_card
        id="card-inference"
        to={~p"/inference"}
        eyebrow="Inference this week"
        title={if @week, do: "#{percent_text(@week)}% used", else: "Not read yet"}
        class="bg-gradient-to-br from-fuchsia-600 via-purple-700 to-violet-950"
      >
        <.burn_ring rings={@rings} week={@week} />
        <:foot>
          {length(@rings)} {if length(@rings) == 1, do: "account", else: "accounts"}<span :if={
            @resets
          }> · next reset {@resets}</span>
        </:foot>
      </.big_card>
      <.big_card
        id="card-activity"
        to={~p"/activity"}
        eyebrow="Last 24 hours"
        title={"#{@working} working" <> if(@asking > 0, do: " · #{@asking} need you", else: "")}
        class="bg-gradient-to-br from-violet-500 via-brand-iris to-indigo-900"
      >
        <.stack_spark
          :if={@series != []}
          series={@series}
          keys={@keys}
          on_colour
          label="What the agents did over the last 24 hours, hour by hour"
          class="h-28 w-full"
        />
        <p :if={@series == []} class="text-lead text-white/70">All quiet today.</p>
        <:foot>
          {spent_text(@fleet, :day)}<span :if={@leader}> · most by {@leader.agent.name}</span>
        </:foot>
      </.big_card>
      <.big_card
        id="card-machines"
        to={~p"/machines"}
        eyebrow={
          case @short && elem(@short, 1).tone do
            :bad -> "Disk almost full"
            :warn -> "Disk running low"
            _ -> "Machines"
          end
        }
        title={if @machines == 1, do: "1 machine", else: "#{@machines} machines"}
        class={
          case @short && elem(@short, 1).tone do
            :bad -> "bg-gradient-to-br from-rose-500 via-red-700 to-red-950"
            :warn -> "bg-gradient-to-br from-amber-500 via-orange-700 to-orange-950"
            _ -> "bg-gradient-to-br from-neutral-700 via-neutral-800 to-neutral-950"
          end
        }
      >
        <span :if={@pool.on > 0} class="block space-y-mid">
          <.card_bar label="CPU" pooled={@pool.cpu} />
          <.card_bar label="Memory" pooled={@pool.mem} />
          <.card_bar label="Disk" pooled={@pool.disk} />
        </span>
        <span :if={@pool.on == 0 and @machines > 0} class="text-lead text-white/70">Offline</span>
        <:foot :if={@short}>On {elem(@short, 0)} · agents stop when it fills</:foot>
      </.big_card>
      <%!-- The device in hand and how it reaches this Loopyard now: in
      colour only when it is away, through the relay, under its lock. --%>
      <.big_card
        id="card-device"
        to={if @device, do: ~p"/devices/#{@device.id}", else: ~p"/devices"}
        eyebrow="This device"
        title={@route}
        class={
          if(@through?,
            do: "bg-gradient-to-br from-emerald-500 via-teal-700 to-cyan-950",
            else: "bg-gradient-to-br from-slate-500 via-slate-700 to-slate-900"
          )
        }
      >
        <span class="flex items-end gap-near">
          <.line_icon
            name={LoopyardWeb.UI.Devices.icon(@device)}
            class="h-20 w-20 text-white/90"
            weight="1.1"
          />
          <.line_icon :if={@through?} name={:lock} class="h-8 w-8 text-white/90" weight="1.5" />
        </span>
        <:foot :if={@device}>{short_device(@device.name)}</:foot>
      </.big_card>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :pooled, :any, required: true, doc: "`%{share, parts: [%{share, i, tone}]}`, or nil"

  # One resource across every machine on a coloured card: its name and the
  # pooled share, then a thick bar, each machine its own segment in its own
  # white, as the inference ring has each account; a filling disk's in
  # amber or red.
  defp card_bar(assigns) do
    assigns = assign(assigns, share: assigns.pooled && assigns.pooled.share)

    ~H"""
    <span class="block" role="meter" aria-label={@label} aria-valuenow={@share && round(@share * 100)}>
      <span class="flex justify-between text-meta">
        <span class="text-white/80">{@label}</span>
        <span class="font-semibold tabular-nums">{if @share, do: "#{round(@share * 100)}%", else: "–"}</span>
      </span>
      <span class="mt-minor flex h-2.5 gap-minor overflow-hidden rounded-full bg-white/20">
        <span
          :for={part <- (@pooled && @pooled.parts) || []}
          class={[
            "block h-full flex-none",
            case part.tone do
              :bad -> "bg-rose-200"
              :warn -> "bg-amber-200"
              _ -> white_shade(part.i)
            end
          ]}
          style={"width: #{Float.round(min(max(part.share, 0), 1) * 100.0, 1)}%"}
        ></span>
      </span>
    </span>
    """
  end

  @doc """
  Every machine's CPU, memory and disk pooled: for each, the share used of
  all of it together, and each machine's used part as a share of that whole,
  in the machines' order. `on` counts the machines that have reported.
  """
  def pool(machines) do
    rows =
      for {m, i} <- Enum.with_index(machines),
          m.attached,
          v = Loopyard.Vitals.machine(m.machine.id),
          is_map(v),
          do: {v, i}

    cpu =
      for {v, i} <- rows, is_integer(v[:cpus]) and v[:cpus] > 0, is_number(v[:cpu]) do
        {min(v.cpu / 100, v.cpus), v.cpus, i, nil}
      end

    mem =
      for {v, i} <- rows, is_number(v[:mem_used_kb]), is_number(v[:mem_total_kb]) do
        {v.mem_used_kb, v.mem_total_kb, i, nil}
      end

    disk =
      for {v, i} <- rows, d = disk(v), d != nil do
        {d.total_kb - d.free_kb, d.total_kb, i, d.tone}
      end

    %{on: length(rows), cpu: pooled(cpu), mem: pooled(mem), disk: pooled(disk)}
  end

  defp pooled(parts) do
    total = parts |> Enum.map(&elem(&1, 1)) |> Enum.sum()

    if total > 0 do
      %{
        share: (parts |> Enum.map(&elem(&1, 0)) |> Enum.sum()) / total,
        parts: for({used, _, i, tone} <- parts, do: %{share: used / total, i: i, tone: tone})
      }
    end
  end

  @doc """
  A machine's disk from its vitals: how full, what is free, and a tone when
  little is left (`Loopyard.Vitals.disk_tone/1`).
  """
  def disk(%{disk_total_kb: total, disk_free_kb: free} = v)
      when is_integer(total) and total > 0 and is_integer(free) do
    %{
      total_kb: total,
      free_kb: free,
      used: Loopyard.Vitals.disk_used(v),
      tone: Loopyard.Vitals.disk_tone(v)
    }
  end

  def disk(_), do: nil

  attr :id, :string, required: true
  attr :to, :string, required: true
  attr :eyebrow, :string, required: true
  attr :title, :string, required: true
  attr :class, :any, required: true
  slot :inner_block, required: true
  slot :foot

  # One large card: what it is, small; one line, large; its picture; a line
  # under it. White on its colour; the whole card leads in.
  defp big_card(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@to}
      data-shell="push"
      class={[
        "focus-ring group relative flex h-80 basis-4/5 flex-none snap-start flex-col overflow-hidden rounded-2xl p-major text-white shadow-lg shadow-black/10 transition-transform hover:-translate-y-0.5 md:basis-auto",
        @class
      ]}
    >
      <span class="text-meta font-semibold uppercase tracking-wide text-white/70">{@eyebrow}</span>
      <span class="mt-minor text-title font-semibold leading-tight">{@title}</span>
      <span class="mt-auto pt-mid">{render_slot(@inner_block)}</span>
      <span :if={@foot != []} class="mt-mid truncate text-meta text-white/80">{render_slot(@foot)}</span>
    </.link>
    """
  end

  attr :rings, :list, required: true, doc: "`%{used, i}`, an account each"
  attr :week, :any, required: true, doc: "the week used across them, 0 to 1"

  # All the inference as one ring on a coloured card: each account an equal
  # share of it, its used part in its white shade, the used parts first, so
  # what is left is the open track; what is used, in words, inside.
  defp burn_ring(assigns) do
    ~H"""
    <.donut
      arcs={
        slices(
          for r <- @rings,
              do: {r.used, if(quota_tone(r.used), do: "stroke-amber-300", else: white_stroke(r.i))}
        )
      }
      track="stroke-white/20"
      class="h-32 w-32"
    >
      <span class="absolute inset-0 flex flex-col items-center justify-center leading-tight">
        <span class="text-title font-semibold tabular-nums">
          {if @week, do: "#{percent_text(@week)}%", else: "–"}
        </span>
        <span class="text-meta text-white/70">used</span>
      </span>
    </.donut>
    """
  end

  defp white_stroke(i) do
    case rem(i, 4) do
      0 -> "stroke-white"
      1 -> "stroke-white/70"
      2 -> "stroke-white/45"
      _ -> "stroke-white/30"
    end
  end

  attr :fleet, :map, required: true
  attr :now, :integer, default: nil, doc: "unix seconds; now when not given"

  @doc """
  Spend by account over the past week and reset times over the week ahead.
  The account rows below the chart serve as its key.
  """
  def inference_week(assigns) do
    now = assigns.now || System.system_time(:second)
    rows = assigns.fleet.accounts
    used = week_used_share(Enum.map(rows, & &1.account))
    marks = for {row, i} <- Enum.with_index(rows), m = reset_mark(row, i, now), do: m
    tokens = assigns.fleet.spent[:tokens_week] || 0
    with_spend = for {row, i} <- Enum.with_index(rows), (row[:trend] || []) != [], do: {row, i}

    assigns =
      assign(assigns,
        said:
          cond do
            used -> "#{percent_text(used)}% used"
            tokens > 0 -> "#{count(tokens)} tokens"
            true -> "Not read yet"
          end,
        usage:
          if(used || tokens == 0,
            do: spent_text(assigns.fleet, :week),
            else: api_cost(assigns.fleet.spent, :week) || "No estimate"
          ),
        count: length(rows),
        series: Enum.map(with_spend, fn {row, _} -> Enum.map(row.trend, & &1.usd) end),
        keys: Enum.map(with_spend, &elem(&1, 1)),
        names: Enum.map(with_spend, fn {row, _} -> row.account.name end),
        marks: marks
      )

    ~H"""
    <section id="accounts-week" class="mx-mid mb-major" aria-labelledby="accounts-week-title">
      <%!-- Home's first card, said again where it leads: the same words
      over the same figure. --%>
      <p class={["text-meta font-medium", quiet_class()]}>Inference this week</p>
      <h2 id="accounts-week-title" class="text-hero font-semibold tabular-nums">{@said}</h2>
      <p class={["text-meta", quiet_class()]}>
        {@count} {if @count == 1, do: "account", else: "accounts"} · {@usage}
        <span class="whitespace-nowrap">in 7 days</span>
      </p>
      <p class={["text-meta", quiet_class()]}>
        API estimates use Claude’s reported cost and standard short-context rates for Codex.
      </p>
      <div class={["mt-major flex justify-between text-meta font-medium", quiet_class()]}>
        <span>Estimated API cost</span>
        <span>Weekly resets</span>
      </div>
      <.week_chart
        series={@series}
        keys={@keys}
        names={@names}
        marks={@marks}
        label="Estimated API cost by account over the last 7 days, six hours a bar"
        class="mt-near h-24"
        axis
      />
    </section>
    """
  end

  # Where an account's week starts again, when that is within the seven
  # days the chart draws ahead: how far across the half ahead, and its words.
  defp reset_mark(row, i, now) do
    week = 7 * 86_400
    window = Enum.find(row.windows, &(&1.name == "seven_day"))

    if window && is_integer(window.resets_at) && window.resets_at > now &&
         window.resets_at <= now + week do
      {day, time} = when_words(window.resets_at, now)

      %{
        i: i,
        reset: day <> " " <> String.replace(time, " ", "\u00A0"),
        x: Float.round((window.resets_at - now) / week * 100, 2),
        title: "#{row.account.name} resets #{day} #{time}"
      }
    end
  end

  attr :series, :list, required: true, doc: "a list of readings per account, six hours each"
  attr :keys, :list, required: true, doc: "each series' shade"
  attr :names, :list, default: []
  attr :marks, :list, default: [], doc: "`reset_mark/3`s: a pin each in the days ahead"
  attr :label, :string, required: true
  attr :axis, :boolean, default: false, doc: "the words under it: 7 days ago, Now, 7 days ahead"
  attr :class, :any, default: "h-12"

  # Fourteen days around now: the seven behind as bars of what was spent,
  # a hairline at now, and the seven ahead empty but for a pin where a week
  # starts again. The whole page reads on this one axis: every account's
  # row is drawn on it under the chart of them all, so now lines up.
  defp week_chart(assigns) do
    # Share a stem at the same position. Keep every account visible and
    # individually labelled, including accounts with a common renewal.
    pins = assigns.marks |> Enum.group_by(& &1.x) |> Enum.sort()
    assigns = assign(assigns, pins: pins, keys: Enum.map(assigns.keys, &{:account, &1}))

    ~H"""
    <div>
      <div class={["relative flex items-end", @class]} data-week-chart>
        <.stack_spark
          :if={@series != []}
          series={@series}
          keys={@keys}
          names={@names}
          label={@label}
          class="h-full w-1/2 pr-px"
        />
        <span :if={@series == []} class="h-full w-1/2"></span>
        <span class="relative h-full w-1/2" data-week-ahead>
          <span
            :for={{x, marks} <- @pins}
            class="absolute bottom-0 flex h-3/5 w-3 -translate-x-1/2 flex-col items-center"
            style={"left: #{x}%"}
          >
            <span class="flex max-h-12 flex-none flex-col flex-wrap content-center gap-px">
              <span
                :for={m <- marks}
                role="img"
                aria-label={m.title}
                title={m.title}
                data-reset-mark
                class={["size-2 flex-none rounded-full", shade({:account, m.i})]}
              ></span>
            </span>
            <span class={[
              "w-0.5 flex-1",
              if(length(marks) == 1, do: shade({:account, hd(marks).i}), else: "bg-neutral-400")
            ]}></span>
          </span>
        </span>
        <span
          class="absolute inset-y-0 left-1/2 w-px bg-black/30 dark:bg-white/40"
          aria-hidden="true"
        ></span>
      </div>
      <div class="relative h-px bg-black/15 dark:bg-white/20" aria-hidden="true">
        <span
          :for={k <- 1..13}
          class="absolute top-0 h-1 w-px bg-black/15 dark:bg-white/20"
          style={"left: #{Float.round(k / 14 * 100, 2)}%"}
        ></span>
      </div>
      <p :if={@axis} class={["grid grid-cols-3 pt-minor text-meta", quiet_class()]} aria-hidden="true">
        <span>7 days ago</span>
        <span class="text-center font-medium text-neutral-900 dark:text-neutral-100">Now</span>
        <span class="text-right">7 days ahead</span>
      </p>
    </div>
    """
  end

  # Original site icons from https://claude.com/icon.svg and
  # https://openai.com/favicon.svg. Keep provider identity separate from
  # the account colours used for spend and reset times.
  attr :maker, :string, required: true

  def provider_mark(assigns) do
    ~H"""
    <span :if={src = provider_icon(@maker)} class="flex size-5 flex-none items-center justify-center">
      <img src={src} alt="" class={if @maker == "Anthropic", do: "size-4", else: "size-5"} />
    </span>
    """
  end

  defp provider_icon("Anthropic"), do: ~p"/icons/providers/claude.svg"
  defp provider_icon("OpenAI"), do: ~p"/icons/providers/openai.svg"
  defp provider_icon(_), do: nil

  attr :fleet, :map, required: true
  attr :now, :integer, default: nil, doc: "unix seconds; now when not given"

  @doc """
  Each account carries its chart colour beside its name. Its cost bars and
  weekly reset share the overview's timeline. The name opens the account.
  """
  def account_rows(assigns) do
    # Keep the chart's original index when grouping rows by provider.
    providers =
      assigns.fleet.accounts
      |> Enum.with_index()
      |> Enum.group_by(fn {row, _} -> Loopyard.Accounts.maker(row.account) end)
      |> Enum.sort_by(&elem(&1, 0))

    assigns =
      assign(assigns, providers: providers, now: assigns.now || System.system_time(:second))

    ~H"""
    <div id="account-rows" class="space-y-major px-mid">
      <section :for={{provider, rows} <- @providers} data-provider={provider}>
        <h2 class="flex items-center gap-near text-body font-medium">
          <.provider_mark maker={provider} />
          {provider}
          <span
            :if={provider in ["Anthropic", "OpenAI"]}
            class={["text-meta font-medium", quiet_class()]}
          >
            {if provider == "Anthropic", do: "Claude Code", else: "Codex"}
          </span>
        </h2>
        <ul>
          <li
            :for={{row, i} <- rows}
            id={"account-" <> row.account.id}
            class="grid grid-cols-[auto_minmax(0,1fr)] items-center gap-x-mid border-t border-black/5 py-mid first:border-t-0 dark:border-white/10 md:items-start md:gap-x-major"
          >
            <% week = Enum.find(row.windows, &(&1.name == "seven_day"))
            short = Enum.find(row.windows, &(&1.name == "five_hour"))
            {word, tone} = account_state(row.state)
            mark = reset_mark(row, i, @now) %>
            <.link
              navigate={"/accounts/" <> row.account.id}
              data-shell="push"
              class="focus-ring rounded-full md:row-span-2"
              aria-label={row.account.name}
            >
              <.ring
                class="h-16 w-16 md:h-24 md:w-24"
                limits={limits(row.windows)}
                label={"The limits on " <> row.account.name}
              />
            </.link>
            <div class="min-w-0">
              <div class="flex flex-wrap items-baseline gap-x-mid">
                <.link
                  navigate={"/accounts/" <> row.account.id}
                  data-shell="push"
                  class="focus-ring inline-flex items-center gap-near min-w-0 text-title font-semibold hover:underline"
                >
                  <span
                    aria-hidden="true"
                    data-account-key
                    class={["size-2.5 flex-none rounded-full", shade({:account, i})]}
                  ></span>
                  <span class="truncate">{row.account.name}</span>
                </.link>
                <span class={[
                  "flex-none text-meta",
                  if(exceptional(tone), do: tone_class(tone), else: quiet_class())
                ]}>
                  {if row.state == :unread and (row.spent[:tokens_week] || 0) > 0,
                    do: "Limits unavailable",
                    else: limit_word(word, row.state, week, short)}
                </span>
                <span class={["whitespace-nowrap text-meta tabular-nums", quiet_class()]}>
                  {row.agents} {if row.agents == 1, do: "agent", else: "agents"}
                  <span :if={row.working > 0} class={tone_class(:live)}> · {row.working} working</span>
                </span>
              </div>
              <p class={["text-meta", quiet_class()]}>
                <.limit_key
                  limits={if row.windows == [], do: [], else: limits(row.windows)}
                  login={row.account.login}
                  week_reset={mark && mark.reset}
                />
              </p>
            </div>
            <div class="col-span-2 min-w-0 md:col-span-1 md:col-start-2">
              <.account_usage name={row.account.name} spent={row.spent} />
            </div>
            <div class="col-span-2 min-w-0">
              <.week_chart
                series={if (row[:trend] || []) != [], do: [Enum.map(row.trend, & &1.usd)], else: []}
                keys={[i]}
                names={[row.account.name]}
                marks={List.wrap(mark)}
                label={
              "Estimated API cost on " <>
                row.account.name <> " over the last 7 days, and when its week starts again"
            }
                class="mt-mid h-10"
              />
            </div>
          </li>
        </ul>
      </section>
    </div>
    """
  end

  attr :name, :string, required: true
  attr :spent, :map, required: true

  defp account_usage(assigns) do
    ~H"""
    <table aria-label={"Usage for " <> @name} class="mt-mid w-full table-fixed text-meta tabular-nums">
      <thead class={quiet_class()}>
        <tr>
          <th scope="col" class="w-1/4 text-left font-medium">Period</th>
          <th scope="col" class="w-1/4 text-right font-medium">Tokens</th>
          <th scope="col" class="text-right font-medium">API estimate</th>
        </tr>
      </thead>
      <tbody>
        <tr :for={{span, label} <- [day: "24 h", week: "7 days"]}>
          <% {amount, partial} = api_estimate(@spent, span) %>
          <th scope="row" class={["pt-minor text-left font-medium", quiet_class()]}>{label}</th>
          <td class="pt-minor text-right font-medium">{count(@spent[:"tokens_#{span}"] || 0)}</td>
          <td class="pt-minor text-right">
            <span :if={partial} class={["mr-minor", quiet_class()]}>Partial</span>
            <span :if={amount} class="whitespace-nowrap font-medium">{amount}</span>
            <span :if={!amount} class={quiet_class()}>No estimate</span>
          </td>
        </tr>
      </tbody>
    </table>
    """
  end

  # Which limit an account is at, where it is at one: the 5 hours pass,
  # the week does not, and the two are not the same wait.
  defp limit_word(_word, :out, _week, %{used: u}) when is_number(u) and u >= 1,
    do: "At its 5-hour limit"

  defp limit_word(_word, :out, %{used: u}, _short) when is_number(u) and u >= 1,
    do: "At its weekly limit"

  defp limit_word(word, _state, _week, _short), do: word

  attr :limits, :list,
    required: true,
    doc: "`Graph.limits/1`: the week, the 5 hours, a model's own"

  attr :label, :string, required: true
  attr :class, :any, default: "h-24 w-24"

  # The limits as rings, one inside another, the outermost the week: each
  # the bar a list draws for it, curved round, in its own colour. The
  # week's figure in the middle while there is room for it (two rings).
  defp ring(assigns) do
    width = 3
    step = width + 1.1

    rings =
      assigns.limits
      |> Enum.filter(&(&1.name in ~w(seven_day five_hour)))
      |> Enum.with_index()
      |> Enum.map(fn {w, k} ->
        Map.merge(w, %{
          r: 16.5 - k * step,
          pct: if(is_number(w.used), do: min(max(w.used, 0), 1) * 100, else: 0)
        })
      end)

    week = Enum.find(assigns.limits, &(&1.name == "seven_day"))

    assigns =
      assign(assigns,
        rings: rings,
        width: width,
        week: week && week.used,
        figure?: true
      )

    ~H"""
    <span
      class={["relative flex flex-none items-center justify-center", @class]}
      role="group"
      aria-label={@label}
    >
      <svg viewBox="0 0 36 36" class="absolute inset-0 h-full w-full -rotate-90" fill="none">
        <g
          :for={ring <- @rings}
          role="meter"
          aria-label={window_name(ring.name)}
          aria-valuenow={ring.used && round(ring.pct)}
          aria-valuemin="0"
          aria-valuemax="100"
        >
          <circle
            cx="18"
            cy="18"
            r={ring.r}
            stroke-width={@width}
            class="stroke-black/10 dark:stroke-white/15"
          />
          <circle
            :if={ring.pct > 0}
            cx="18"
            cy="18"
            r={ring.r}
            stroke-width={@width}
            stroke-linecap="round"
            pathLength="100"
            stroke-dasharray={"#{Float.round(ring.pct * 1.0, 2)} 100"}
            class={limit_color(ring.name, ring.used, :stroke)}
          />
        </g>
      </svg>
      <%!-- The figure is drawn in the ring's own units, not the page's type:
      it grows and shrinks with the ring, so the most there can be (100%)
      fits the hole at any size the ring is drawn. --%>
      <svg
        :if={@figure?}
        viewBox="0 0 36 36"
        class="absolute inset-0 h-full w-full"
        aria-hidden="true"
      >
        <text
          x="18"
          y="18"
          text-anchor="middle"
          dominant-baseline="central"
          fill="currentColor"
          font-weight="600"
          font-size={figure_size(@week, length(@rings) > 1)}
          style="font-variant-numeric: tabular-nums"
        >
          {figure(@week, length(@rings) > 1)}
        </text>
      </svg>
    </span>
    """
  end

  # In the ring's units (36 across, a hole 29 wide, 20 inside a second
  # ring): three figures and the sign take about 20 at 8.5.
  defp figure_size(used, inner) when is_number(used) do
    case {String.length(percent_text(used)) > 2, inner} do
      {true, true} -> 6.5
      {false, true} -> 8
      {true, false} -> 8.5
      {false, false} -> 10.5
    end
  end

  defp figure_size(_, inner), do: if(inner, do: 8, else: 10.5)

  # The figure and its smaller sign as one run: a line break between the
  # two would draw a space in SVG text ("100 %").
  defp figure(used, inner) when is_number(used) do
    {:safe, digits} = Phoenix.HTML.html_escape(percent_text(used))
    size = to_string(figure_size(used, inner) * 0.6)
    {:safe, [digits, ~s(<tspan font-size="), size, ~s(">%</tspan>)]}
  end

  defp figure(_, _), do: "–"

  attr :limits, :list, required: true
  attr :login, :string, default: nil, doc: "who the account signs in as, said after them"
  attr :provider, :string, default: nil, doc: "whose it is, Anthropic or OpenAI, said first"

  attr :week_reset, :string, default: nil

  @doc """
  Limit readings and reset times. On Inference the weekly reset uses the
  exact time shown by the account’s pin. Other views use relative times.
  """
  def limit_key(assigns) do
    ~H"""
    <span class="flex flex-col gap-minor">
      <span
        :for={w <- @limits}
        class={[
          "break-words tabular-nums",
          quota_tone(w.used) && tone_class(quota_tone(w.used))
        ]}
      >
        {key_words(w, @week_reset)}
      </span>
      <span :if={@provider} class="whitespace-nowrap">{@provider}</span>
      <span :if={@login not in [nil, ""]} class="truncate">{@login}</span>
    </span>
    """
  end

  # Keep both reset times visible for direct comparison.
  defp key_words(w, week_reset) do
    said =
      first_cap(window_name(w.name)) <>
        if(is_number(w.used), do: " " <> percent_text(w.used) <> "%", else: " not heard yet")

    reset = if w.name == "seven_day" && week_reset, do: week_reset, else: until(w.resets_at)

    if reset && is_number(w.used),
      do: said <> ", resets " <> reset,
      else: said
  end

  defp first_cap("the week" <> rest), do: "Week" <> rest
  defp first_cap(<<c::utf8, rest::binary>>), do: String.upcase(<<c::utf8>>) <> rest

  attr :fleet, :map, required: true

  @doc """
  The agents as one picture, over the list of them: how many are working
  and how many need a person, said large; the last 24 hours of what their
  turns cost, hour by hour, stacked by agent, the four that did the most in
  their own shades and the rest together in grey; and under it which shade
  is whose, with what each spent.
  """
  def agents_day(assigns) do
    agents = assigns.fleet.agents
    tone = fn row -> row.status |> status_words() |> elem(1) end
    busy = agents |> Enum.filter(&(&1.spent.day > 0)) |> Enum.sort_by(&(-&1.spent.day))
    {top, rest} = Enum.split(busy, 4)
    rest_hours = rest |> Enum.map(& &1.hours) |> sum_hours()
    working = Enum.count(agents, &(tone.(&1) == :live))
    asking = Enum.count(agents, &(tone.(&1) == :ask))

    assigns =
      assign(assigns,
        all: length(agents),
        said:
          cond do
            agents == [] -> "No agents yet"
            asking > 0 and working > 0 -> "#{working} working · #{asking} need you"
            asking == 1 -> "1 needs you"
            asking > 0 -> "#{asking} need you"
            working > 0 -> "#{working} working"
            true -> "All quiet"
          end,
        asking: asking,
        series: Enum.map(top, & &1.hours) ++ if(rest != [], do: [rest_hours], else: []),
        keys: Enum.to_list(0..(length(top) - 1)//1) ++ if(rest != [], do: [:rest], else: []),
        names:
          Enum.map(top, & &1.agent.name) ++
            if(rest != [], do: ["#{length(rest)} others"], else: []),
        top: Enum.with_index(top),
        rest: rest,
        rest_day: Enum.sum(Enum.map(rest, & &1.spent.day))
      )

    ~H"""
    <section id="agents-day" class="mx-mid mb-major" aria-labelledby="agents-day-title">
      <p class={["text-meta font-medium", quiet_class()]}>Agents now</p>
      <h2
        id="agents-day-title"
        class={["text-hero font-semibold tabular-nums", @asking > 0 && tone_class(:ask)]}
      >
        {@said}
      </h2>
      <p class={["text-meta", quiet_class()]}>
        {@all} {if @all == 1, do: "agent", else: "agents"} · {spent_text(@fleet, :day)} in 24 hours · {spent_text(
          @fleet,
          :hour
        )} in the last hour
      </p>
      <div :if={@series != []} class="mt-mid">
        <.stack_spark
          series={@series}
          keys={@keys}
          names={@names}
          label="Estimated API cost over the last 24 hours, hour by hour"
          class="h-24 w-full"
        />
        <div class="h-px bg-black/15 dark:bg-white/20" aria-hidden="true"></div>
        <p class={["flex justify-between pt-minor text-meta", quiet_class()]} aria-hidden="true">
          <span>24 hours ago</span>
          <span class="font-medium text-neutral-900 dark:text-neutral-100">Now</span>
        </p>
        <%!-- Which shade is whose. --%>
        <ul class="flex flex-wrap gap-x-major gap-y-minor pt-mid text-meta">
          <li :for={{row, i} <- @top} class="flex items-center gap-near">
            <span class={["size-2 flex-none rounded-sm", shade(i)]}></span>
            <span class="font-medium">{row.agent.name}</span>
            <span class={["tabular-nums", quiet_class()]}>{spent_text(row, :day)}</span>
          </li>
          <li :if={@rest != []} class="flex items-center gap-near">
            <span class={["size-2 flex-none rounded-sm", shade(:rest)]}></span>
            <span class="font-medium">{length(@rest)} others</span>
            <span class={["tabular-nums", quiet_class()]}>{money(@rest_day)}</span>
          </li>
        </ul>
      </div>
    </section>
    """
  end

  attr :fleet, :map, required: true
  attr :people, :list, default: []
  attr :me, :any, default: nil, doc: "the person this page is for (`Loopyard.Person`)"

  @doc """
  The agents as one picture of the last day: hour by hour, what their turns
  cost, stacked by agent, the four that did the most in their own shades
  and the rest together in grey; then those four, each with its share.
  """
  def home_agents(assigns) do
    agents = assigns.fleet.agents
    tone = fn row -> row.status |> status_words() |> elem(1) end
    busy = agents |> Enum.filter(&(&1.spent.day > 0)) |> Enum.sort_by(&(-&1.spent.day))
    {top, rest} = Enum.split(busy, 4)
    rest_hours = rest |> Enum.map(& &1.hours) |> sum_hours()

    series =
      Enum.map(top, & &1.hours) ++ if(rest != [], do: [rest_hours], else: [])

    keys = Enum.to_list(0..(length(top) - 1)//1) ++ if(rest != [], do: [:rest], else: [])

    names =
      Enum.map(top, & &1.agent.name) ++ if(rest != [], do: ["#{length(rest)} others"], else: [])

    peak = top |> Enum.map(& &1.spent.day) |> Enum.max(fn -> 0 end)

    assigns =
      assign(assigns,
        all: length(agents),
        asking: Enum.count(agents, &(tone.(&1) == :ask)),
        working: Enum.count(agents, &(tone.(&1) == :live)),
        series: series,
        keys: keys,
        names: names,
        leaders:
          top
          |> Enum.with_index()
          |> Enum.map(fn {row, i} ->
            %{
              row: row,
              i: i,
              tone: tone.(row),
              share: if(peak > 0, do: row.spent.day / peak, else: 0)
            }
          end),
        rest: rest,
        rest_day: Enum.sum(Enum.map(rest, & &1.spent.day)),
        here: here(assigns.people, assigns.me, agents)
      )

    ~H"""
    <.home_section id="home-agents" label="Top agents today" to={~p"/activity"}>
      <div :if={@series != []} class="px-mid">
        <ul class="space-y-minor">
          <li :for={l <- @leaders}>
            <.link
              navigate={~p"/agents/#{l.row.agent.id}"}
              data-shell="inline"
              class={[
                "focus-ring -mx-near flex min-h-9 items-center gap-mid rounded-lg px-near text-body",
                hover_class()
              ]}
            >
              <span class={["h-2.5 w-2.5 flex-none rounded-sm", shade(l.i)]}></span>
              <span class="w-36 flex-none truncate font-semibold">{l.row.agent.name}</span>
              <span class="h-1.5 min-w-0 flex-1 overflow-hidden rounded-full bg-black/5 dark:bg-white/10">
                <span
                  class={["block h-full rounded-full", shade(l.i)]}
                  style={"width: #{Float.round(l.share * 100, 1)}%"}
                ></span>
              </span>
              <.lamp :if={l.tone in [:live, :ask]} tone={l.tone} />
              <span class={["w-16 flex-none text-right text-meta tabular-nums", quiet_class()]}>
                {money(l.row.spent.day)}
              </span>
            </.link>
          </li>
          <li :if={@rest != []} class={["flex items-center gap-mid px-0 text-meta", quiet_class()]}>
            <span class={["h-2.5 w-2.5 flex-none rounded-sm", shade(:rest)]}></span>
            <.link navigate={~p"/activity"} class="focus-ring flex-1 hover:underline">
              {length(@rest)} more
            </.link>
            <span class="w-16 text-right tabular-nums">{money(@rest_day)}</span>
          </li>
        </ul>
      </div>
      <p :if={@series == []} class={["px-mid text-body", quiet_class()]}>
        Quiet for the last 24 hours.
      </p>
      <div class="px-mid pt-near">
        <.link
          id="home-new-agent"
          navigate={~p"/agents/new"}
          data-shell="sheet"
          class={[
            "focus-ring -mx-near flex min-h-9 items-center gap-mid rounded-lg px-near text-body font-semibold",
            tone_class(:live),
            hover_class()
          ]}
        >
          <.line_icon name={:plus} class="h-4 w-4 flex-none" weight="2" /> Start a new agent
        </.link>
      </div>
      <p
        :if={@here != []}
        id="people-here"
        class={["flex flex-wrap gap-x-mid gap-y-minor px-mid pt-mid text-meta", quiet_class()]}
      >
        <span :for={{name, where} <- @here} class="flex items-center gap-minor">
          <.lamp tone={:good} />
          <span class="font-semibold text-neutral-900 dark:text-neutral-100">{name}</span>
          {where}
        </span>
      </p>
    </.home_section>
    """
  end

  defp sum_hours([]), do: List.duplicate(0, 24)

  defp sum_hours(lists),
    do: lists |> Enum.zip() |> Enum.map(fn t -> t |> Tuple.to_list() |> Enum.sum() end)

  # Who is here and what they have open, when anyone but you is.
  # A person is known by their id, never by a name another may have had.
  defp here(people, me, agents) do
    my_id = me && me.id
    mine? = &(&1.id == my_id)

    if Enum.any?(people, &(not mine?.(&1))) do
      for %{name: name, agents: ids} = person <- people do
        if mine?.(person) do
          {name, "you"}
        else
          case for(row <- agents, row.agent.id in ids, do: row.agent.name) do
            [] -> {name, "home"}
            names -> {name, "in " <> Enum.join(names, ", ")}
          end
        end
      end
    else
      []
    end
  end

  # When a reset falls, as a person says it: "Today", "Tomorrow" or the
  # weekday, and the clock time, in this machine's time.
  defp when_words(at, now) do
    {date, {h, m, _}} = :calendar.system_time_to_local_time(at, :second)
    {today, _} = :calendar.system_time_to_local_time(now, :second)
    days = Date.diff(Date.from_erl!(date), Date.from_erl!(today))

    day =
      case days do
        0 -> "Today"
        1 -> "Tomorrow"
        _ -> date |> Date.from_erl!() |> Calendar.strftime("%A")
      end

    hour = rem(h + 11, 12) + 1

    time =
      "#{hour}:#{String.pad_leading(Integer.to_string(m), 2, "0")} #{if h < 12, do: "AM", else: "PM"}"

    {day, time}
  end

  attr :fleet, :map, required: true

  @doc """
  The machines, each drawn as a chip: a cell for every core, as many lit as
  the machine has busy, and its memory as a bar along the foot.
  """
  def home_machines(assigns) do
    chips =
      for m <- assigns.fleet.machines do
        v = (m.attached && Loopyard.Vitals.machine(m.machine.id)) || %{}
        cpus = if is_integer(v[:cpus]) and v[:cpus] > 0, do: v[:cpus], else: nil
        busy = cpus && is_number(v[:cpu]) && min(v[:cpu] / (cpus * 100), 1.0)
        total = v[:mem_total_kb]

        %{
          id: m.machine.id,
          name: m.machine.name || m.machine.id,
          on: m.attached,
          cpus: cpus,
          busy: busy,
          lit: if(busy, do: round(busy * cpus), else: 0),
          gb: is_number(total) && round(total / 1_048_576),
          mem:
            is_number(v[:mem_used_kb]) && is_number(total) && total > 0 && v[:mem_used_kb] / total,
          disk: disk(v)
        }
      end

    assigns = assign(assigns, chips: chips)

    ~H"""
    <.home_section id="home-machines" label="Machines" to={~p"/machines"}>
      <div class="flex flex-wrap gap-mid px-mid">
        <.link
          :for={chip <- @chips}
          navigate={~p"/machines/#{chip.id}"}
          data-shell="push"
          class={[
            "focus-ring flex w-full max-w-sm items-center gap-mid rounded-2xl p-mid transition-colors",
            hover_class()
          ]}
        >
          <span class={[
            "flex h-24 w-24 flex-none flex-col justify-between rounded-xl p-near ring-1",
            if(chip.on,
              do: "bg-neutral-900 ring-black/10 dark:bg-black dark:ring-white/15",
              else: "bg-black/5 ring-black/5 dark:bg-white/5 dark:ring-white/10"
            )
          ]}>
            <span
              :if={chip.on && chip.cpus}
              class={["grid gap-minor", cols(chip.cpus)]}
              role="img"
              aria-label={"#{chip.lit} of #{chip.cpus} cores busy"}
            >
              <span
                :for={i <- 1..chip.cpus}
                class={[
                  "aspect-square rounded-sm",
                  if(i <= chip.lit,
                    do: lamp_class(exceptional(busy_tone(chip.busy)) || :live),
                    else: "bg-white/15"
                  )
                ]}
              ></span>
            </span>
            <span :if={!chip.on} class={["text-meta", quiet_class()]}>Offline</span>
            <.fill
              :if={chip.on}
              used={chip.mem || nil}
              look={:vivid}
              tone={chip.mem && chip.mem >= 0.9 && :warn}
              label={"Memory on " <> chip.name}
              class="bg-white/15"
            />
          </span>
          <span class="min-w-0 flex-1">
            <span class="block truncate text-lead font-semibold">{chip.name}</span>
            <span class={["block text-meta", quiet_class()]}>
              {Enum.join(
                Enum.reject([chip.cpus && "#{chip.cpus} cores", chip.gb && "#{chip.gb} GB"], &(!&1)),
                " · "
              )}
            </span>
            <span :if={chip.on} class="mt-near block text-meta tabular-nums">
              CPU {if chip.busy, do: "#{round(chip.busy * 100)}%", else: "–"}
              <span class={quiet_class()}>·</span>
              Memory {if chip.mem, do: "#{round(chip.mem * 100)}%", else: "–"}
              <span class={quiet_class()}>·</span>
              <span class={
                chip.disk && chip.disk.tone && ["font-semibold", tone_class(chip.disk.tone)]
              }>
                Disk {if chip.disk, do: "#{storage(chip.disk.free_kb)} free", else: "–"}
              </span>
            </span>
            <span :if={!chip.on} class={["mt-near block text-meta", tone_class(:bad)]}>Not attached</span>
          </span>
        </.link>
      </div>
    </.home_section>
    """
  end

  # The cores in rows a chip wide.
  defp cols(n) when n <= 4, do: "grid-cols-2"
  defp cols(n) when n <= 9, do: "grid-cols-3"
  defp cols(n) when n <= 16, do: "grid-cols-4"
  defp cols(n) when n <= 25, do: "grid-cols-5"
  defp cols(_), do: "grid-cols-8"

  attr :remote, :any, required: true
  attr :here, :any, default: nil, doc: "the device in hand"
  attr :devices, :list, required: true
  attr :ports, :integer, default: 0
  attr :others, :integer, default: 0, doc: "how many other people use this Loopyard"

  @doc """
  How this Loopyard is reached: remote access, on or off, and where; your
  devices, each drawn as what it is; and the ports open to the agents' work.
  How the device in hand is connected is its own, on the card atop Home.
  """
  def home_reach(assigns) do
    origin =
      case assigns.remote do
        %{up: true, origin: origin} -> origin
        _ -> nil
      end

    assigns =
      assign(assigns,
        up: match?(%{up: true}, assigns.remote),
        origin: origin && String.replace(origin, ~r{^https?://}, ""),
        shown:
          assigns.devices
          |> Enum.sort_by(&{&1.id != (assigns.here && assigns.here.id), -(&1.last_seen_at || 0)})
          |> Enum.take(8)
      )

    ~H"""
    <div class="grid gap-apart md:grid-cols-2 xl:grid-cols-4">
      <.home_section id="home-remote" label="Remote access" to={~p"/remote"}>
        <.link
          navigate={~p"/remote"}
          data-shell="push"
          class={["focus-ring mx-mid flex items-center gap-mid rounded-2xl p-minor", hover_class()]}
        >
          <span class={[
            "flex h-16 w-16 flex-none items-center justify-center rounded-full",
            if(@up,
              do: ["bg-brand-moss/15 dark:bg-brand-moss-bright/15", tone_class(:good)],
              else: [inset_class(), quiet_class()]
            )
          ]}>
            <.line_icon name={:lock} class="h-8 w-8" weight="1.5" />
          </span>
          <span class="min-w-0">
            <span class="block text-lead font-semibold">{if @up, do: "On", else: "Off"}</span>
            <span class={["block truncate text-meta", quiet_class()]}>
              {if @up, do: @origin || "Reachable from anywhere", else: "This network only"}
            </span>
          </span>
        </.link>
      </.home_section>
      <.home_section id="home-devices" label="Your devices" to={~p"/devices"}>
        <%!-- One line of them, as tall as the sections beside this one: each
        its sign with its name and when it was last used to the right, the
        most lately used first and as many as the width holds (the rest are
        cut off whole, never wrapped), then the way to all of them, where
        one is added. --%>
        <div class="flex min-h-16 items-center gap-mid px-mid">
          <div class="flex h-12 min-w-0 flex-wrap items-center gap-x-mid overflow-hidden">
            <.link
              :for={device <- @shown}
              navigate={~p"/devices/#{device.id}"}
              data-shell="push"
              title={device.name}
              class={[
                "focus-ring flex h-12 flex-none items-center gap-near rounded-xl",
                hover_class()
              ]}
            >
              <.line_icon name={device_kind(device.name)} class="h-8 w-8 flex-none" weight="1.3" />
              <span>
                <span class="block whitespace-nowrap text-body font-semibold">
                  {short_device(device.name)}
                </span>
                <span class={[
                  "block whitespace-nowrap text-meta",
                  if(@here && @here.id == device.id, do: tone_class(:good), else: quiet_class())
                ]}>
                  {if @here && @here.id == device.id,
                    do: "This one",
                    else: ago(device.last_seen_at) || "–"}
                </span>
              </span>
            </.link>
          </div>
          <%!-- With only this device there is nothing more to see: the way
          on is to add the next one. --%>
          <.link
            :if={length(@devices) <= 1}
            id="home-devices-add"
            navigate={~p"/devices/new"}
            data-shell="push"
            class={[
              "focus-ring flex h-12 flex-none items-center gap-near rounded-xl",
              tone_class(:live)
            ]}
          >
            <.line_icon
              name={:plus}
              class="h-8 w-8 flex-none rounded-lg border border-dashed border-current p-minor"
              weight="1.5"
            />
            <span class="text-body font-semibold">Add a device</span>
          </.link>
          <.link
            :if={length(@devices) > 1}
            id="home-devices-all"
            navigate={~p"/devices"}
            data-shell="push"
            class={["focus-ring flex h-12 flex-none items-center gap-near rounded-xl", hover_class()]}
          >
            <span class={[
              "flex h-8 w-8 flex-none items-center justify-center rounded-lg text-meta font-semibold tabular-nums",
              inset_class()
            ]}>
              {length(@devices)}
            </span>
            <span>
              <span class="block text-body font-semibold">All devices</span>
              <span class={["block text-meta", quiet_class()]}>Manage</span>
            </span>
          </.link>
        </div>
        <p
          :if={length(@devices) <= 1}
          id="home-phone"
          class={["px-mid pt-mid text-meta", quiet_class()]}
        >
          Use Loopyard on your other devices: a phone signs in as you in about a minute.
        </p>
      </.home_section>
      <.home_section id="home-people" label="People" to={~p"/people"}>
        <.link
          navigate={~p"/people"}
          data-shell="push"
          class={["focus-ring mx-mid flex items-center gap-mid rounded-2xl p-minor", hover_class()]}
        >
          <span class={[
            "flex h-16 w-16 flex-none items-center justify-center rounded-full",
            inset_class(),
            quiet_class()
          ]}>
            <.line_icon name={:agent} class="h-8 w-8" weight="1.5" />
          </span>
          <span class="min-w-0">
            <span class="block text-lead font-semibold">
              {if @others == 0,
                do: "Just you",
                else: "You and #{@others} #{if @others == 1, do: "other", else: "others"}"}
            </span>
            <span class={["block text-meta font-semibold", tone_class(:live)]}>Invite someone</span>
          </span>
        </.link>
      </.home_section>
      <.home_section id="home-ports" label="Ports" to={~p"/ports"}>
        <.link
          navigate={~p"/ports"}
          data-shell="push"
          class={["focus-ring mx-mid flex items-center gap-mid rounded-2xl p-minor", hover_class()]}
        >
          <span class={[
            "flex h-16 w-16 flex-none items-center justify-center rounded-full",
            if(@ports > 0,
              do: ["bg-brand-iris/15 dark:bg-brand-iris-bright/15", tone_class(:live)],
              else: [inset_class(), quiet_class()]
            )
          ]}>
            <.line_icon name={:plug} class="h-8 w-8" weight="1.5" />
          </span>
          <span class="min-w-0">
            <span class="block text-lead font-semibold tabular-nums">{@ports} open</span>
            <span class={["block truncate text-meta", quiet_class()]}>
              What the agents serve, to open from anywhere
            </span>
          </span>
        </.link>
      </.home_section>
    </div>
    """
  end

  @doc """
  The Loopyard app, offered on Home in a browser (never in the app): its
  icon, what it does, the App Store, and the page that opens it.
  """
  def home_apps(assigns) do
    ~H"""
    <.home_section id="home-apps" label="Apps" to="/app/here">
      <div class={[
        "mx-mid flex flex-col gap-major rounded-2xl p-major sm:flex-row sm:items-center",
        inset_class()
      ]}>
        <.app_icon class="size-16" />
        <div class="min-w-0 flex-1">
          <p class="text-lead font-semibold">Loopyard on macOS, iOS and iPadOS</p>
          <p class={["pt-minor text-body", soft_class()]}>
            Your agents in your pocket. It taps you when one needs an answer, and you reply by voice, photo or file.
          </p>
        </div>
        <div class="flex flex-wrap items-center gap-mid">
          <.app_store_badge id="home-app-store" />
          <a
            href="/app/here"
            id="home-open-app"
            class={["focus-ring text-body font-semibold", tone_class(:live)]}
          >
            Launch the app
          </a>
        </div>
      </div>
    </.home_section>
    """
  end

  @doc "Ways to make the fleet bigger: another account, machine or device."
  def home_grow(assigns) do
    ~H"""
    <.home_section id="home-grow" label="Grow your fleet" to={~p"/machines/new"}>
      <div class="grid gap-mid px-mid sm:grid-cols-3">
        <.link
          :for={
            {to, sign, title, note} <- [
              {~p"/accounts/new", :plus, "Add an account", "More inference to burn"},
              {~p"/machines/new", :laptop, "Add a machine", "More cores for more agents"},
              {~p"/devices/new", :phone, "Add a device", "Follow along from anywhere"}
            ]
          }
          navigate={to}
          data-shell="push"
          class={[
            "focus-ring flex items-center gap-mid rounded-2xl border border-dashed border-black/15 p-mid transition-colors dark:border-white/15",
            hover_class()
          ]}
        >
          <span class={[
            "flex h-10 w-10 flex-none items-center justify-center rounded-full",
            inset_class(),
            tone_class(:live)
          ]}>
            <.line_icon name={sign} class="h-5 w-5" />
          </span>
          <span class="min-w-0">
            <span class="block truncate text-body font-semibold">{title}</span>
            <span class={["block truncate text-meta", quiet_class()]}>{note}</span>
          </span>
        </.link>
      </div>
    </.home_section>
    """
  end

  # "Safari on iPhone" is "iPhone": what it is, under its picture.
  defp short_device(name) do
    case String.split(name || "", " on ", parts: 2) do
      [_browser, thing] -> thing
      [whole] -> whole
    end
  end

  defp device_kind(name) do
    cond do
      name =~ ~r/iphone|android|phone/i -> :phone
      name =~ ~r/ipad|tablet/i -> :tablet
      true -> :laptop
    end
  end
end
