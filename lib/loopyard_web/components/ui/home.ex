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
  attr :all, :string, default: nil, doc: "the way to all of it, in words"
  attr :class, :any, default: nil
  slot :inner_block, required: true

  @doc "One thing on Home: its name, which opens its page, then its picture."
  def home_section(assigns) do
    ~H"""
    <section id={@id} class={["min-w-0", @class]}>
      <h2 class="mb-4 flex items-baseline justify-between gap-3 px-3">
        <.link navigate={@to} data-shell="push" class="focus-ring text-title font-semibold">
          {@label}
        </.link>
        <.link
          :if={@all}
          navigate={@to}
          data-shell="push"
          class={[
            "focus-ring text-meta",
            quiet_class(),
            "hover:text-neutral-900 dark:hover:text-neutral-100"
          ]}
        >
          {@all} →
        </.link>
      </h2>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :fleet, :map, required: true
  attr :people, :list, default: []
  attr :me, :any, default: nil

  @doc """
  The agents as a field: one pill each, whoever needs a person first, then
  whoever works, tinted; the rest grey. Each opens its conversation.
  """
  def home_agents(assigns) do
    agents = assigns.fleet.agents
    tone = fn row -> row.status |> status_words() |> elem(1) end
    asking = Enum.filter(agents, &(tone.(&1) == :ask))
    working = Enum.filter(agents, &(tone.(&1) == :live))
    rest = (agents -- asking) -- working
    shown = Enum.take(asking ++ working ++ rest, 12)

    assigns =
      assign(assigns,
        all: length(agents),
        asking: length(asking),
        working: length(working),
        shown: Enum.map(shown, &{&1, tone.(&1)}),
        more: length(agents) - length(shown),
        here: here(assigns.people, assigns.me, agents)
      )

    ~H"""
    <.home_section id="home-agents" label="Agents" to={~p"/fleet"} all={"All #{@all}"}>
      <p class="px-3 pb-4 text-lead">
        <span class={["font-semibold", @working > 0 && tone_class(:live)]}>
          {@working} working
        </span>
        <span :if={@asking > 0} class={["font-semibold", tone_class(:ask)]}>
          · {@asking} {if @asking == 1, do: "needs", else: "need"} you
        </span>
        <span class={quiet_class()}>
          {if @working == 0 and @asking == 0, do: "· all quiet", else: "of #{@all}"}
        </span>
      </p>
      <div class="flex flex-wrap gap-2 px-3">
        <.link
          :for={{row, tone} <- @shown}
          navigate={~p"/agents/#{row.agent.id}"}
          data-shell="inline"
          title={elem(status_words(row.status), 0)}
          class={[
            "focus-ring inline-flex min-h-11 max-w-full items-center gap-2 rounded-full px-4 text-body font-semibold transition-colors",
            pill_class(tone)
          ]}
        >
          <.lamp tone={tone != :quiet && tone} />
          <span class="truncate">{row.agent.name}</span>
        </.link>
        <.link
          :if={@more > 0}
          navigate={~p"/fleet"}
          class={[
            "focus-ring inline-flex min-h-11 items-center rounded-full px-4 text-body",
            quiet_class(),
            hover_class()
          ]}
        >
          +{@more} more
        </.link>
      </div>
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

  # Grey at rest, a soft tint while live, brighter under a pointer.
  defp pill_class(:ask),
    do:
      "bg-brand-flame/15 text-brand-flame hover:bg-brand-flame/25 dark:bg-brand-flame-bright/15 dark:text-brand-flame-bright"

  defp pill_class(:live),
    do:
      "bg-brand-iris/15 text-brand-iris hover:bg-brand-iris/25 dark:bg-brand-iris-bright/15 dark:text-brand-iris-bright"

  defp pill_class(:bad),
    do: ["bg-brand-rose/15 hover:bg-brand-rose/25 dark:bg-brand-rose-bright/15", tone_class(:bad)]

  defp pill_class(_), do: [inset_class(), "hover:bg-black/10 dark:hover:bg-white/15"]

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
    <.home_section id="home-inference" label="Inference" to={~p"/accounts"} all="Accounts">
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

  defp stroke_shade(0), do: "stroke-brand-iris dark:stroke-brand-iris-bright"
  defp stroke_shade(1), do: "stroke-brand-iris/55 dark:stroke-brand-iris-bright/55"
  defp stroke_shade(2), do: "stroke-brand-iris/30 dark:stroke-brand-iris-bright/30"
  defp stroke_shade(n), do: if(rem(n, 2) == 1, do: stroke_shade(1), else: stroke_shade(2))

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
            is_number(v[:mem_used_kb]) && is_number(total) && total > 0 && v[:mem_used_kb] / total
        }
      end

    assigns = assign(assigns, chips: chips)

    ~H"""
    <.home_section id="home-machines" label="Machines" to={~p"/machines"} all="Machines">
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

  defp device_kind(name) do
    cond do
      name =~ ~r/iphone|android|phone/i -> :phone
      name =~ ~r/ipad|tablet/i -> :tablet
      true -> :laptop
    end
  end
end
