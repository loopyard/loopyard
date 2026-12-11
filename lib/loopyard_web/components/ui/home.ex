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
  import LoopyardWeb.UI.Display, only: [line_icon: 1, used_tone: 1, week_used_share: 1]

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
      <h2 class="mb-3 px-3">
        <.link
          navigate={@to}
          data-shell="push"
          class="focus-ring group inline-flex items-baseline gap-1.5 text-lead font-semibold"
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
  attr :devices, :list, required: true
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
        week = Enum.find(row.windows, &(&1.name == "seven_day")) || List.first(row.windows)
        %{name: row.account.name, used: week && week.used, i: i}
      end

    machine = List.first(assigns.fleet.machines)
    v = (machine && machine.attached && Loopyard.Vitals.machine(machine.machine.id)) || %{}
    cpus = if is_integer(v[:cpus]) and v[:cpus] > 0, do: v[:cpus], else: nil
    cpu = cpus && is_number(v[:cpu]) && min(v[:cpu] / (cpus * 100), 1.0)

    assigns =
      assign(assigns,
        working: Enum.count(agents, &(tone.(&1) == :live)),
        asking: Enum.count(agents, &(tone.(&1) == :ask)),
        all: length(agents),
        day: Enum.sum(Enum.map(agents, & &1.spent.day)),
        series: series,
        keys: Enum.to_list(0..(length(top) - 1)//1) ++ if(rest != [], do: [:rest], else: []),
        leader: List.first(top),
        week: week_used_share(Enum.map(rows, & &1.account)),
        rings: rings,
        machine: machine,
        cpus: cpus,
        cpu: cpu,
        lit: if(cpu, do: round(cpu * cpus), else: 0),
        mem:
          is_number(v[:mem_used_kb]) && is_number(v[:mem_total_kb]) && v[:mem_total_kb] > 0 &&
            v[:mem_used_kb] / v[:mem_total_kb],
        disk: Loopyard.Vitals.disk_used(v),
        machines: length(assigns.fleet.machines),
        up: match?(%{up: true}, assigns.remote)
      )

    ~H"""
    <div
      id="home-cards"
      class="-mx-3 flex snap-x snap-mandatory scroll-px-6 gap-4 overflow-x-auto px-6 pb-2 md:mx-0 md:grid md:grid-cols-2 md:overflow-visible md:px-3 xl:grid-cols-4"
    >
      <.big_card
        id="card-activity"
        to={~p"/fleet"}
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
          {money(@day)} spent<span :if={@leader}> · most by {@leader.agent.name}</span>
        </:foot>
      </.big_card>
      <.big_card
        id="card-inference"
        to={~p"/accounts"}
        eyebrow="Inference this week"
        title={if @week, do: "#{percent_text(@week)}% used", else: "Not read yet"}
        class="bg-gradient-to-br from-fuchsia-600 via-purple-700 to-violet-950"
      >
        <div class="flex flex-wrap gap-3">
          <span :for={ring <- @rings} class="flex flex-col items-center gap-1" title={ring.name}>
            <.white_ring used={ring.used} />
            <span class="max-w-14 truncate text-meta text-white/80">{ring.name}</span>
          </span>
        </div>
        <:foot>
          {length(@rings)} {if length(@rings) == 1, do: "account", else: "accounts"} · {money(
            @fleet.spent.week
          )} this week
        </:foot>
      </.big_card>
      <.big_card
        id="card-machines"
        to={~p"/machines"}
        eyebrow={if @machines == 1, do: "Machine", else: "#{@machines} machines"}
        title={(@machine && (@machine.machine.name || @machine.machine.id)) || "None yet"}
        class="bg-gradient-to-br from-neutral-700 via-neutral-800 to-neutral-950"
      >
        <span
          :if={@cpus}
          class={["grid w-36 gap-1.5", cols(@cpus)]}
          role="img"
          aria-label={"#{@lit} of #{@cpus} cores busy"}
        >
          <span
            :for={i <- 1..@cpus}
            class={[
              "aspect-square rounded",
              if(i <= @lit, do: "bg-violet-400", else: "bg-white/15")
            ]}
          ></span>
        </span>
        <:foot>
          <span :if={@cpu}>
            CPU {round(@cpu * 100)}% · Memory {if @mem, do: "#{round(@mem * 100)}%", else: "–"} · Disk {if @disk,
              do: "#{round(@disk * 100)}%",
              else: "–"}
          </span>
          <span :if={!@cpu}>{if @machine && !@machine.attached, do: "Offline", else: "–"}</span>
        </:foot>
      </.big_card>
      <.big_card
        id="card-reach"
        to={~p"/remote"}
        eyebrow="Remote access"
        title={if @up, do: "On, anywhere", else: "At home only"}
        class={
          if(@up,
            do: "bg-gradient-to-br from-emerald-500 via-teal-700 to-cyan-950",
            else: "bg-gradient-to-br from-slate-500 via-slate-700 to-slate-900"
          )
        }
      >
        <.line_icon name={:globe} class="h-20 w-20 text-white/90" weight="1.1" />
        <:foot>
          {length(@devices)} {if length(@devices) == 1, do: "device", else: "devices"} · {@ports} {if @ports ==
                                                                                                        1,
                                                                                                      do:
                                                                                                        "port",
                                                                                                      else:
                                                                                                        "ports"} open
        </:foot>
      </.big_card>
    </div>
    """
  end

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
        "focus-ring group relative flex h-80 basis-4/5 flex-none snap-start flex-col overflow-hidden rounded-2xl p-5 text-white shadow-lg shadow-black/10 transition-transform hover:-translate-y-0.5 md:basis-auto",
        @class
      ]}
    >
      <span class="text-meta font-semibold uppercase tracking-wide text-white/70">{@eyebrow}</span>
      <span class="mt-1 text-title font-semibold leading-tight">{@title}</span>
      <span class="mt-auto pt-4">{render_slot(@inner_block)}</span>
      <span :if={@foot != []} class="mt-4 truncate text-meta text-white/80">{render_slot(@foot)}</span>
    </.link>
    """
  end

  attr :used, :any, required: true

  # A ring on a coloured card: white, filled as far as is used; red when out.
  defp white_ring(assigns) do
    assigns = assign(assigns, pct: assigns.used && min(max(assigns.used, 0), 1) * 100)

    ~H"""
    <span class="relative block h-14 w-14">
      <svg viewBox="0 0 36 36" class="h-full w-full -rotate-90" aria-hidden="true">
        <circle cx="18" cy="18" r="15" fill="none" stroke-width="4" class="stroke-white/20" />
        <circle
          :if={@pct && @pct > 0}
          cx="18"
          cy="18"
          r="15"
          fill="none"
          stroke-width="4"
          stroke-linecap="round"
          pathLength="100"
          stroke-dasharray={"#{Float.round(@pct * 1.0, 1)} 100"}
          class={if(@pct >= 100, do: "stroke-rose-300", else: "stroke-white")}
        />
      </svg>
      <span class="absolute inset-0 flex items-center justify-center text-meta font-semibold tabular-nums">
        {if @used, do: percent_text(@used), else: "–"}
      </span>
    </span>
    """
  end

  attr :fleet, :map, required: true
  attr :people, :list, default: []
  attr :me, :any, default: nil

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
        day: Enum.sum(Enum.map(agents, & &1.spent.day)),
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
    <.home_section id="home-agents" label="Top agents today" to={~p"/fleet"}>
      <div :if={@series != []} class="px-3">
        <ul class="space-y-1">
          <li :for={l <- @leaders}>
            <.link
              navigate={~p"/agents/#{l.row.agent.id}"}
              data-shell="inline"
              class={[
                "focus-ring -mx-2 flex min-h-9 items-center gap-3 rounded-lg px-2 text-body",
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
          <li :if={@rest != []} class={["flex items-center gap-3 px-0 text-meta", quiet_class()]}>
            <span class={["h-2.5 w-2.5 flex-none rounded-sm", shade(:rest)]}></span>
            <.link navigate={~p"/fleet"} class="focus-ring flex-1 hover:underline">
              {length(@rest)} more
            </.link>
            <span class="w-16 text-right tabular-nums">{money(@rest_day)}</span>
          </li>
        </ul>
      </div>
      <p :if={@series == []} class={["px-3 text-body", quiet_class()]}>
        Quiet for the last 24 hours.
      </p>
      <p
        :if={@here != []}
        id="people-here"
        class={["flex flex-wrap gap-x-4 gap-y-1 px-3 pt-4 text-meta", quiet_class()]}
      >
        <span :for={{name, where} <- @here} class="flex items-center gap-1.5">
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
  defp here(people, me, agents) do
    if Enum.any?(people, fn {name, _} -> not LoopyardWeb.Presence.same?(name, me) end) do
      for {name, ids} <- people do
        if LoopyardWeb.Presence.same?(name, me) do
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

  attr :fleet, :map, required: true

  @doc """
  Inference, the thing being burned down: a ring for each account, filled
  as far as its week is used, the figure inside; and what was spent.
  """
  def home_inference(assigns) do
    rings =
      for {row, i} <- Enum.with_index(assigns.fleet.accounts) do
        week = Enum.find(row.windows, &(&1.name == "seven_day")) || List.first(row.windows)
        used = week && week.used

        %{
          id: row.account.id,
          name: row.account.name,
          used: used,
          tone: used && used_tone(used) in [:warn, :bad] && used_tone(used),
          resets: week && until(week.resets_at),
          shade: i
        }
      end

    assigns =
      assign(assigns,
        rings: rings,
        total: week_used_share(Enum.map(assigns.fleet.accounts, & &1.account))
      )

    ~H"""
    <.home_section id="home-inference" label="Inference" to={~p"/accounts"}>
      <p class="px-3 pb-4 text-lead">
        <span class="font-semibold">{if @total, do: "#{percent_text(@total)}%", else: "–"}</span>
        <span class={quiet_class()}>of the week used across {length(@rings)} {if length(@rings) == 1,
          do: "account",
          else: "accounts"}</span>
      </p>
      <div class="flex flex-wrap items-end gap-x-6 gap-y-5 px-3">
        <.link
          :for={ring <- @rings}
          navigate={~p"/accounts/#{ring.id}"}
          data-shell="push"
          class="focus-ring group flex w-24 flex-col items-center gap-2 rounded-xl text-center"
        >
          <.ring
            used={ring.used}
            tone={ring.tone}
            shade={ring.shade}
            label={"The week on " <> ring.name}
          />
          <span class="w-full">
            <span class="block truncate text-body font-semibold group-hover:underline">
              {ring.name}
            </span>
            <span class={["block truncate text-meta", quiet_class()]}>
              {if ring.resets, do: "resets #{ring.resets}", else: " "}
            </span>
          </span>
        </.link>
        <div class="flex min-w-40 flex-1 flex-col gap-2 pb-1">
          <.stack_spark
            series={Enum.map(@fleet.accounts, fn row -> Enum.map(row.trend, & &1.usd) end)}
            names={Enum.map(@fleet.accounts, & &1.account.name)}
            label="Inference over the last seven days, account by account"
            class="h-16 w-full"
          />
          <p class={["text-meta tabular-nums", quiet_class()]}>
            {money(@fleet.spent.day)} today · {money(@fleet.spent.week)} this week
          </p>
        </div>
      </div>
    </.home_section>
    """
  end

  attr :used, :any, required: true
  attr :tone, :any, default: nil
  attr :shade, :integer, default: 0, doc: "the account's place: its shade, as on the bar"
  attr :label, :string, required: true

  # A fuel ring: the track, and the arc as far as is used, its figure inside.
  defp ring(assigns) do
    assigns = assign(assigns, pct: assigns.used && min(max(assigns.used, 0), 1) * 100)

    ~H"""
    <span
      class="relative block h-24 w-24"
      role="meter"
      aria-label={@label}
      aria-valuenow={@pct && round(@pct)}
      aria-valuemin="0"
      aria-valuemax="100"
    >
      <svg viewBox="0 0 36 36" class="h-full w-full -rotate-90" aria-hidden="true">
        <circle
          cx="18"
          cy="18"
          r="15.5"
          fill="none"
          stroke-width="3.5"
          class="stroke-black/10 dark:stroke-white/15"
        />
        <circle
          :if={@pct && @pct > 0}
          cx="18"
          cy="18"
          r="15.5"
          fill="none"
          stroke-width="3.5"
          stroke-linecap="round"
          pathLength="100"
          stroke-dasharray={"#{Float.round(@pct * 1.0, 1)} 100"}
          class={if(@tone, do: ["stroke-current", tone_class(@tone)], else: stroke_shade(@shade))}
        />
      </svg>
      <span class={[
        "absolute inset-0 flex items-center justify-center text-lead font-semibold tabular-nums",
        @tone && tone_class(@tone)
      ]}>
        {if @used, do: "#{percent_text(@used)}%", else: "–"}
      </span>
    </span>
    """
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
          disk: Loopyard.Vitals.disk_used(v)
        }
      end

    assigns = assign(assigns, chips: chips)

    ~H"""
    <.home_section id="home-machines" label="Machines" to={~p"/machines"}>
      <div class="flex flex-wrap gap-4 px-3">
        <.link
          :for={chip <- @chips}
          navigate={~p"/machines/#{chip.id}"}
          data-shell="push"
          class={[
            "focus-ring flex w-full max-w-sm items-center gap-4 rounded-2xl p-3 transition-colors",
            hover_class()
          ]}
        >
          <span class={[
            "flex h-24 w-24 flex-none flex-col justify-between rounded-xl p-2.5 ring-1",
            if(chip.on,
              do: "bg-neutral-900 ring-black/10 dark:bg-black dark:ring-white/15",
              else: "bg-black/5 ring-black/5 dark:bg-white/5 dark:ring-white/10"
            )
          ]}>
            <span
              :if={chip.on && chip.cpus}
              class={["grid gap-1", cols(chip.cpus)]}
              role="img"
              aria-label={"#{chip.lit} of #{chip.cpus} cores busy"}
            >
              <span
                :for={i <- 1..chip.cpus}
                class={[
                  "aspect-square rounded-sm",
                  if(i <= chip.lit,
                    do: lamp_class(busy_tone(chip.busy)),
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
            <span :if={chip.on} class="mt-2 block text-meta tabular-nums">
              CPU {if chip.busy, do: "#{round(chip.busy * 100)}%", else: "–"}
              <span class={quiet_class()}>·</span>
              Memory {if chip.mem, do: "#{round(chip.mem * 100)}%", else: "–"}
              <span class={quiet_class()}>·</span>
              <span class={disk_tone(chip.disk)}>
                Disk {if chip.disk, do: "#{round(chip.disk * 100)}%", else: "–"}
              </span>
            </span>
            <span :if={!chip.on} class={["mt-2 block text-meta", tone_class(:bad)]}>Not attached</span>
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

  # A disk is only coloured once it is nearly full: calm until it matters.
  defp disk_tone(share) when is_number(share) and share >= 0.95, do: tone_class(:bad)
  defp disk_tone(share) when is_number(share) and share >= 0.9, do: tone_class(:warn)
  defp disk_tone(_share), do: nil

  defp busy_tone(share) when share >= 0.95, do: :bad
  defp busy_tone(share) when share >= 0.8, do: :warn
  defp busy_tone(_), do: :live

  attr :remote, :any, required: true
  attr :devices, :list, required: true
  attr :ports, :integer, default: 0

  @doc """
  How this Loopyard is reached: remote access, on or off, and where; your
  devices, each drawn as what it is; and the ports open to the agents' work.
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
        shown: assigns.devices |> Enum.sort_by(&(-(&1.last_seen_at || 0))) |> Enum.take(4)
      )

    ~H"""
    <div class="grid gap-10 md:grid-cols-3">
      <.home_section id="home-remote" label="Remote access" to={~p"/remote"}>
        <.link
          navigate={~p"/remote"}
          data-shell="push"
          class={["focus-ring mx-3 flex items-center gap-4 rounded-2xl p-1", hover_class()]}
        >
          <span class={[
            "flex h-16 w-16 flex-none items-center justify-center rounded-full",
            if(@up,
              do: ["bg-brand-moss/15 dark:bg-brand-moss-bright/15", tone_class(:good)],
              else: [inset_class(), quiet_class()]
            )
          ]}>
            <.line_icon name={:globe} class="h-8 w-8" weight="1.5" />
          </span>
          <span class="min-w-0">
            <span class={["block text-lead font-semibold", @up && tone_class(:good)]}>
              {if @up, do: "On", else: "Off"}
            </span>
            <span class={["block truncate text-meta", quiet_class()]}>
              {@origin || "Reachable at home only"}
            </span>
          </span>
        </.link>
      </.home_section>
      <.home_section id="home-devices" label="Your devices" to={~p"/people"}>
        <div class="flex flex-wrap items-end gap-4 px-3">
          <span
            :for={device <- @shown}
            class="flex w-16 flex-col items-center gap-1 text-center"
            title={device.name}
          >
            <.line_icon name={device_kind(device.name)} class="h-10 w-10" weight="1.3" />
            <span class={["w-full truncate text-meta", quiet_class()]}>{ago(device.last_seen_at) ||
              "–"}</span>
          </span>
          <.link
            navigate={~p"/people/devices/new"}
            class={[
              "focus-ring flex w-16 flex-col items-center gap-1 rounded-lg text-center",
              tone_class(:live)
            ]}
          >
            <.line_icon
              name={:plus}
              class="h-10 w-10 rounded-xl border border-dashed border-current p-2"
              weight="1.5"
            />
            <span class="text-meta font-semibold">Add</span>
          </.link>
        </div>
        <p :if={length(@devices) <= 1} id="home-phone" class={["px-3 pt-3 text-meta", quiet_class()]}>
          Use Loopyard on your other devices: a phone signs in as you in about a minute.
        </p>
        <p class="px-3 pt-3 text-meta">
          <a
            href="/app/here"
            id="home-open-app"
            class={["browser-only focus-ring font-semibold", tone_class(:live)]}
          >
            Launch the app
          </a>
        </p>
      </.home_section>
      <.home_section id="home-ports" label="Ports" to={~p"/ports"}>
        <.link
          navigate={~p"/ports"}
          data-shell="push"
          class={["focus-ring mx-3 flex items-center gap-4 rounded-2xl p-1", hover_class()]}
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

  @doc "Ways to make the fleet bigger: another account, machine or device."
  def home_grow(assigns) do
    ~H"""
    <.home_section id="home-grow" label="Grow your fleet" to={~p"/machines/new"}>
      <div class="grid gap-3 px-3 sm:grid-cols-3">
        <.link
          :for={
            {to, sign, title, note} <- [
              {~p"/accounts/new", :plus, "Add a Claude account", "More inference to burn"},
              {~p"/machines/new", :laptop, "Add a machine", "More cores for more agents"},
              {~p"/people/devices/new", :phone, "Add a device", "Follow along from anywhere"}
            ]
          }
          navigate={to}
          data-shell="sheet"
          class={[
            "focus-ring flex items-center gap-3 rounded-2xl border border-dashed border-black/15 p-4 transition-colors dark:border-white/15",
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

  defp device_kind(name) do
    cond do
      name =~ ~r/iphone|android|phone/i -> :phone
      name =~ ~r/ipad|tablet/i -> :tablet
      true -> :laptop
    end
  end
end
