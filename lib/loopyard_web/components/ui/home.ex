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

  import LoopyardWeb.UI, only: [button_class: 1]
  import LoopyardWeb.UI.Look
  import LoopyardWeb.UI.Words
  import LoopyardWeb.UI.Graph
  import LoopyardWeb.UI.Vitals, only: [storage: 1]

  import LoopyardWeb.UI.Display,
    only: [
      line_icon: 1,
      destination: 1,
      rows: 1,
      week_used_share: 1,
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
  attr :through?, :boolean, default: false, doc: "whether this page came through the relay"
  attr :device, :any, default: nil, doc: "the device in hand"

  @doc """
  The four Home summaries. Each card opens its section. In a narrow
  column the cards scroll horizontally.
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
        day_cost: api_cost(assigns.fleet.spent, :day),
        series: series,
        keys: Enum.to_list(0..(length(top) - 1)//1) ++ if(rest != [], do: [:rest], else: []),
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
        maxed: maxed(assigns.fleet.machines),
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
      class="-mx-mid flex snap-x snap-mandatory scroll-px-major gap-mid overflow-x-auto px-major pb-near"
    >
      <%!-- The ring shows quota, the heading shows actual usage. --%>
      <.big_card
        id="card-inference"
        to={~p"/inference"}
        eyebrow="Weekly inference"
        title={"#{count(@fleet.spent.tokens_week)} tokens"}
        detail={api_cost(@fleet.spent, :week)}
        class="bg-gradient-to-br from-fuchsia-600 via-purple-700 to-violet-950"
      >
        <.burn_ring rings={@rings} week={@week} />
        <:foot>
          {cond do
            @resets -> "Next reset #{@resets}"
            length(@rings) == 1 -> "1 account"
            true -> "#{length(@rings)} accounts"
          end}
        </:foot>
      </.big_card>
      <.big_card
        id="card-activity"
        to={~p"/activity"}
        eyebrow="Last 24 hours"
        title={"#{@working} working" <> if(@asking > 0, do: " · #{@asking} need you", else: "")}
        detail={"#{count(@fleet.spent.tokens_day)} tokens"}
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
        <span :if={@series == []} class="text-body text-white/80">All quiet today.</span>
        <:foot :if={@day_cost}>{@day_cost}</:foot>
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
        <span :if={@pool.on > 0} class="block w-full space-y-near">
          <.card_bar label="CPU" pooled={@pool.cpu} total={&"#{&1} cores"} />
          <.card_bar label="Memory" pooled={@pool.mem} total={&whole_memory/1} />
          <.card_bar label="Disk" pooled={@pool.disk} total={&storage/1} />
        </span>
        <span :if={@pool.on == 0 and @machines > 0} class="text-lead text-white/70">Offline</span>
        <:foot :if={@short}>{storage(elem(@short, 1).free_kb)} free on {elem(@short, 0)}</:foot>
        <:foot :if={!@short and @maxed}>
          <span class="text-rose-300">Maxed out:</span> {@maxed}
        </:foot>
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
  attr :pooled, :any, required: true, doc: "`%{share, total, parts: [%{share, i, tone}]}`, or nil"
  attr :total, :any, required: true, doc: "says the pooled total in words: \"32 cores\""

  # One resource across every machine on a coloured card: its name, how
  # much of it there is and the share used, then a thick bar, each machine its own segment in its own
  # white, as the inference ring has each account; a filling disk's in
  # amber or red.
  defp card_bar(assigns) do
    assigns = assign(assigns, share: assigns.pooled && assigns.pooled.share)

    ~H"""
    <span class="block" role="meter" aria-label={@label} aria-valuenow={@share && round(@share * 100)}>
      <span class="flex justify-between text-meta">
        <span class="text-white/80">
          {@label}<span :if={@pooled} class="ml-near tabular-nums text-white/60">{@total.(
            @pooled.total
          )}</span>
        </span>
        <span class={[
          "font-semibold tabular-nums",
          @pooled && Enum.any?(@pooled.parts, &(&1.tone == :bad)) && "text-rose-300"
        ]}>{if @share, do: "#{round(@share * 100)}%", else: "–"}</span>
      </span>
      <span class="mt-minor flex h-2 gap-minor overflow-hidden rounded-full bg-white/20">
        <span
          :for={part <- (@pooled && @pooled.parts) || []}
          class={[
            "block h-full flex-none",
            case part.tone do
              :bad -> "bg-rose-400"
              :warn -> "bg-amber-300"
              _ -> white_shade(part.i)
            end
          ]}
          style={"width: #{Float.round(min(max(part.share, 0), 1) * 100.0, 1)}%"}
        ></span>
      </span>
    </span>
    """
  end

  # What is maxed out, and where, in a line for the Machines card's foot:
  # "CPU and disk on Studio, disk on Mac mini"; nil when nothing is.
  defp maxed(machines) do
    words =
      for m <- machines,
          m.attached,
          strain = Loopyard.Vitals.strain(Loopyard.Vitals.machine(m.machine.id)),
          parts =
            for(
              {key, word} <- [cpu: "CPU", mem: "memory", disk: "disk"],
              strain[key] == :bad,
              do: word
            ),
          parts != [] do
        Enum.join(parts, " and ") <> " on " <> (m.machine.name || m.machine.id)
      end

    if words != [], do: words |> Enum.join(", ") |> first_up()
  end

  defp first_up(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest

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
        {min(v.cpu / 100, v.cpus), v.cpus, i, Loopyard.Vitals.strain(v).cpu}
      end

    mem =
      for {v, i} <- rows, is_number(v[:mem_used_kb]), is_number(v[:mem_total_kb]) do
        {v.mem_used_kb, v.mem_total_kb, i, Loopyard.Vitals.strain(v).mem}
      end

    disk =
      for {v, i} <- rows, d = disk(v), d != nil do
        {d.total_kb - d.free_kb, d.total_kb, i, Loopyard.Vitals.strain(v).disk}
      end

    %{on: length(rows), cpu: pooled(cpu), mem: pooled(mem), disk: pooled(disk)}
  end

  defp pooled(parts) do
    total = parts |> Enum.map(&elem(&1, 1)) |> Enum.sum()

    if total > 0 do
      %{
        total: total,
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
  attr :detail, :string, default: nil
  attr :class, :any, required: true
  slot :inner_block, required: true
  slot :foot

  # Keep the numbers together so they can wrap independently of the chart.
  defp big_card(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@to}
      data-shell="push"
      class={[
        "home-card focus-ring flex min-w-0 flex-none basis-4/5 snap-start flex-col justify-between gap-mid rounded-2xl p-major text-white shadow-lg shadow-black/10 transition-transform hover:-translate-y-0.5",
        @class
      ]}
    >
      <span class="flex min-w-0 flex-col gap-minor break-words tabular-nums">
        <span class="text-meta font-semibold uppercase tracking-wide text-white/80">{@eyebrow}</span>
        <span class="text-title font-semibold leading-tight text-balance">{@title}</span>
        <span :if={@detail} class="text-body text-white/90">{@detail}</span>
        <span :if={@foot != []} class="text-meta text-white/80">{render_slot(@foot)}</span>
      </span>
      <span class="home-card-visual flex min-w-0 flex-none items-center justify-center">
        {render_slot(@inner_block)}
      </span>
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
      class="size-28"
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

  @doc "Tokens and estimated API spend over the same seven days, keyed by the accounts below."
  def inference_week(assigns) do
    %{spent: spent, accounts: rows, previous_week: prior} = assigns.fleet
    {cost, partial} = api_estimate(spent, :week)
    tokens = spent.tokens_week
    other = assigns.fleet.other_usage

    assigns =
      assign(assigns,
        series: rows ++ List.wrap(other),
        keys:
          Enum.with_index(rows, fn _, i -> {:account, i} end) ++ if(other, do: [:rest], else: []),
        names: Enum.map(rows, & &1.account.name) ++ if(other, do: ["Other usage"], else: []),
        tokens: count(tokens),
        cost: cost,
        token_note:
          comparison(tokens, prior && prior.tokens) || "#{count(round(tokens / 7))} per day",
        cost_note:
          cond do
            partial ->
              "Partial estimate"

            !cost ->
              "No estimate"

            true ->
              comparison(spent.week, prior && prior.unpriced == 0 && prior.usd) ||
                "#{money(spent.week / 7)} per day"
          end
      )

    ~H"""
    <section id="accounts-week" class="mx-mid mb-major" aria-labelledby="accounts-week-title">
      <h2 id="accounts-week-title" class="mb-mid text-lead font-semibold">Last 7 days</h2>
      <div class="grid grid-cols-2 gap-x-major">
        <.week_metric
          label="Tokens"
          value={@tokens}
          note={@token_note}
          series={for row <- @series, do: Enum.map(row.trend, & &1.tokens)}
          names={@names}
          keys={@keys}
        />
        <.week_metric
          label="Est. API cost"
          value={@cost}
          note={@cost_note}
          series={for row <- @series, do: Enum.map(row.trend, & &1.usd)}
          names={@names}
          keys={@keys}
        />
      </div>
    </section>
    """
  end

  defp comparison(current, previous) when is_number(previous) and previous > 0 do
    change = round(100 * (current - previous) / previous)

    cond do
      change > 0 -> "+#{thousands(change)}% vs prior 7d"
      change < 0 -> "−#{thousands(-change)}% vs prior 7d"
      true -> "Same as prior 7d"
    end
  end

  defp comparison(_, _), do: nil

  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :note, :string, required: true
  attr :series, :list, required: true
  attr :keys, :list, required: true
  attr :names, :list, required: true

  defp week_metric(assigns) do
    ~H"""
    <div class="flex min-w-0 flex-col tabular-nums" data-week-metric={@label}>
      <h3 class={["text-meta font-medium", quiet_class()]}>{@label}</h3>
      <p class="text-hero font-semibold tracking-tight">{@value || "—"}</p>
      <p class={["grow text-meta", quiet_class()]}>{@note}</p>
      <.stack_spark
        :if={@value}
        series={@series}
        keys={@keys}
        names={@names}
        label={@label <> " by account over the last 7 days, one bar per 24 hours"}
        daily
        class="mt-mid h-16 w-full lg:h-24 xl:h-28"
      />
      <p
        :if={@value}
        class={["flex justify-between pt-minor text-meta", quiet_class()]}
        aria-hidden="true"
      >
        <span>7 days ago</span><span>Now</span>
      </p>
    </div>
    """
  end

  # The exact reset belongs with the account whose week is ending.
  defp weekly_reset(%{resets_at: at}, now)
       when is_integer(at) and at > now and at <= now + 7 * 86_400 do
    {day, time} = when_words(at, now)
    day <> " " <> String.replace(time, " ", "\u00A0")
  end

  defp weekly_reset(_, _), do: nil

  # Whose it is, as a small solid tile with our own drawing in it. The
  # makers let nobody use their logos unasked, so none is ever shown. A tile
  # in ink keeps it apart from a model's line sign and an account's colour.
  attr :icon, :atom, default: nil

  def provider_mark(assigns) do
    ~H"""
    <span
      :if={@icon}
      data-provider-mark={@icon}
      class="flex size-5 flex-none items-center justify-center rounded-md bg-neutral-800 text-white dark:bg-neutral-200 dark:text-neutral-900"
    >
      <.line_icon name={@icon} class="size-3.5" weight="2.4" />
    </span>
    """
  end

  defp provider_group({maker, rows}) do
    providers =
      Enum.map(rows, fn {row, _} -> Loopyard.Inference.Providers.for_account(row.account) end)

    names = providers |> Enum.map(& &1.cli) |> Enum.uniq() |> Enum.reject(&(&1 == maker))

    %{
      maker: maker,
      rows: rows,
      icon: Enum.find_value(providers, & &1[:icon]),
      names: Enum.join(names, ", ")
    }
  end

  attr :fleet, :map, required: true
  attr :now, :integer, default: nil, doc: "unix seconds; now when not given"

  @doc """
  Compare weekly totals across providers. Each account expands to its
  limits, reset times, recent usage and a link to its page.
  """
  def account_rows(assigns) do
    # Keep the chart's original index when grouping rows by provider.
    providers =
      assigns.fleet.accounts
      |> Enum.with_index()
      |> Enum.group_by(fn {row, _} -> Loopyard.Accounts.maker(row.account) end)
      |> Enum.sort_by(&elem(&1, 0))
      |> Enum.map(&provider_group/1)

    assigns =
      assign(assigns, providers: providers, now: assigns.now || System.system_time(:second))

    ~H"""
    <section id="account-rows" class="px-mid" aria-label="Accounts">
      <%!-- Each provider a section of the page, headed as "Last 7 days" is:
      its mark and name in the section size, what runs on it under them, and
      on the same line the columns its accounts fill. The accounts are rows
      under it, a size smaller, so the provider is never one more row. --%>
      <section
        :for={provider <- @providers}
        data-provider={provider.maker}
        class="pb-major"
      >
        <div class={[account_columns(), "items-end pb-near"]}>
          <h3 class="col-span-2 min-w-0">
            <span class="flex items-center gap-near text-lead font-semibold">
              <.provider_mark icon={provider.icon} />
              <span class="truncate">{provider.maker}</span>
            </span>
            <span
              :if={provider.names != ""}
              class={["block truncate text-meta", quiet_class()]}
            >
              {provider.names}
            </span>
          </h3>
          <span class={["text-right text-meta", quiet_class()]}>Tokens</span>
          <span class={["text-right text-meta", quiet_class()]}>Est. cost</span>
        </div>
        <.account_detail :for={{row, i} <- provider.rows} row={row} index={i} now={@now} />
      </section>
      <div
        :if={other = @fleet.other_usage}
        class={[account_columns(), "items-baseline py-mid tabular-nums"]}
      >
        <span class={["size-2.5 rounded-full", shade(:rest)]}></span>
        <span class="text-body font-medium">Other usage</span>
        <.weekly_values spent={other.spent} />
        <span class={["col-start-2 col-end-[-1] text-meta", quiet_class()]}>
          Usage without a current account{if elem(api_estimate(other.spent, :week), 1),
            do: " · Partial estimate"}
        </span>
      </div>
      <details
        id="inference-estimates"
        phx-mounted={Phoenix.LiveView.JS.ignore_attributes(["open"])}
        class={["text-meta", quiet_class()]}
      >
        <summary class="focus-ring min-h-11 cursor-pointer py-mid font-medium">
          How estimates work
        </summary>
        <p>
          Tokens include cache reads and writes. The API estimate uses Claude’s reported cost and
          standard short-context rates for Codex. Your subscription bill can differ.
          Partial estimates exclude tokens without a price.
        </p>
      </details>
    </section>
    """
  end

  # Use the same tracks for the headings and every disclosure, even
  # across provider groups. Reserve one icon for the disclosure arrow.
  defp account_columns, do: "grid grid-cols-[0.75rem_minmax(0,1fr)_22%_27%_1rem] gap-x-minor"

  attr :spent, :map, required: true

  defp weekly_values(assigns) do
    {cost, _} = api_estimate(assigns.spent, :week)
    assigns = assign(assigns, :cost, cost)

    ~H"""
    <span class="text-right font-medium">
      <span class="sr-only">Tokens in 7 days </span>{count(@spent.tokens_week)}
    </span>
    <span class="text-right font-medium">
      <span class="sr-only">Estimated API cost in 7 days </span>{@cost || "—"}
    </span>
    """
  end

  attr :row, :map, required: true
  attr :index, :integer, required: true
  attr :now, :integer, required: true

  defp account_detail(assigns) do
    row = assigns.row
    week = Enum.find(row.windows, &(&1.name == "seven_day"))
    short = Enum.find(row.windows, &(&1.name == "five_hour"))
    {word, tone} = account_state(row.state)
    {_, partial} = api_estimate(row.spent, :week)

    status =
      cond do
        row.state == :unread and row.spent.tokens_week > 0 -> "Limits unavailable"
        row.state in [:ok, :low] and (week != nil or short != nil) -> nil
        true -> limit_word(word, row.state, week, short)
      end

    assigns =
      assign(assigns,
        week: week,
        short: short,
        status: status,
        tone: tone,
        partial: partial
      )

    ~H"""
    <details
      id={"account-" <> @row.account.id}
      class="group border-b border-black/5 last:border-b-0 dark:border-white/10"
      phx-mounted={Phoenix.LiveView.JS.ignore_attributes(["open"])}
    >
      <summary class={[
        account_columns(),
        hover_class(),
        "focus-ring -mx-mid min-h-11 cursor-pointer list-none items-center rounded-lg px-mid py-mid text-body tabular-nums [&::-webkit-details-marker]:hidden"
      ]}>
        <span
          aria-hidden="true"
          data-account-key
          class={["size-2.5 rounded-full", shade({:account, @index})]}
        ></span>
        <span class="truncate font-medium">{@row.account.name}</span>
        <.weekly_values spent={@row.spent} />
        <.line_icon name={:down} class={["size-4 group-open:rotate-180", quiet_class()]} />
        <span class={[
          "col-start-2 col-end-[-1] flex flex-wrap items-center gap-x-near pt-minor text-meta",
          quiet_class()
        ]}>
          <span :if={@status} class={exceptional(@tone) && tone_class(@tone)}>{@status}</span>
          <span :if={!@status && @week} class={quota_tone(@week.used) && tone_class(:warn)}>Week {percent_text(
            @week.used
          )}%</span>
          <span :if={!@status && @short} class={quota_tone(@short.used) && tone_class(:warn)}>{if @week,
            do: "· "}5 hours {percent_text(@short.used)}%</span>
          <span>· {@row.agents} {if @row.agents == 1, do: "agent", else: "agents"}</span>
          <span :if={@row.working > 0} class={tone_class(:live)}>· {@row.working} working</span>
          <span :if={@partial}>· Partial estimate</span>
        </span>
      </summary>
      <div class={["mb-mid rounded-lg p-mid", surface_class()]}>
        <div class="grid items-center gap-mid lg:grid-cols-2 lg:gap-major">
          <div
            :if={@row.windows != [] || @row.account.login}
            class="flex min-w-0 items-center gap-mid"
          >
            <.ring
              :if={@row.windows != []}
              class="size-16"
              limits={limits(@row.windows)}
              label={"The limits on " <> @row.account.name}
            />
            <p class={["min-w-0 text-meta", quiet_class()]}>
              <.limit_key
                limits={if @row.windows == [], do: [], else: limits(@row.windows)}
                login={@row.account.login}
                week_reset={weekly_reset(@week, @now)}
              />
            </p>
          </div>
          <.account_usage name={@row.account.name} spent={@row.spent} />
        </div>
        <.link
          navigate={"/accounts/" <> @row.account.id}
          data-shell="push"
          class="focus-ring mt-near inline-flex min-h-11 max-w-full items-center gap-near break-all text-body font-medium text-brand-iris hover:underline dark:text-brand-iris-bright"
        >
          View {@row.account.name} <span aria-hidden="true">›</span>
        </.link>
      </div>
    </details>
    """
  end

  attr :name, :string, required: true
  attr :spent, :map, required: true

  defp account_usage(assigns) do
    ~H"""
    <table aria-label={"Usage for " <> @name} class="w-full table-fixed text-meta tabular-nums">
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

  # Weekly limit on the outside, five hours inside. The centre always
  # shows weekly utilization so the figures can be compared directly.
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
  Limit readings and reset times. Inference uses the exact weekly reset
  time when known. Other views use relative times.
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
            agents == [] ->
              "No agents yet"

            asking > 0 and working > 0 ->
              "#{working} working · #{asking} #{if asking == 1, do: "needs", else: "need"} you"

            asking == 1 ->
              "1 needs you"

            asking > 0 ->
              "#{asking} need you"

            working > 0 ->
              "#{working} working"

            true ->
              "All quiet"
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
      <h2
        id="agents-day-title"
        class={["text-hero font-semibold tabular-nums", @asking > 0 && tone_class(:ask)]}
      >
        {@said}
      </h2>
      <p class={["text-meta", quiet_class()]}>
        {@all} {if @all == 1, do: "agent", else: "agents"} · {spent_text(@fleet, :day)} in 24 hours<span :if={
          @fleet.spent.tokens_hour > 0
        }> · {spent_text(@fleet, :hour)} in the last hour</span>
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
            <.name_link navigate={~p"/agents/#{row.agent.id}"} class="font-medium">
              {row.agent.name}
            </.name_link>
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
  The four agents with the highest estimated API cost over the last day.
  """
  def home_agents(assigns) do
    agents = assigns.fleet.agents
    tone = fn row -> row.status |> status_words() |> elem(1) end
    busy = agents |> Enum.filter(&(&1.spent.day > 0)) |> Enum.sort_by(&(-&1.spent.day))
    {top, rest} = Enum.split(busy, 4)
    peak = top |> Enum.map(& &1.spent.day) |> Enum.max(fn -> 0 end)

    assigns =
      assign(assigns,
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
      <div :if={@leaders != []} class="px-mid">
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
      <p :if={@leaders == []} class={["px-mid text-body", quiet_class()]}>
        Quiet for the last 24 hours.
      </p>
      <p
        :if={@here != []}
        id="people-here"
        class={["flex flex-wrap gap-x-mid gap-y-minor px-mid pt-mid text-meta", quiet_class()]}
      >
        <span :for={{person, where} <- @here} class="flex items-center gap-minor">
          <.lamp tone={:good} />
          <.name_link
            navigate={~p"/people/#{person.id}"}
            class="font-semibold text-neutral-900 dark:text-neutral-100"
          >{person.name}</.name_link>
          <span :if={is_binary(where)}>{where}</span>
          <span :if={is_list(where)}>
            in
            <%= for {agent, sep} <- where do %>
              <.name_link navigate={~p"/agents/#{agent.id}"}>{agent.name}</.name_link>{sep}
            <% end %>
          </span>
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
      for %{agents: ids} = person <- people do
        if mine?.(person) do
          {person, "you"}
        else
          case for(row <- agents, row.agent.id in ids, do: row.agent) do
            [] -> {person, "home"}
            open -> {person, Enum.zip(open, List.duplicate(",", length(open) - 1) ++ [""])}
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
  The machines, each drawn as a chip (`machine_chip/1`) beside its name and
  what it is at.
  """
  def home_machines(assigns) do
    chips = Enum.map(assigns.fleet.machines, &machine_chip_of/1)

    assigns = assign(assigns, chips: chips)

    ~H"""
    <.home_section id="home-machines" label="Machines" to={~p"/machines"}>
      <%!-- Each row's own padding is its gutter and the space to the next:
      the chips stand under the heading's first letter. --%>
      <div class="flex flex-wrap gap-minor">
        <.link
          :for={chip <- @chips}
          navigate={~p"/machines/#{chip.id}"}
          data-shell="push"
          class={[
            "focus-ring flex w-full max-w-sm items-center gap-mid rounded-2xl p-mid transition-colors",
            hover_class()
          ]}
        >
          <.machine_chip chip={chip} />
          <span class="min-w-0 flex-1">
            <span class="block truncate text-lead font-semibold">{chip.name}</span>
            <.machine_room :if={chip.on} room={chip.room} />
            <span :if={!chip.on} class={["mt-near block text-meta", tone_class(:bad)]}>Not attached</span>
          </span>
        </.link>
      </div>
    </.home_section>
    """
  end

  @doc """
  What a machine is at, from its fleet entry and its vitals: its cores,
  how busy, its memory and its disk, for `machine_chip/1`.
  """
  def machine_chip_of(m) do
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
      cores: cores(v),
      gb: is_number(total) && round(total / 1_048_576),
      mem: is_number(v[:mem_used_kb]) && is_number(total) && total > 0 && v[:mem_used_kb] / total,
      disk: disk(v),
      strain: Loopyard.Vitals.strain(v),
      room: room(v, cpus, busy)
    }
  end

  # Each resource as `{icon, name, "40 of 64 GB", "24 GB free", tone}`: what
  # is used of what there is, and what is left. What it has not said is left
  # out. The parts come from one rounding, so they add up.
  defp room(v, cpus, busy) do
    strain = Loopyard.Vitals.strain(v)
    total = v[:mem_total_kb]
    used = v[:mem_used_kb]

    [
      if(cpus && busy) do
        n = round(busy * cpus)
        {:cpu, "CPU", "#{n} of #{cpus} cores", "#{cpus - n} free", strain.cpu}
      end,
      if(is_number(total) and total > 0 and is_number(used)) do
        gb = round(total / 1_048_576)
        n = min(round(used / 1_048_576), gb)
        {:memory, "Memory", "#{n} of #{gb} GB", "#{gb - n} GB free", strain.mem}
      end,
      if(Loopyard.Vitals.disk_used(v)) do
        all = v.disk_total_kb

        {:disk, "Disk", of(storage(all - v.disk_free_kb), storage(all)),
         "#{storage(v.disk_free_kb)} free", strain.disk}
      end
    ]
    |> Enum.filter(& &1)
  end

  # Memory comes in powers of two, so 64 GB is 64, not 69.
  defp whole_memory(kb) do
    gb = round(kb / 1_048_576)
    if gb < 1024, do: "#{gb} GB", else: "#{Float.round(gb / 1024, 1)} TB"
  end

  # "592 of 994 GB", the unit once where both have it: "1.9 of 2 TB".
  defp of(nil, all), do: "0 of #{all}"

  defp of(used, all) do
    [n, unit] = String.split(used, " ")
    if String.ends_with?(all, " " <> unit), do: "#{n} of #{all}", else: "#{used} of #{all}"
  end

  attr :room, :list, required: true, doc: "as `machine_chip_of/1` gives it"

  # A machine's resources, a line each under its sign, in columns: read
  # across for one of them, down for what is left. Only what runs short is
  # in colour, the colour its bar on the chip has.
  defp machine_room(assigns) do
    ~H"""
    <span class="mt-minor grid grid-cols-[auto_minmax(0,1fr)_auto] items-center gap-x-near text-meta tabular-nums">
      <span :for={{icon, name, used, free, tone} <- @room} data-room={icon} class="contents">
        <.line_icon name={icon} class={["size-4", tone_class(exceptional(tone))]} />
        <span class="truncate"><span class="sr-only">{name} </span>{used}</span>
        <span class={["text-right", tone_class(exceptional(tone))]}>{free}</span>
      </span>
    </span>
    """
  end

  attr :chip, :map, required: true, doc: "as `machine_chip_of/1` gives it"
  attr :size, :atom, default: :large, values: [:large, :small]

  @doc """
  A machine drawn as a chip: a cell for every core, lit by its own use; its
  memory as a bar along the foot, and its disk under that. The whole of the
  machine at a glance, as Home and the list of machines show it.
  """
  def machine_chip(assigns) do
    ~H"""
    <span class={[
      "flex flex-none flex-col justify-between ring-1",
      if(@size == :large,
        do: "h-24 w-24 rounded-xl p-near",
        else: "size-14 rounded-lg p-minor"
      ),
      if(@chip.on,
        do: "bg-neutral-900 ring-black/10 dark:bg-black dark:ring-white/15",
        else: "bg-black/5 ring-black/5 dark:bg-white/5 dark:ring-white/10"
      )
    ]}>
      <%!-- Each core its own lamp: lit by its own use, rose only when
            held high for five minutes. Never coloured by the machine's sum. --%>
      <span
        :if={@chip.on && @chip.cores}
        class={[
          "grid",
          if(@size == :large, do: "gap-minor", else: "gap-px"),
          cols(length(@chip.cores))
        ]}
        role="img"
        aria-label={cores_words(@chip.cores)}
      >
        <span
          :for={core <- @chip.cores}
          class={["aspect-square rounded-sm", core_lamp(core)]}
        ></span>
      </span>
      <span
        :if={@chip.on && @chip.cpus && !@chip.cores}
        class={["grid", if(@size == :large, do: "gap-minor", else: "gap-px"), cols(@chip.cpus)]}
        role="img"
        aria-label={"#{@chip.lit} of #{@chip.cpus} cores busy"}
      >
        <span
          :for={i <- 1..@chip.cpus}
          class={[
            "aspect-square rounded-sm",
            if(i <= @chip.lit, do: lamp_class(:live), else: "bg-white/15")
          ]}
        ></span>
      </span>
      <span :if={!@chip.on && @size == :large} class={["text-meta", quiet_class()]}>Offline</span>
      <%!-- Memory, then the disk: how full each is. The disk is
            quieter, until little is left on it. --%>
      <span
        :if={@chip.on}
        class={["flex flex-col", if(@size == :large, do: "gap-minor", else: "gap-px")]}
      >
        <.fill
          used={@chip.mem || nil}
          look={:vivid}
          tone={exceptional(@chip.strain.mem)}
          label={"Memory on " <> @chip.name}
          class="bg-white/15"
        />
        <.fill
          :if={@chip.disk}
          used={@chip.disk.used}
          tone={exceptional(@chip.strain.disk)}
          label={"Disk on " <> @chip.name}
          class="bg-white/15"
        />
      </span>
    </span>
    """
  end

  # The cores in rows a chip wide.
  defp cols(n) when n <= 4, do: "grid-cols-2"
  defp cols(n) when n <= 9, do: "grid-cols-3"
  defp cols(n) when n <= 16, do: "grid-cols-4"
  defp cols(n) when n <= 25, do: "grid-cols-5"
  defp cols(_), do: "grid-cols-8"

  attr :remote, :any, required: true
  attr :devices, :list, required: true
  attr :ports, :integer, default: 0
  attr :others, :integer, default: 0, doc: "how many other people use this Loopyard"
  attr :setup?, :boolean, required: true

  @doc "Home links to the same destinations as Settings, with each state shown once."
  def home_reach(assigns) do
    ~H"""
    <div id="home-links" class="grid items-start gap-mid">
      <.rows>
        <.destination
          id="home-remote"
          navigate={~p"/remote"}
          icon={:globe}
          label="Remote access"
          detail={
            case @remote do
              nil -> "Off · This network only"
              %{up: true} -> "On"
              %{error: nil} -> "Connecting"
              _ -> "Not connected"
            end
          }
        />
        <.destination
          id="home-ports"
          navigate={~p"/ports"}
          icon={:plug}
          label="Ports"
          detail={if @ports == 0, do: "None open", else: "#{@ports} open"}
        />
      </.rows>
      <.rows>
        <.destination
          id="home-devices"
          navigate={~p"/devices"}
          icon={:phone}
          label="Your devices"
          detail={if length(@devices) == 1, do: "1 device", else: "#{length(@devices)} devices"}
        />
        <.destination
          id="home-people"
          navigate={~p"/people"}
          icon={:agent}
          label="People"
          detail={if @others == 0, do: "Just you", else: "#{@others + 1} people"}
        />
        <.destination
          :if={@setup?}
          id="home-devices-add"
          navigate={~p"/devices/new"}
          icon={:plus}
          label="Add a device"
        />
      </.rows>
    </div>
    """
  end

  @doc "Launch or install the app from a browser."
  def home_apps(assigns) do
    ~H"""
    <div id="home-apps" class="flex flex-wrap items-center gap-mid px-mid md:hidden">
      <.app_store_badge id="home-app-store" />
      <a href="/app/here" id="home-open-app" class={button_class(:quiet)}>Launch the app</a>
    </div>
    """
  end

  attr :owner?, :boolean, required: true

  @doc "Home shortcuts for adding an account, machine or device."
  def home_grow(assigns) do
    ~H"""
    <nav
      id="home-grow"
      aria-label="Add to Loopyard"
      class="grid gap-near px-mid"
    >
      <.link
        :for={
          {to, sign, title} <- [
            {~p"/accounts/new", :plus, "Add an account"},
            @owner? && {~p"/machines/new", :laptop, "Add a machine"},
            {~p"/devices/new", :phone, "Add a device"}
          ]
        }
        navigate={to}
        data-shell="push"
        class={[button_class(:plain), "gap-near"]}
      >
        <.line_icon name={sign} class="size-5" />
        {title}
      </.link>
    </nav>
    """
  end

  # "Safari on iPhone" is "iPhone": what it is, under its picture.
  defp short_device(name) do
    case String.split(name || "", " on ", parts: 2) do
      [_browser, thing] -> thing
      [whole] -> whole
    end
  end

  # Each core's use now and whether it has been held high (`Loopyard.Vitals`),
  # or nil from a runner that does not measure cores.
  defp cores(%{per_cpu: [_ | _] = now} = v) do
    held = v[:held_per_cpu] || []

    for {busy, i} <- Enum.with_index(now),
        do: %{busy: busy, hot: Loopyard.Vitals.overloaded?(Enum.at(held, i))}
  end

  defp cores(_), do: nil

  defp core_lamp(%{hot: true}), do: lamp_class(:bad)
  defp core_lamp(%{busy: busy}) when busy >= 50, do: lamp_class(:live)

  defp core_lamp(%{busy: busy}) when busy >= 15,
    do: "bg-brand-iris/45 dark:bg-brand-iris-bright/45"

  defp core_lamp(_), do: "bg-white/15"

  defp cores_words(cores) do
    busy = Enum.count(cores, &(&1.busy >= 50))
    hot = Enum.count(cores, & &1.hot)
    words = "#{busy} of #{length(cores)} cores busy"
    if hot > 0, do: words <> ", #{hot} held high for five minutes", else: words
  end
end
