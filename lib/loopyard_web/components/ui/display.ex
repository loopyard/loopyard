defmodule LoopyardWeb.UI.Display do
  @moduledoc """
  How things are shown on a page: tiles in a grid, a box of rows,
  label and value facts, a block of code, a lit figure, a limit's gauge. Each
  owns its surface, its words' tones and its spacing inside; the page says
  only what goes in it.
  """
  use Phoenix.Component
  use LoopyardWeb, :verified_routes

  import LoopyardWeb.UI.Look
  import LoopyardWeb.UI.Words
  import LoopyardWeb.UI.Graph

  # --- grids of tiles ---

  attr :rest, :global
  slot :inner_block, required: true

  @doc "A grid of tiles: as many columns as fit at a tile's least width, on any screen."
  def tiles(assigns) do
    ~H"""
    <ul class="grid grid-cols-tiles gap-3" {@rest}>
      {render_slot(@inner_block)}
    </ul>
    """
  end

  attr :id, :string, default: nil
  attr :to, :string, default: nil, doc: "the thing's page; the whole tile opens it"
  attr :href, :string, default: nil, doc: "an address elsewhere, opened in a new window"
  attr :title, :string, required: true
  attr :literal, :boolean, default: false, doc: "the title is machine text: an address"
  attr :shell, :string, default: nil, doc: "how the native app opens `to` (`push`)"
  slot :state, doc: "at the end of the title's line"
  slot :line, doc: "a quiet line under the title; each its own, cut short with an ellipsis"
  slot :inner_block, doc: "under the lines: readings"
  slot :foot, doc: "at the bottom: links of their own, such as chips"

  @doc """
  The one tile every board is made of: a thing's name and state, the quiet
  lines that say what it is, its readings, and links to what it is with. The
  tile owns its padding and the spacing between those parts; the name is the
  link and the whole tile with it, so what is in the foot can link elsewhere.
  """
  def tile(assigns) do
    ~H"""
    <li
      id={@id}
      class={[
        "relative flex min-w-0 flex-col gap-4 overflow-hidden rounded-lg px-3 py-4",
        if(@to || @href, do: surface_link_class(), else: surface_class())
      ]}
    >
      <div class="min-w-0">
        <.heading name={@title} to={@to} href={@href} literal={@literal} shell={@shell}>
          {render_slot(@state)}
        </.heading>
        <%!-- Each line of facts is one line: a long one ends in an ellipsis
        rather than pushing the tile taller than its neighbours. A path is
        the caller's to cut short from its head (`literal`). --%>
        <p :for={line <- @line} class={["truncate text-meta", quiet_class()]}>
          {render_slot(line)}
        </p>
      </div>
      <div :if={@inner_block != []} class="space-y-4 [&:not(:has(*))]:hidden">
        {render_slot(@inner_block)}
      </div>
      <%!-- Positioned, so it sits over the name's link, which covers the tile. --%>
      <div :if={@foot != []} class="relative mt-auto flex flex-wrap gap-1.5">
        {render_slot(@foot)}
      </div>
    </li>
    """
  end

  attr :id, :string, default: nil
  attr :to, :string, required: true
  attr :name, :string, required: true
  attr :status, :map, required: true
  attr :folder, :string, default: nil
  attr :account, :string, default: nil

  @doc "An agent as a tile: its name and what it is doing, its folder and its account."
  def agent_tile(assigns) do
    ~H"""
    <%!-- In the app on a phone an agent takes the screen's place, so the
    agents stay one swipe to its left; it is not a screen pushed over this. --%>
    <.tile id={@id} to={@to} title={@name} shell="inline">
      <:state><.status status={@status} /></:state>
      <:line :if={@folder not in [nil, ""]}>
        <span class="literal block truncate">{@folder}</span>
      </:line>
      <:line :if={@account}>{@account}</:line>
    </.tile>
    """
  end

  attr :name, :string, required: true

  attr :to, :string,
    default: nil,
    doc: "the name is a link that covers the positioned box it is in"

  attr :href, :string, default: nil, doc: "the same, to an address elsewhere in a new window"
  attr :literal, :boolean, default: false
  attr :shell, :string, default: nil, doc: "how the native app opens `to`; `href` leaves it"
  slot :inner_block, doc: "its state"

  @doc """
  A thing's name, in the name voice, with its state at the end of the line.
  The name keeps at least half the width: a state too long to sit beside it
  goes to a line of its own.
  """
  def heading(assigns) do
    ~H"""
    <span class="flex flex-wrap items-center gap-x-3">
      <.link
        :if={@to || @href}
        navigate={@to}
        href={@href}
        target={@href && "_blank"}
        rel={@href && "noopener"}
        data-shell={if @href, do: "external", else: @shell}
        class={[
          "focus-ring min-w-0 grow basis-1/2 truncate text-body font-semibold after:absolute after:inset-0",
          @literal && "literal"
        ]}
      >
        {@name}<span :if={@href} aria-hidden="true"> ↗</span>
      </.link>
      <span
        :if={!@to && !@href}
        class={["min-w-0 grow basis-1/2 truncate text-body font-semibold", @literal && "literal"]}
      >
        {@name}
      </span>
      {render_slot(@inner_block)}
    </span>
    """
  end

  # --- a box of rows ---

  attr :class, :any, default: nil, doc: "how wide it may be"
  attr :rest, :global
  slot :inner_block, required: true

  @doc "A box of rows; each is a `row`."
  def rows(assigns) do
    ~H"""
    <ul class={[box_class(), @class]} {@rest}>
      {render_slot(@inner_block)}
    </ul>
    """
  end

  attr :navigate, :string, default: nil
  attr :patch, :string, default: nil
  attr :href, :string, default: nil
  attr :chevron, :boolean, default: false, doc: "it opens something further in"
  attr :tone, :atom, default: nil, values: [nil, :quiet, :link]
  attr :small, :boolean, default: false, doc: "a line that belongs to the row above it"
  attr :rest, :global, include: ~w(target rel phx-click phx-value-path)
  slot :icon, doc: "before what it says"
  slot :inner_block, required: true
  slot :trail, doc: "at the end: a state, a button"

  @doc """
  One row of a box: a link with `navigate`, `patch` or `href`, a button with
  `phx-click`, otherwise just a line. What it says is cut short when long.
  """
  def row(assigns) do
    assigns =
      assign(assigns,
        link?: !!(assigns.navigate || assigns.patch || assigns.href),
        press?: !!assigns.rest[:"phx-click"]
      )

    ~H"""
    <li>
      <.link
        :if={@link?}
        navigate={@navigate}
        patch={@patch}
        href={@href}
        class={[row_class(@small, @tone), "focus-ring", hover_class()]}
        {@rest}
      >
        <.row_inside icon={@icon} trail={@trail} chevron={@chevron} tone={@tone} inner={@inner_block} />
      </.link>
      <button
        :if={!@link? and @press?}
        type="button"
        class={[row_class(@small, @tone), "focus-ring w-full text-left", hover_class()]}
        {@rest}
      >
        <.row_inside icon={@icon} trail={@trail} chevron={@chevron} tone={@tone} inner={@inner_block} />
      </button>
      <div :if={!@link? and !@press?} class={row_class(@small, @tone)}>
        <.row_inside icon={@icon} trail={@trail} chevron={@chevron} tone={@tone} inner={@inner_block} />
      </div>
    </li>
    """
  end

  defp row_class(false, tone),
    do: ["flex min-h-11 items-center gap-3 px-3 py-1 text-body", row_tone(tone)]

  defp row_class(true, tone),
    do: ["flex min-h-11 items-center gap-2 px-3 py-1 text-meta md:min-h-9", row_tone(tone)]

  defp row_tone(:quiet), do: quiet_class()
  defp row_tone(:link), do: "text-brand-iris dark:text-brand-iris-bright"
  defp row_tone(_), do: nil

  attr :icon, :list, required: true
  attr :trail, :list, required: true
  attr :inner, :list, required: true
  attr :chevron, :boolean, required: true
  attr :tone, :atom, required: true

  defp row_inside(assigns) do
    ~H"""
    {render_slot(@icon)}
    <span class="min-w-0 flex-1 truncate">{render_slot(@inner)}</span>
    <span :if={@trail != []} class="flex-none">{render_slot(@trail)}</span>
    <span :if={@chevron} aria-hidden="true" class={["flex-none", @tone != :link && faint_class()]}>
      ›
    </span>
    """
  end

  attr :facts, :list,
    required: true,
    doc:
      "`{label, value}`, or `{label, value, :literal}` for machine text; one with no value is left out"

  attr :small, :boolean,
    default: false,
    doc: "to glance at beside something else: small type, no box, on the words' edge"

  attr :rest, :global

  @doc """
  What a thing is, as labels and values in a box: the labels in a column as
  wide as the longest, the values on one edge after it.
  """
  def facts(assigns) do
    assigns =
      assign(assigns,
        shown:
          for(
            fact <- assigns.facts,
            elem(fact, 1) not in [nil, "", false],
            do: {elem(fact, 0), elem(fact, 1), tuple_size(fact) == 3}
          )
      )

    ~H"""
    <dl
      class={[
        "grid grid-cols-pairs gap-x-4",
        if(@small, do: "text-meta", else: ["px-3 py-1.5 text-body", box_class()])
      ]}
      {@rest}
    >
      <%= for {label, value, literal} <- @shown do %>
        <dt class={[if(@small, do: "py-0.5", else: "py-1"), quiet_class()]}>{label}</dt>
        <dd class={[
          "min-w-0 break-words",
          if(@small, do: "py-0.5", else: "py-1"),
          literal && "literal"
        ]}>
          {value}
        </dd>
      <% end %>
    </dl>
    """
  end

  # --- code ---

  attr :kind, :atom,
    default: :block,
    values: [:block, :output, :bare],
    doc: "a line to copy, what a command printed, or code with no box"

  attr :max, :atom,
    default: nil,
    values: [nil, :short, :mid, :tall],
    doc: "scrolls past this height"

  attr :text, :string, required: true, doc: "given whole, so no stray space gets into the block"
  attr :class, :any, default: nil, doc: "where it sits: margin only"
  attr :rest, :global

  @doc "Code, a command or what one printed, as machine text, wrapping rather than running off."
  def code(assigns) do
    ~H"""
    <pre
      class={[
        "literal whitespace-pre-wrap break-words text-meta",
        code_box(@kind),
        code_max(@max),
        @class
      ]}
      {@rest}
    >{@text}</pre>
    """
  end

  defp code_box(:block), do: ["rounded-lg p-3", inset_class()]
  defp code_box(:output), do: ["rounded p-2", inset_class()]
  defp code_box(:bare), do: nil

  defp code_max(:short), do: "max-h-48 overflow-auto"
  defp code_max(:mid), do: "max-h-64 overflow-auto"
  defp code_max(:tall), do: "max-h-96 overflow-auto"
  defp code_max(nil), do: nil

  # --- figures ---

  attr :label, :string, required: true
  attr :tone, :atom, default: nil, doc: "lit in its state's colour; none, it stays dark"
  slot :inner_block, required: true, doc: "the figure"
  slot :note, doc: "a quiet line under the figure"
  slot :foot, doc: "under all of it: a gauge"

  @doc """
  An annunciator: one figure under its label, lit in its state's colour when
  it says something. The same padding as a tile.
  """
  def annunciator(assigns) do
    ~H"""
    <dl class={["min-w-0 overflow-hidden rounded-lg px-3 py-4", surface_class()]}>
      <dt class="placard truncate">{@label}</dt>
      <dd class={["truncate text-title font-semibold", @tone && tone_class(@tone)]}>
        {render_slot(@inner_block)}
      </dd>
      <dd :if={@note != []} class={["truncate text-meta", quiet_class()]}>{render_slot(@note)}</dd>
      <dd :if={@foot != []} class="pt-3">{render_slot(@foot)}</dd>
    </dl>
    """
  end

  attr :id, :string, default: nil
  slot :inner_block, required: true

  @doc "A row of annunciators: two across on a phone, four on a wide screen."
  def figures(assigns) do
    ~H"""
    <div id={@id} class="grid grid-cols-2 gap-3 lg:grid-cols-4 wide:grid-cols-tiles">
      {render_slot(@inner_block)}
    </div>
    """
  end

  # --- home: one summary for each thing Loopyard has ---

  attr :id, :string, required: true
  attr :to, :string, required: true
  attr :label, :string, required: true, doc: "what it summarises, which opens it"
  attr :all, :string, required: true, doc: "the way to the whole list, in words"
  slot :figure, required: true, doc: "the one figure read first"
  slot :inner_block, doc: "what makes the figure mean something"
  slot :foot, doc: "a link of its own, over the card's"

  @doc """
  One thing at a glance: its name, the figure read first at the page's
  largest size, what makes it mean something, and the way to all of it.
  The whole card opens its page; a link in the foot goes elsewhere.
  """
  def summary_card(assigns) do
    ~H"""
    <article
      id={@id}
      class={[
        "relative flex min-w-0 flex-col gap-5 rounded-2xl p-5 transition-colors",
        surface_link_class()
      ]}
    >
      <h2 class="flex items-center justify-between gap-3">
        <.link
          navigate={@to}
          data-shell="push"
          class="focus-ring text-body font-semibold after:absolute after:inset-0 after:rounded-2xl"
        >
          {@label}
        </.link>
        <span class={["text-meta", quiet_class()]}>{@all} →</span>
      </h2>
      <div class="min-w-0">{render_slot(@figure)}</div>
      <div :if={@inner_block != []} class="min-w-0 space-y-2">{render_slot(@inner_block)}</div>
      <div :if={@foot != []} class="relative mt-auto">{render_slot(@foot)}</div>
    </article>
    """
  end

  attr :fleet, :map, required: true

  attr :people, :list,
    default: [],
    doc: "`LoopyardWeb.Presence.people/0`: name and the agents open"

  attr :me, :any, default: nil

  @doc """
  The agents: how many work and need a person, and who, by name, each
  opening its conversation; then who else is here, and where.
  """
  def agents_summary(assigns) do
    agents = assigns.fleet.agents
    asking = Enum.filter(agents, & &1.status.waiting)
    working = Enum.filter(agents, &(&1.status |> status_words() |> elem(1) == :live))

    assigns =
      assign(assigns,
        all: length(agents),
        asking: asking,
        working: working,
        shown: Enum.take(asking ++ (working -- asking) ++ ((agents -- asking) -- working), 3),
        here:
          if Enum.any?(assigns.people, fn {name, _} ->
               not LoopyardWeb.Presence.same?(name, assigns.me)
             end) do
            for {name, ids} <- assigns.people do
              you? = LoopyardWeb.Presence.same?(name, assigns.me)
              {name, if(you?, do: "you", else: looking_at(ids, agents))}
            end
          else
            []
          end
      )

    ~H"""
    <.summary_card
      id="home-agents"
      to={~p"/fleet"}
      label="Agents"
      all={"All #{@all}"}
    >
      <:figure>
        <p class="flex flex-wrap items-baseline gap-x-3">
          <span class={["text-hero font-semibold tabular-nums", @working != [] && tone_class(:live)]}>
            {length(@working)} working
          </span>
          <span :if={@asking != []} class={["text-lead font-semibold", tone_class(:ask)]}>
            {length(@asking)} need you
          </span>
          <span :if={@asking == []} class={["text-body", quiet_class()]}>of {@all}</span>
        </p>
      </:figure>
      <p :if={@working == [] and @asking == []} class={["text-body", quiet_class()]}>
        All quiet. Nothing needs you.
      </p>
      <.link
        :for={row <- @shown}
        navigate={~p"/agents/#{row.agent.id}"}
        data-shell="inline"
        class={[
          "relative z-10 -mx-2 flex min-w-0 items-center gap-2 rounded-lg px-2 py-1 text-body",
          hover_class()
        ]}
      >
        <span class="min-w-0 flex-1 truncate font-semibold">{row.agent.name}</span>
        <.status status={row.status} />
      </.link>
      <p
        :if={@here != []}
        id="people-here"
        class={["flex flex-wrap gap-x-4 gap-y-1 pt-2 text-meta", quiet_class()]}
      >
        <span :for={{name, where} <- @here} class="flex items-center gap-1.5">
          <.lamp tone={:good} />
          <span class="font-semibold text-neutral-900 dark:text-neutral-100">{name}</span>
          {where}
        </span>
      </p>
    </.summary_card>
    """
  end

  attr :fleet, :map, required: true

  @doc """
  Inference, the thing being burned down: the fullest account's week read
  first, each account's week beside its name, and what was spent day by day.
  """
  def inference_summary(assigns) do
    rows = assigns.fleet.accounts
    top = Enum.max_by(rows, &week_of/1, fn -> nil end)
    trend = assigns.fleet.trend
    peak = trend |> Enum.map(& &1.usd) |> Enum.max(fn -> 0 end)

    assigns =
      assign(assigns,
        rows: rows,
        top: top,
        week: top && week_of(top),
        window: top && Enum.find(top.windows, &(&1.name == "seven_day")),
        bars: Enum.map(trend, &if(peak > 0, do: &1.usd / peak, else: 0))
      )

    ~H"""
    <.summary_card id="home-inference" to={~p"/accounts"} label="Inference" all="Accounts">
      <:figure>
        <p :if={@week} class="flex flex-wrap items-baseline gap-x-3">
          <span class={[
            "text-hero font-semibold tabular-nums",
            used_tone(@week) in [:warn, :bad] && tone_class(used_tone(@week))
          ]}>
            {percent_text(@week)}%
          </span>
          <span class={["text-body", quiet_class()]}>
            of the week on {@top.account.name}<span :if={@window && until(@window.resets_at)}>, resets {until(
              @window.resets_at
            )}</span>
          </span>
        </p>
        <p :if={!@week} class={["text-body", quiet_class()]}>
          {if @rows == [], do: "No accounts yet", else: "Shows after an agent's first turn"}
        </p>
      </:figure>
      <p :for={row <- @rows} class="flex items-center gap-3 text-meta">
        <span class="w-20 flex-none truncate">{row.account.name}</span>
        <.fill
          used={week_of(row)}
          look={:vivid}
          tone={used_tone(week_of(row)) in [:warn, :bad] && used_tone(week_of(row))}
          label={"The week on " <> row.account.name}
          class="min-w-0 flex-1"
        />
        <span class={["w-9 flex-none text-right tabular-nums", quiet_class()]}>
          {if week_of(row), do: "#{percent_text(week_of(row))}%", else: "–"}
        </span>
      </p>
      <div class="flex items-end gap-3 pt-2">
        <.spark
          bars={@bars}
          look={:vivid}
          label="Spent over the last seven days"
          class="h-8 min-w-0 flex-1"
        />
        <span class={["flex-none text-meta tabular-nums", quiet_class()]}>
          {money(@fleet.spent.day)} today · {money(@fleet.spent.week)} week
        </span>
      </div>
    </.summary_card>
    """
  end

  defp looking_at(ids, agents) do
    case for(row <- agents, row.agent.id in ids, do: row.agent.name) do
      [] -> "home"
      names -> "in " <> Enum.join(names, ", ")
    end
  end

  defp week_of(row) do
    case Enum.find(row.windows, &(&1.name == "seven_day")) || List.first(row.windows) do
      %{used: used} -> used
      nil -> nil
    end
  end

  attr :fleet, :map, required: true

  @doc "The machines: how many are attached, and how hard each is working."
  def machines_summary(assigns) do
    rigs =
      for m <- assigns.fleet.machines do
        v = (m.attached && Loopyard.Vitals.machine(m.machine.id)) || %{}
        cpus = v[:cpus]

        %{
          id: m.machine.id,
          name: m.machine.name || m.machine.id,
          on: m.attached,
          size:
            Enum.join(
              Enum.reject(
                [
                  is_integer(cpus) && "#{cpus} cores",
                  is_number(v[:mem_total_kb]) && "#{round(v[:mem_total_kb] / 1_048_576)} GB"
                ],
                &(!&1)
              ),
              " · "
            ),
          cpu:
            is_integer(cpus) && cpus > 0 && is_number(v[:cpu]) && min(v[:cpu] / (cpus * 100), 1.0),
          mem:
            is_number(v[:mem_used_kb]) && is_number(v[:mem_total_kb]) && v[:mem_total_kb] > 0 &&
              v[:mem_used_kb] / v[:mem_total_kb]
        }
      end

    assigns = assign(assigns, rigs: rigs, on: Enum.count(rigs, & &1.on))

    ~H"""
    <.summary_card id="home-machines" to={~p"/machines"} label="Machines" all="Machines">
      <:figure>
        <p class="flex flex-wrap items-baseline gap-x-3">
          <span class="text-hero font-semibold tabular-nums">{@on} attached</span>
          <span :if={length(@rigs) > @on} class={["text-body", tone_class(:bad)]}>
            {length(@rigs) - @on} offline
          </span>
        </p>
      </:figure>
      <div :for={rig <- @rigs} class="space-y-1.5">
        <p class="flex items-baseline justify-between gap-3 text-body">
          <span class="truncate font-semibold">{rig.name}</span>
          <span class={["flex-none text-meta", quiet_class()]}>{if rig.on,
            do: rig.size,
            else: "Offline"}</span>
        </p>
        <p
          :for={{word, used} <- [{"CPU", rig.cpu}, {"Memory", rig.mem}]}
          :if={rig.on}
          class="flex items-center gap-3 text-meta"
        >
          <span class={["w-20 flex-none", quiet_class()]}>{word}</span>
          <.fill
            used={used || nil}
            look={:vivid}
            tone={used && used >= 0.8 && busy_tone(used)}
            label={word <> " on " <> rig.name}
            class="min-w-0 flex-1"
          />
          <span class={["w-9 flex-none text-right tabular-nums", quiet_class()]}>
            {if used, do: "#{round(used * 100)}%", else: "–"}
          </span>
        </p>
      </div>
    </.summary_card>
    """
  end

  attr :devices, :list, required: true, doc: "this person's devices"
  attr :remote, :any, required: true, doc: "`Loopyard.Remote.status/0`"

  @doc "Where you use Loopyard from: your devices, and whether it reaches you away from home."
  def devices_summary(assigns) do
    assigns =
      assign(assigns,
        shown: assigns.devices |> Enum.sort_by(&(-(&1.last_seen_at || 0))) |> Enum.take(3),
        up: match?(%{up: true}, assigns.remote)
      )

    ~H"""
    <.summary_card id="home-devices" to={~p"/people"} label="Devices" all="People">
      <:figure>
        <p class="flex flex-wrap items-baseline gap-x-3">
          <span class="text-hero font-semibold tabular-nums">
            {length(@devices)} {if length(@devices) == 1, do: "device", else: "devices"}
          </span>
          <span class={["text-body", if(@up, do: tone_class(:good), else: quiet_class())]}>
            {if @up, do: "reachable anywhere", else: "at home only"}
          </span>
        </p>
      </:figure>
      <div :if={length(@devices) <= 1} id="home-phone" class="space-y-1">
        <p class="text-body font-semibold">Use Loopyard on your other devices</p>
        <p class={["text-meta", quiet_class()]}>
          A phone, a tablet or another computer signs in as you in about a minute. No password.
        </p>
      </div>
      <p :for={device <- @shown} class="flex items-baseline justify-between gap-3 text-body">
        <span class="truncate font-semibold">{device.name}</span>
        <span class={["flex-none text-meta", quiet_class()]}>{ago(device.last_seen_at) || "–"}</span>
      </p>
      <:foot>
        <p class="flex flex-wrap gap-x-5 gap-y-1 text-meta font-semibold">
          <.link navigate={~p"/people/devices/new"} class={["focus-ring", tone_class(:live)]}>
            Add a device
          </.link>
          <a
            href="/app/here"
            id="home-open-app"
            class={["browser-only focus-ring", tone_class(:live)]}
          >
            Launch the app
          </a>
        </p>
      </:foot>
    </.summary_card>
    """
  end

  attr :fleet, :map, required: true, doc: "from `Loopyard.Fleet.snapshot/0`"
  attr :id, :string, default: nil

  @doc """
  The fleet in four figures: how many agents are working, how many wait for
  a person, what was spent in a day, and the fullest limit of any account.
  """
  def fleet_figures(assigns) do
    assigns =
      assign(assigns,
        working: fleet_working(assigns.fleet.agents),
        waiting: Enum.filter(assigns.fleet.agents, & &1.status.waiting),
        up: Enum.count(assigns.fleet.agents, & &1.proc),
        fullest: fullest(assigns.fleet.accounts)
      )

    ~H"""
    <.figures id={@id}>
      <.annunciator label="Working" tone={@working > 0 && :live}>
        {@working} of {length(@fleet.agents)}
        <:note>{@up} {if @up == 1, do: "process", else: "processes"} up</:note>
      </.annunciator>
      <.annunciator label="Need you" tone={@waiting != [] && :ask}>
        {length(@waiting)}
        <:note>
          {if @waiting == [],
            do: "Nothing is waiting",
            else: Enum.map_join(@waiting, ", ", & &1.agent.name)}
        </:note>
      </.annunciator>
      <.annunciator label="Spent, 24 h">
        {money(@fleet.spent.day)}
        <:note>{money(@fleet.spent.hour)} in the last hour</:note>
      </.annunciator>
      <.annunciator
        label="Fullest limit"
        tone={@fullest && elem(@fullest, 1).used >= Loopyard.Fleet.low() && :warn}
      >
        <%= if @fullest do %>
          {percent_text(elem(@fullest, 1).used)}%
        <% else %>
          None yet
        <% end %>
        <:note>
          <%= if @fullest do %>
            {elem(@fullest, 0).account.name} · {window_name(elem(@fullest, 1).name)}
          <% else %>
            Shows after an agent's first turn
          <% end %>
        </:note>
      </.annunciator>
    </.figures>
    """
  end

  attr :fleet, :map, required: true
  attr :id, :string, default: nil

  @doc "Whether another account is needed, in a sentence under the figures; nothing when not."
  def fleet_advice(assigns) do
    assigns = assign(assigns, advice: advice(assigns.fleet.advice))

    ~H"""
    <p
      :if={@advice}
      id={@id}
      role="status"
      class={["px-3 pt-6 text-body", tone_class(elem(@advice, 0))]}
    >
      {elem(@advice, 1)}
      <%!-- Underlined in the sentence's own colour: here colour is the state. --%>
      <.link :if={elem(@advice, 2)} navigate={~p"/accounts"} class="underline">
        Add an account
      </.link>
    </p>
    """
  end

  @doc "How many of the fleet's agents are working now."
  def fleet_working(agents),
    do: Enum.count(agents, &(&1.status |> status_words() |> elem(1) == :live))

  # The fullest limit window of any account: `{account row, window}` or nil.
  defp fullest(accounts) do
    for(row <- accounts, window <- Enum.take(row.windows, 1), do: {row, window})
    |> Enum.max_by(fn {_row, window} -> window.used end, fn -> nil end)
  end

  # Whether another account is needed, in a sentence. `{tone, text, link?}`.
  defp advice(:none), do: nil
  defp advice(:first), do: {:quiet, "No accounts yet. An agent runs on a Claude account.", true}

  defp advice({:all_out, resets_at}) do
    wait = if resets_at, do: " The first one resets #{until(resets_at)}.", else: ""
    {:bad, "Every account is at its limit.#{wait} Add another to keep agents working.", true}
  end

  defp advice(:all_low) do
    {:warn,
     "Every account is over #{round(Loopyard.Fleet.low() * 100)}% of a limit. " <>
       "Add another before agents have to stop.", true}
  end

  defp advice({:stranded, rows, to}) do
    names = Enum.map_join(rows, ", ", & &1.account.name)
    agents = rows |> Enum.map(& &1.agents) |> Enum.sum()
    is = if length(rows) == 1, do: "is at its limit", else: "are at their limits"

    {:warn,
     "#{names} #{is} with #{if agents == 1, do: "1 agent", else: "#{agents} agents"} on it. " <>
       "#{to.account.name} has room: move them from each agent's page.", false}
  end

  attr :used, :any, required: true, doc: "how full, 0 to 1; nil leaves the track empty"
  attr :tone, :atom, default: nil, doc: "the fill's state; none, the ink of a plain amount"
  attr :label, :string, required: true, doc: "what it measures, for a reader"
  attr :class, :any, default: nil, doc: "where it sits: margin only"

  @doc "A gauge: how full a thing is, as the app's one fill (`LoopyardWeb.UI.Graph.fill/1`)."
  def gauge(assigns) do
    ~H"""
    <.fill
      used={@used}
      tone={@tone in [:warn, :bad] && @tone}
      look={:vivid}
      label={@label}
      class={@class}
    />
    """
  end

  attr :label, :string, required: true
  attr :value, :string, default: nil, doc: "the figure, at the end of the line"
  attr :used, :any, default: nil, doc: "how full, 0 to 1, for a gauge under the line"
  attr :track, :boolean, default: false, doc: "the gauge's track even when nothing is known"
  attr :tone, :atom, default: nil, doc: "the gauge's state"
  slot :inner_block, doc: "another bar in place of the gauge"
  slot :note, doc: "a quiet line under it all"

  @doc """
  A reading: what is measured in the label voice and its figure on one line,
  its gauge under it, and maybe a quiet line under that.
  """
  def reading(assigns) do
    ~H"""
    <div class="min-w-0">
      <p class="flex items-baseline gap-3">
        <span class="placard min-w-0 flex-1 truncate">{@label}</span>
        <span class="whitespace-nowrap text-meta">{@value || "–"}</span>
      </p>
      <.gauge :if={@used || @track} used={@used} tone={@tone} label={@label} class="mt-1.5" />
      <div :if={@inner_block != []} class="mt-1.5">{render_slot(@inner_block)}</div>
      <p :if={@note != []} class={["break-words pt-1 text-meta", quiet_class()]}>
        {render_slot(@note)}
      </p>
    </div>
    """
  end

  attr :points, :list,
    required: true,
    doc: "`[%{at, usd}]`, oldest first, as `Loopyard.Fleet.trend/2`"

  attr :label, :string, default: "Spent over the last 7 days"
  attr :class, :any, default: nil

  @doc """
  What was spent over the week, as a row of thin bars, one per six hours,
  each rising from one baseline as far as that stretch cost. Each bar says
  its stretch and figure to a pointer resting on it. A week of nothing is
  the baseline alone.
  """
  def spend_bars(assigns) do
    points = assigns.points
    top = points |> Enum.map(& &1.usd) |> Enum.max(fn -> 0 end)
    end_at = if points != [], do: List.last(points).at + 6 * 3_600_000, else: 0

    bars =
      for p <- points,
          do: %{
            h: if(top > 0, do: p.usd / top, else: 0),
            title: "#{stretch_name(p.at, end_at)}: #{money(p.usd)}"
          }

    assigns = assign(assigns, bars: bars)

    ~H"""
    <.spark
      bars={@bars}
      look={:vivid}
      label={@label}
      class={["h-8 w-full", @class]}
      data-spend-bars
    />
    """
  end

  # Where a stretch sits, counted back from the end of the newest one (now).
  defp stretch_name(at, end_at) do
    case div(end_at - at, 3_600_000) do
      6 -> "Last 6 h"
      from -> "#{from}–#{from - 6} h ago"
    end
  end

  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :note, :string, default: nil
  attr :tone, :atom, default: nil
  attr :class, :any, default: nil
  slot :inner_block, doc: "a small picture of it under the figure"

  @doc "One figure to read at a glance: what it is, small, over the number, big."
  def figure(assigns) do
    ~H"""
    <div class={["min-w-0", @class]}>
      <dt class={["truncate text-meta", quiet_class()]}>{@label}</dt>
      <dd class={["truncate text-title font-semibold tabular-nums", @tone && tone_class(@tone)]}>
        {@value}
      </dd>
      <dd :if={@note} class={["truncate text-meta", quiet_class()]}>{@note}</dd>
      <dd :if={@inner_block != []} class="pt-1.5">{render_slot(@inner_block)}</dd>
    </div>
    """
  end

  attr :window, :map, required: true

  @doc """
  One limit window of an account, to take in at a glance: its name, how
  much of it is used, when it starts again, and a calm bar filled as far as
  is used. The same wherever a window is shown; no warning colours.
  """
  def meter(assigns) do
    ~H"""
    <div class="min-w-0" data-window={@window.name}>
      <p class="flex items-baseline gap-2 text-meta">
        <span class="min-w-0 flex-1 truncate">{first_up(window_name(@window.name))}</span>
        <span :if={until(@window.resets_at)} class={["whitespace-nowrap", quiet_class()]}>
          resets {until(@window.resets_at)}
        </span>
        <span class="w-10 flex-none whitespace-nowrap text-right tabular-nums">
          {percent_text(@window.used)}%
        </span>
      </p>
      <.fill
        used={@window.used}
        tone={window_alarm(@window)}
        look={:vivid}
        label={window_name(@window.name) <> " used"}
        class="mt-1"
      />
    </div>
    """
  end

  # The first letter a capital, the rest as written ("The week (Fable)").
  defp first_up(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest
  defp first_up(other), do: other

  @doc "An account's windows in the order they are read: the short one, the week, then any other."
  def windows_in_order(windows) do
    Enum.sort_by(windows, fn w ->
      case w.name do
        "five_hour" -> {0, w.name}
        "seven_day" -> {1, w.name}
        "seven_day_overage_included" -> {3, w.name}
        name -> {2, name}
      end
    end)
  end

  attr :accounts, :list, required: true, doc: "every account there is"
  attr :rest, :global

  @doc """
  The week across every account, at a glance: what is left, and the pool's
  bar. A link to the accounts, for the top of the rail.
  """
  def week(assigns) do
    assigns = assign(assigns, parts: pool_parts(assigns.accounts))

    ~H"""
    <.link
      :if={@parts != []}
      navigate="/accounts"
      data-week
      class={["focus-ring mb-2 block rounded-lg py-2", hover_class()]}
      {@rest}
    >
      <.pool_bar parts={@parts} />
    </.link>
    """
  end

  @doc "How much of the week is left across the accounts, 0 to 1, or nil before any is read."
  def week_used_share(accounts) do
    known = accounts |> pool_parts() |> Enum.filter(& &1.used)
    if known != [], do: Enum.sum(Enum.map(known, & &1.used)) / length(known)
  end

  @doc "How much of the week is used across the accounts, in words, or nil before any is read."
  def week_used(accounts) do
    if share = week_used_share(accounts), do: "#{percent_text(share)}% used"
  end

  @doc """
  The tone of anything filled as it is used, the same on every bar: room,
  then getting tight from three quarters, then nearly gone from nine tenths.
  """
  def used_tone(nil), do: nil
  def used_tone(used) when used >= 0.9, do: :bad
  def used_tone(used) when used >= 0.75, do: :warn
  def used_tone(_used), do: :good

  attr :id, :string, default: nil
  attr :title, :string, required: true, doc: "what is not here yet, plainly"
  slot :inner_block, required: true, doc: "what this place is for, in a sentence or two"
  slot :try, doc: "words to say to an agent that would put something here"
  slot :action, doc: "the one next step, as a button or link"

  @doc """
  A place with nothing in it yet. It never just says so: it says what the
  place is for, and gives the one thing to do next (words to say to an
  agent, or a button), so nobody is left standing. The same on every page.
  """
  def empty(assigns) do
    ~H"""
    <div id={@id} data-empty class="max-w-xl px-3 py-6">
      <h2 class="text-lead font-semibold">{@title}</h2>
      <div class={["pt-2 text-body", quiet_class()]}>{render_slot(@inner_block)}</div>
      <div :if={@try != []} class="pt-5">
        <p class="placard">Try saying to an agent</p>
        <p class={["mt-2 rounded-lg px-4 py-3 text-body", inset_class()]}>
          {render_slot(@try)}
        </p>
      </div>
      <div :if={@action != []} class="flex flex-wrap gap-2 pt-5">{render_slot(@action)}</div>
    </div>
    """
  end

  attr :parts, :list,
    required: true,
    doc: "one share (0 to 1, or nil when not read) per part of the whole"

  attr :label, :string, required: true
  attr :title, :string, default: nil
  attr :class, :any, default: nil
  slot :inner_block, doc: "what sits in its middle (an icon); the figure when empty"

  @doc """
  A ring to take in at a glance: what is used of a whole, in the stronger
  shade on a lighter track, the figure in its middle. A whole made of parts
  (the week across three accounts) is a ring of that many arcs, each filled
  as far as its own part is used. Calm: no warning colours, and it moves
  only when the figure does.
  """
  def ring(assigns) do
    parts = assigns.parts
    n = max(length(parts), 1)
    gap = if n > 1, do: 3.0, else: 0.0
    span = 100 / n

    arcs =
      for {used, i} <- Enum.with_index(parts) do
        len = span - gap
        %{start: i * span + gap / 2, len: len, fill: len * min(used || 0, 1)}
      end

    known = Enum.reject(parts, &is_nil/1)
    share = if known != [], do: Enum.sum(known) / length(known)
    assigns = assign(assigns, arcs: arcs, share: share && percent(share))

    ~H"""
    <span
      class={["relative inline-flex aspect-square items-center justify-center", @class]}
      role="meter"
      aria-label={@title || @label}
      aria-valuemin="0"
      aria-valuemax="100"
      aria-valuenow={@share}
    >
      <svg class="absolute inset-0 h-full w-full -rotate-90" viewBox="0 0 36 36" aria-hidden="true">
        <circle
          :for={arc <- @arcs}
          cx="18"
          cy="18"
          r="15.5"
          fill="none"
          stroke-width="3.5"
          pathLength="100"
          class="stroke-black/10 dark:stroke-white/15"
          stroke-dasharray={"#{fmt(arc.len)} #{fmt(100 - arc.len)}"}
          stroke-dashoffset={fmt(-arc.start)}
        />
        <circle
          :for={arc <- @arcs}
          :if={arc.fill > 0}
          cx="18"
          cy="18"
          r="15.5"
          fill="none"
          stroke-width="3.5"
          pathLength="100"
          class="stroke-brand-iris transition-[stroke-dasharray] duration-700 dark:stroke-brand-iris-bright"
          stroke-dasharray={"#{fmt(arc.fill)} #{fmt(100 - arc.fill)}"}
          stroke-dashoffset={fmt(-arc.start)}
        />
      </svg>
      <span :if={@inner_block != []} class="relative">{render_slot(@inner_block)}</span>
      <span :if={@inner_block == []} class="relative text-meta tabular-nums leading-none">
        {if @share, do: @share, else: "–"}
      </span>
    </span>
    """
  end

  defp fmt(x), do: :erlang.float_to_binary(x * 1.0, decimals: 2)

  attr :accounts, :list, required: true, doc: "every account there is"
  attr :class, :any, default: nil

  @doc """
  The week across the accounts as one fill: how much of it is used, the
  accounts averaged. In colour only when that is exceptional (`week_tone/1`).
  """
  def week_stack(assigns) do
    assigns =
      assign(assigns, share: week_used_share(assigns.accounts), tone: week_tone(assigns.accounts))

    ~H"""
    <.fill
      used={@share}
      tone={@tone}
      look={:vivid}
      label={"The week used across accounts: " <> (week_used(@accounts) || "not read yet")}
      class={@class}
    />
    """
  end

  attr :accounts, :list, required: true, doc: "every account there is"
  attr :class, :any, default: nil

  @doc """
  The week as one bar, the thing being burned down: each account an equal
  share of it, its used part first, then what it has left, so every
  account's tokens used come first, side by side, then every account's
  left. Each piece is named for a pointer resting on it.
  """
  def week_slices(assigns) do
    parts = pool_parts(assigns.accounts)
    n = max(length(parts), 1)

    pieces =
      for(p <- parts, p.used && p.used > 0, do: {p, :used, p.used / n}) ++
        for(p <- parts, do: {p, :left, (1 - (p.used || 0)) / n})

    assigns = assign(assigns, pieces: Enum.reject(pieces, fn {_, _, w} -> w <= 0 end))

    ~H"""
    <span
      class={["flex h-1.5 gap-px overflow-hidden rounded-full", @class]}
      role="img"
      aria-label={"The week used across accounts: " <> (week_used(@accounts) || "not read yet")}
    >
      <span
        :for={{part, kind, width} <- @pieces}
        title={
          part.account.name <>
            if(kind == :used,
              do: ": #{percent_text(part.used)}% used",
              else: ": #{percent_text(1 - (part.used || 0))}% left"
            )
        }
        class={[
          "block h-full",
          if(kind == :used,
            do: lamp_class((part.tone in [:warn, :bad] && part.tone) || :live),
            else: "bg-black/10 dark:bg-white/15"
          )
        ]}
        style={"width: #{Float.round(width * 100, 2)}%"}
      ></span>
    </span>
    """
  end

  @doc "The week across the accounts, as a tone only when exceptional: every account out, or nine tenths gone."
  def week_tone(accounts) do
    parts = pool_parts(accounts)
    share = week_used_share(accounts)

    cond do
      parts != [] and Enum.all?(parts, & &1.out) -> :bad
      share && share >= 0.9 -> :warn
      true -> nil
    end
  end

  # A limit window's tone, only when exceptional: out, or nine tenths used.
  defp window_alarm(%{used: used} = window) do
    cond do
      window[:status] == "rejected" or used >= 1 -> :bad
      used >= 0.9 -> :warn
      true -> nil
    end
  end

  attr :accounts, :list, required: true, doc: "every account there is"
  attr :class, :any, default: "h-5 w-5"

  @doc """
  The week as a ring the size of an icon: one stretch per account, each
  filled as far as that account is used, so the whole ring reads as how
  much of the week is gone. What it leads to has the figures.
  """
  def week_ring(assigns) do
    parts = pool_parts(assigns.accounts)
    count = max(length(parts), 1)
    gap = if count > 1, do: 6, else: 0
    span = 100 / count - gap
    known = Enum.filter(parts, & &1.used)
    left = known != [] && 1 - Enum.sum(Enum.map(known, & &1.used)) / length(known)

    arcs =
      for {part, at} <-
            Enum.with_index(if(parts == [], do: [%{used: nil, tone: nil}], else: parts)) do
        %{at: at * 100 / count + gap / 2, used: part.used && span * part.used, tone: part.tone}
      end

    assigns = assign(assigns, arcs: arcs, span: span, left: left, known: length(known))

    ~H"""
    <svg
      data-week
      class={@class}
      viewBox="0 0 20 20"
      fill="none"
      stroke-width="3"
      role="img"
      aria-label={
        if @left,
          do: "#{percent_text(1 - @left)}% of the week used across #{@known} accounts",
          else: "Accounts"
      }
    >
      <g transform="rotate(-90 10 10)">
        <%= for arc <- @arcs do %>
          <circle
            cx="10"
            cy="10"
            r="7.5"
            pathLength="100"
            class="stroke-black/15 dark:stroke-white/20"
            stroke-dasharray={"#{Float.round(@span * 1.0, 2)} 100"}
            stroke-dashoffset={-Float.round(arc.at * 1.0, 2)}
          />
          <circle
            :if={arc.used && arc.used > 0}
            cx="10"
            cy="10"
            r="7.5"
            pathLength="100"
            stroke="currentColor"
            class={tone_class(arc.tone)}
            stroke-dasharray={"#{Float.round(arc.used * 1.0, 2)} 100"}
            stroke-dashoffset={-Float.round(arc.at * 1.0, 2)}
          />
        <% end %>
      </g>
    </svg>
    """
  end

  attr :parts, :list, required: true, doc: "from `pool_parts/1`"

  # How much of the week is used across the accounts: the calm bar (used,
  # then left, a box an account in each) and the figure beside it.
  defp pool_bar(assigns) do
    known = Enum.filter(assigns.parts, & &1.used)
    used = known != [] && Enum.sum(Enum.map(known, & &1.used)) / length(known)
    assigns = assign(assigns, used: used, accounts: Enum.map(assigns.parts, & &1.account))

    ~H"""
    <div class="flex items-center gap-3 px-3">
      <.week_stack accounts={@accounts} class="min-w-0 flex-1" />
      <span class={["whitespace-nowrap text-meta", quiet_class()]}>
        {if @used, do: "#{percent_text(@used)}% used", else: "–"}
      </span>
    </div>
    """
  end

  defp pool_parts(accounts) do
    Enum.map(accounts, fn account ->
      week = Enum.find(Loopyard.Accounts.windows(account), &(&1.name == "seven_day"))
      out = Loopyard.Accounts.out?(account)

      %{
        account: account,
        used: if(out, do: 1.0, else: week && min(max(week.used, 0.0), 1.0)),
        out: out,
        tone: if(out, do: :bad, else: week && window_tone(week))
      }
    end)
  end

  attr :accounts, :list, required: true, doc: "every account there is"
  attr :current, :any, default: nil, doc: "the id of the account in use here"

  @doc """
  The accounts as one pool: how much of the week is left across them, a bar
  with one stretch per account filled as far as that account has left, and
  each account as a row that leads to its page.
  """
  def pool(assigns) do
    assigns = assign(assigns, parts: pool_parts(assigns.accounts))

    ~H"""
    <div data-pool>
      <.pool_bar parts={@parts} />
      <.rows class="mt-2">
        <.row :for={part <- @parts} navigate={"/accounts/#{part.account.id}"} chevron>
          <span class="block truncate">
            <span class="capitalize">{part.account.name}</span>
            <span :if={part.account.id == @current} class={["text-meta", quiet_class()]}>
              &nbsp;in use here
            </span>
          </span>
          <span
            :if={part.account.login not in [nil, ""]}
            class={["literal block truncate text-meta", quiet_class()]}
          >
            {part.account.login}
          </span>
          <:trail>
            <span class={["whitespace-nowrap text-meta", part.out && tone_class(:bad)]}>
              {cond do
                part.out -> "Out"
                part.used -> "#{percent_text(part.used)}% used"
                true -> "Not read"
              end}
            </span>
          </:trail>
        </.row>
      </.rows>
    </div>
    """
  end

  @doc "How full a limit window is, as a tone."
  def window_tone(%{used: used} = window) do
    cond do
      window[:status] == "rejected" or used >= 1 -> :bad
      used >= Loopyard.Fleet.low() -> :warn
      true -> :good
    end
  end

  attr :to, :string, required: true
  attr :label, :string, required: true
  attr :tone, :atom, default: nil, doc: "a lamp in its state's colour"
  attr :state, :string, default: nil, doc: "the state in words, for a reader"

  @doc "A small link to one thing, with its lamp: an agent on an account or a machine."
  def chip(assigns) do
    ~H"""
    <.link
      navigate={@to}
      title={@label}
      class={[
        "focus-ring inline-flex min-h-11 min-w-0 max-w-full items-center gap-2 rounded px-2.5 text-meta md:min-h-8",
        inset_class(),
        "hover:bg-black/10 dark:hover:bg-white/15"
      ]}
    >
      <.lamp tone={@tone} />
      <span class="truncate">{@label}</span>
      <span :if={@state} class="sr-only">, {@state}</span>
    </.link>
    """
  end

  attr :label, :string, required: true, doc: "what the whole is, for a reader"
  attr :parts, :list, required: true, doc: "`%{label, kb, tone, to, note}`, one per part"
  attr :other_kb, :integer, default: nil, doc: "what everything else takes"
  attr :total_kb, :integer, default: nil, doc: "the whole; without it the parts fill the bar"
  attr :legend, :boolean, default: true, doc: "the parts as rows under the bar"

  @doc """
  A whole and what takes it: a bar with one segment per part, lit in that
  part's state, then everything else, then what is free; under it, the parts
  as rows, each a link, with their size.
  """
  def breakdown(assigns) do
    parts = Enum.filter(assigns.parts, &(is_integer(&1.kb) and &1.kb > 0))
    sum = parts |> Enum.map(& &1.kb) |> Enum.sum()
    other = max(assigns.other_kb || 0, 0)
    whole = max(assigns.total_kb || 0, sum + other)

    assigns =
      assign(assigns,
        shown: parts,
        other: other,
        whole: whole,
        free: assigns.total_kb && whole - sum - other
      )

    ~H"""
    <div>
      <div
        :if={@whole > 0}
        class="flex h-2 gap-px overflow-hidden rounded-full bg-black/10 dark:bg-white/15"
        role="img"
        aria-label={@label}
      >
        <div
          :for={part <- @shown}
          class={["h-full", lamp_class(part.tone)]}
          style={"width: #{share(part.kb, @whole)}%"}
          title={"#{part.label} · #{memory(part.kb)}"}
        >
        </div>
        <div
          :if={@other > 0}
          class={["h-full", "bg-neutral-400 dark:bg-neutral-500"]}
          style={"width: #{share(@other, @whole)}%"}
          title={"Everything else · #{memory(@other)}"}
        >
        </div>
      </div>
      <.rows :if={@legend and (@shown != [] or @other > 0)} class="mt-3">
        <.row :for={part <- @shown} navigate={part.to}>
          <:icon><.swatch class={lamp_class(part.tone)} /></:icon>
          {part.label}
          <span :if={part[:note] not in [nil, ""]} class={quiet_class()}>&nbsp; {part.note}</span>
          <:trail>{memory(part.kb)}</:trail>
        </.row>
        <.row :if={@other > 0}>
          <:icon><.swatch class="bg-neutral-400 dark:bg-neutral-500" /></:icon>
          <span class={soft_class()}>Everything else on the machine</span>
          <:trail>{memory(@other)}</:trail>
        </.row>
        <.row :if={@free && @free > 0}>
          <:icon><.swatch class="bg-black/10 dark:bg-white/15" /></:icon>
          <span class={soft_class()}>Free</span>
          <:trail>{memory(@free)}</:trail>
        </.row>
      </.rows>
    </div>
    """
  end

  attr :class, :any, required: true

  defp swatch(assigns) do
    ~H"""
    <span class={["h-2.5 w-2.5 flex-none rounded-sm", @class]} aria-hidden="true"></span>
    """
  end

  defp share(part, whole) when whole > 0, do: Float.round(part / whole * 100, 2)
  defp share(_part, _whole), do: 0

  # --- the fleet ---

  attr :rows, :list, required: true, doc: "`Loopyard.Fleet` agent rows"
  attr :prefix, :string, required: true, doc: "each row's id is this and its agent's id"

  attr :at, :integer,
    required: true,
    doc: "the snapshot's time, for how long a process has been up"

  attr :accounts, :list,
    default: [],
    doc: "the snapshot's account rows, to name each agent's; none, accounts are left out"

  attr :machines, :list, default: [], doc: "the snapshot's machines, to name each agent's"

  @doc """
  Agents as a board of tiles. Each says the agent's name, state and folder,
  how full its context is, what its process takes beside the largest on the
  board, what it spent in 24 hours, and its account and machine. The name
  opens the agent, and the whole tile with it; the process opens the
  process's page, the account and the machine their own.
  """
  def board(assigns) do
    biggest =
      assigns.rows
      |> Enum.map(&(Loopyard.Fleet.footprint(&1.proc) || 0))
      |> Enum.max(fn -> 0 end)

    assigns = assign(assigns, biggest: biggest)

    ~H"""
    <.tiles>
      <.board_tile
        :for={row <- @rows}
        id={@prefix <> row.agent.id}
        row={row}
        at={@at}
        biggest={@biggest}
        account={Enum.find(@accounts, &(&1.account.id == row.agent.account_id))}
        accounts?={@accounts != []}
        machine={Enum.find(@machines, &(&1.machine.id == row.agent.machine_id))}
      />
    </.tiles>
    """
  end

  attr :id, :string, required: true
  attr :row, :map, required: true
  attr :at, :integer, required: true
  attr :biggest, :integer, required: true
  attr :account, :map, default: nil
  attr :accounts?, :boolean, required: true
  attr :machine, :map, default: nil

  defp board_tile(assigns) do
    row = assigns.row
    {word, tone} = status_words(row.status)
    {pword, ptone} = process_state(Map.put(row, :fleet_at, assigns.at))
    kb = Loopyard.Fleet.footprint(row.proc)
    used = context_used(row.meter)

    assigns =
      assign(assigns,
        word: word,
        tone: tone,
        pword: pword,
        ptone: ptone,
        kb: kb,
        share: kb && assigns.biggest > 0 && kb / assigns.biggest,
        used: used,
        about:
          [ago(row.status.at), row.going > 0 && "#{row.going} inside", model_name(row.model)]
          |> Enum.filter(& &1)
          |> Enum.join(" · "),
        size: [child_processes(row.proc || %{}), cpu(row.proc || %{})] |> Enum.filter(& &1)
      )

    ~H"""
    <.tile id={@id} to={~p"/agents/#{@row.agent.id}"} title={@row.agent.name}>
      <:state><.state label={@word} tone={@tone} /></:state>
      <:line><span class="literal block truncate">{short_folder(@row.agent.folder)}</span></:line>
      <:line>{@about}</:line>
      <.reading
        label="Context"
        value={@used && "#{percent_text(@used)}%"}
        used={@used}
        track
        tone={@used && busy_tone(@used)}
      />
      <%!-- Positioned over the tile's link: the process has a page of its own. --%>
      <.link
        navigate={~p"/agents/#{@row.agent.id}/process"}
        class={["focus-ring relative -mx-2 -my-1 block rounded-lg px-2 py-1", hover_class()]}
      >
        <.reading label="Process" value={memory(@kb)} used={@share} track>
          <:note>
            <span class={tone_class(@ptone)}>{@pword}</span><span :for={bit <- @size}> · {bit}</span>
          </:note>
        </.reading>
      </.link>
      <.reading label="Spent in 24 h" value={money(@row.spent.day)}>
        <:note>{count(@row.spent.tokens)} tokens</:note>
      </.reading>
      <:foot>
        <.chip
          :if={@account}
          to={~p"/accounts/#{@account.account.id}"}
          label={@account.account.name}
          tone={elem(account_state(@account.state), 1)}
          state={elem(account_state(@account.state), 0)}
        />
        <span
          :if={@accounts? and !@account}
          class={["inline-flex min-h-11 items-center text-meta md:min-h-8", quiet_class()]}
        >
          No account
        </span>
        <.chip
          :if={@machine}
          to={~p"/machines/#{@machine.machine.id}"}
          label={@machine.machine.name}
          tone={if @machine.attached, do: :good, else: :bad}
          state={if @machine.attached, do: "Attached", else: "Offline"}
        />
      </:foot>
    </.tile>
    """
  end

  attr :id, :string, default: nil
  attr :row, :map, required: true, doc: "a `Loopyard.Fleet` account row"
  attr :agents, :list, required: true, doc: "the snapshot's agent rows; those on it are shown"

  @doc """
  An account as a tile: its state, each limit window as a gauge, what was
  spent on it, and the agents on it as chips, each opening its agent.
  """
  def account_tile(assigns) do
    {word, tone} = account_state(assigns.row.state)
    mine = Enum.filter(assigns.agents, &(&1.agent.account_id == assigns.row.account.id))
    assigns = assign(assigns, word: word, tone: tone, mine: mine)

    ~H"""
    <.tile id={@id} to={~p"/accounts/#{@row.account.id}"} title={@row.account.name}>
      <:state><.state label={@word} tone={@tone} /></:state>
      <%!-- The login on its own line: a long one is cut short, the counts are not. --%>
      <:line :if={@row.account.login not in [nil, ""]}>{@row.account.login}</:line>
      <:line>
        {[
          agents(@row.agents),
          @row.agents > 0 && "#{@row.working} working"
        ]
        |> Enum.filter(& &1)
        |> Enum.join(" · ")}
      </:line>
      <:line>
        {money(@row.spent.day)} in 24 h · {money(@row.spent.week)} in 7 days
      </:line>
      <.note :if={@row.windows == []} small quiet>
        Nothing used yet. It shows after an agent's first turn on this account.
      </.note>
      <.meter :for={window <- @row.windows} window={window} />
      <:foot :if={@mine != []}>
        <.agent_chip :for={agent <- @mine} row={agent} />
      </:foot>
    </.tile>
    """
  end

  attr :id, :string, default: nil
  attr :row, :map, required: true, doc: "an account's line of `Loopyard.Fleet`"
  attr :agents, :list, required: true, doc: "every agent's line of `Loopyard.Fleet`"

  @doc """
  An account as the Accounts page shows it: what is left of its week, big,
  as a battery is read, then its usage credit, what is running on it and
  what it has cost. One card per account; a phone has them one above another.
  """
  def account_card(assigns) do
    credit = Loopyard.Accounts.credit?(assigns.row.account)
    # Its plan spent but credit allowed is not "at its limit": it still runs.
    {word, tone} =
      if credit, do: {"On credit", :warn}, else: account_state(assigns.row.state)

    mine = Enum.filter(assigns.agents, &(&1.agent.account_id == assigns.row.account.id))
    week = Enum.find(assigns.row.windows, &(&1.name == "seven_day"))
    used = week && week.used
    statuses = Enum.map(mine, & &1.status)

    assigns =
      assign(assigns,
        word: word,
        tone: tone,
        mine: mine,
        credit: credit,
        used: used,
        running:
          [
            assigns.row.agents > 0 && "#{assigns.row.working} working",
            count_of(statuses, :agents, "sub-agent"),
            count_of(statuses, :commands, "command")
          ]
          |> Enum.filter(& &1)
          |> Enum.join(" · ")
      )

    ~H"""
    <li id={@id} class={["relative flex min-w-0 flex-col rounded-lg px-4 py-4", surface_link_class()]}>
      <.link
        navigate={"/accounts/" <> @row.account.id}
        class="focus-ring absolute inset-0 rounded-lg"
        aria-label={@row.account.name}
      ></.link>
      <div class="flex items-start gap-3">
        <div class="min-w-0 flex-1">
          <p class="truncate text-lead font-semibold">{@row.account.name}</p>
          <p :if={@row.account.login not in [nil, ""]} class={["truncate text-meta", quiet_class()]}>
            {@row.account.login}
          </p>
        </div>
        <.state label={@word} tone={@tone} />
      </div>

      <%!-- Every limit Claude reports for it, each one line and one calm
      bar: the short window, the week, any a model has of its own, the usage
      credit. None is left out: an account can be nearly out of its five
      hours with half its week left. --%>
      <div :if={@row.windows != []} class="mt-4 space-y-2.5" data-limits>
        <.meter :for={window <- windows_in_order(@row.windows)} window={window} />
      </div>
      <p :if={@credit} class={["mt-3 text-meta", quiet_class()]}>
        Its plan is used up until it resets. It can still run on credit, which is billed.
      </p>
      <p :if={@row.state == :refused} class="mt-4 text-body text-red-600 dark:text-red-400">
        {@row.account.check["error"]}
      </p>
      <p :if={!@used and @row.state != :refused} class={["mt-4 text-body", quiet_class()]}>
        Asking Claude what it has left…
      </p>
      <%!-- What it has cost and what runs on it, as figures in a row, then
      the week's spend drawn under them. --%>
      <dl class="mt-5 grid grid-cols-3 gap-x-4 border-t border-black/5 pt-4 dark:border-white/10">
        <.figure label="Today" value={money(@row.spent.day)} />
        <.figure label="This week" value={money(@row.spent.week)} />
        <.figure label="Agents" value={thousands(@row.agents)} note={@running} />
      </dl>
      <.spend_bars
        :if={@row.spent.week > 0}
        points={@row.trend}
        class="mt-3"
        label={"Spent on #{@row.account.name} over the last 7 days"}
      />
      <p :if={@mine != []} class={["mt-3 truncate text-meta", quiet_class()]}>
        {@mine |> Enum.map(& &1.agent.name) |> Enum.join(", ")}
      </p>
    </li>
    """
  end

  defp count_of(statuses, key, word) do
    case statuses |> Enum.map(&(&1[key] || 0)) |> Enum.sum() do
      0 -> nil
      1 -> "1 " <> word
      n -> "#{n} #{word}s"
    end
  end

  attr :row, :map, required: true

  defp agent_chip(assigns) do
    {word, tone} = status_words(assigns.row.status)
    assigns = assign(assigns, word: word, tone: tone)

    ~H"""
    <.chip to={~p"/agents/#{@row.agent.id}"} label={@row.agent.name} tone={@tone} state={@word} />
    """
  end

  attr :id, :string, default: nil
  attr :m, :map, required: true, doc: "a machine, as `Loopyard.Machines.list/0` gives it"
  attr :fleet, :map, required: true, doc: "a `Loopyard.Fleet` snapshot"

  @doc """
  A machine as a tile: whether its runner is attached, its load against its
  cores, its memory split by the agents taking it, and its agents as chips.
  """
  def machine_tile(assigns) do
    assigns =
      assign(assigns,
        use: Loopyard.Fleet.machine(assigns.fleet, assigns.m),
        folders: machine_folders(assigns.m.machine)
      )

    ~H"""
    <.tile
      id={@id}
      to={~p"/machines/#{@m.machine.id}"}
      title={@m.machine.name}
    >
      <:state><.attached m={@m} /></:state>
      <:line>
        {[
          @m.machine.local && "This machine",
          @m.attached && machine_kind(@m.facts),
          agents(length(@use.agents))
        ]
        |> Enum.filter(& &1)
        |> Enum.join(" · ")}
      </:line>
      <:line :if={@m.attached and @m.vitals}>
        {[
          "#{@use.up} running",
          @use.up > 0 && processes(@use.processes),
          @use.agents_kb > 0 && "#{memory(@use.agents_kb)} for agents"
        ]
        |> Enum.filter(& &1)
        |> Enum.join(" · ")}
      </:line>
      <:line :if={@folders}>
        Agents work in <span class="literal">{Enum.join(@folders, ", ")}</span>
      </:line>
      <:line :if={!@folders and @m.attached}>{machine_folders_unknown()}</:line>
      <.load_reading :if={@m.attached and @use.load} use={@use} />
      <.memory_reading :if={@m.attached and @m.vitals} use={@use} legend={false} />
      <:foot :if={@use.agents != []}>
        <.agent_chip :for={agent <- @use.agents} row={agent} />
      </:foot>
    </.tile>
    """
  end

  @doc """
  The folders a machine's runner may start agents in, as a person writes them
  (`~` for its home folder), or nil when its runner has not said.
  """
  def machine_folders(%Loopyard.Machine{roots: roots, home: home}) when is_list(roots) do
    Enum.map(roots, fn root -> if home, do: Loopyard.Folders.tilde(root, home), else: root end)
  end

  def machine_folders(_machine), do: nil

  @doc "What is said when a runner has not said which folders agents may use."
  def machine_folders_unknown, do: "Not said by this runner; restart it to see them"

  attr :m, :map, required: true

  @doc "Whether a machine's runner is attached, as a state."
  def attached(assigns) do
    ~H"""
    <.state
      label={
        cond do
          @m.attached -> "Attached"
          @m.outdated -> "Needs updating"
          true -> "Offline"
        end
      }
      tone={if @m.attached, do: :good, else: :bad}
    />
    """
  end

  attr :use, :map, required: true, doc: "`Loopyard.Fleet.machine/2`"

  @doc "A machine's load against its cores, as a reading."
  def load_reading(assigns) do
    ~H"""
    <.reading
      label="Load"
      value={
        if @use.cores,
          do: "#{load_average(@use.load)} on #{@use.cores} cores",
          else: load_average(@use.load)
      }
      used={@use.cores && min(@use.load / @use.cores, 1.0)}
      tone={@use.cores && busy_tone(@use.load / @use.cores)}
    />
    """
  end

  attr :use, :map, required: true, doc: "`Loopyard.Fleet.machine/2`"
  attr :legend, :boolean, default: true

  @doc """
  A machine's memory as a reading: a segment for each agent's process tree in
  its state's colour, then the rest of the machine, then what is free. A
  runner that does not report the machine's memory shows the agents alone.
  """
  def memory_reading(assigns) do
    ~H"""
    <.reading
      label={if @use.total_kb, do: "Memory", else: "Memory for agents"}
      value={
        if @use.total_kb && @use.used_kb,
          do: "#{memory(@use.used_kb)} of #{memory(@use.total_kb)}",
          else: memory(@use.agents_kb)
      }
    >
      <.breakdown
        label="Memory by agent"
        legend={@legend}
        total_kb={@use.total_kb}
        other_kb={@use.used_kb && @use.used_kb - @use.agents_kb}
        parts={
          for row <- @use.agents, row.proc do
            %{
              label: row.agent.name,
              kb: Loopyard.Fleet.footprint(row.proc),
              tone: elem(status_words(row.status), 1),
              to: ~p"/agents/#{row.agent.id}/process",
              note:
                [child_processes(row.proc), cpu(row.proc)] |> Enum.filter(& &1) |> Enum.join(" · ")
            }
          end
        }
      />
    </.reading>
    """
  end

  @doc "How busy a share of a whole is, as a tone: normal, then caution, then trouble."
  def busy_tone(share) when share >= 0.95, do: :bad
  def busy_tone(share) when share >= 0.8, do: :warn
  def busy_tone(_share), do: :good

  attr :class, :string, default: "h-5 w-5"

  @doc "A folder, drawn."
  def folder_icon(assigns) do
    ~H"""
    <svg
      class={["flex-none text-brand-iris dark:text-brand-iris-bright", @class]}
      viewBox="0 0 20 20"
      fill="currentColor"
      aria-hidden="true"
    >
      <path d="M2 5.5A1.5 1.5 0 0 1 3.5 4h3.9a1.5 1.5 0 0 1 1.06.44L9.9 5.9h6.6A1.5 1.5 0 0 1 18 7.4v7.1a1.5 1.5 0 0 1-1.5 1.5h-13A1.5 1.5 0 0 1 2 14.5v-9Z" />
    </svg>
    """
  end

  attr :class, :any, default: nil

  @doc "A gear: the way to a thing's settings."
  def gear_icon(assigns) do
    ~H"""
    <svg
      class={["flex-none", @class]}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.7"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2Z" />
      <circle cx="12" cy="12" r="3" />
    </svg>
    """
  end

  attr :name, :atom,
    required: true,
    values: [
      :back,
      :down,
      :cross,
      :plus,
      :share,
      :browser,
      :terminal,
      :agent,
      :file,
      :search,
      :check,
      :steps,
      :globe,
      :window,
      :gear
    ]

  attr :class, :any, default: "h-6 w-6"
  attr :weight, :string, default: "1.7", doc: "the line's width, in a 24-unit square"

  @doc "A sign drawn in one line, the gear's weight: back, down, a cross, a plus."
  def line_icon(assigns) do
    ~H"""
    <svg
      class={["flex-none", @class]}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width={@weight}
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d={line(@name)} />
    </svg>
    """
  end

  defp line(:back), do: "m15 5-7 7 7 7"
  defp line(:down), do: "m6 9 6 6 6-6"
  defp line(:cross), do: "M6 6l12 12M18 6 6 18"
  defp line(:plus), do: "M12 4.5v15M4.5 12h15"
  # A compass, as a browser is drawn.
  defp line(:browser),
    do: "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18Zm3.6-12.6-2.1 5.1-5.1 2.1 2.1-5.1 5.1-2.1Z"

  # What a step is, drawn: a command, a sub-agent, a file, a search, the web,
  # anything else; and done.
  defp line(:terminal), do: "M4.5 6.5 9 11l-4.5 4.5M11.5 17.5h8"
  defp line(:agent), do: "M12 11a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7ZM5 20a7 7 0 0 1 14 0"

  defp line(:file),
    do:
      "M13.5 3.5H7a1.5 1.5 0 0 0-1.5 1.5v14A1.5 1.5 0 0 0 7 20.5h10a1.5 1.5 0 0 0 1.5-1.5V8.5l-5-5Zm0 0v5h5"

  defp line(:search), do: "M10.5 17.5a7 7 0 1 0 0-14 7 7 0 0 0 0 14Zm9.5 3-4.5-4.5"

  defp line(:globe),
    do:
      "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18ZM3 12h18M12 3c2.5 2.5 3.5 5.5 3.5 9s-1 6.5-3.5 9c-2.5-2.5-3.5-5.5-3.5-9s1-6.5 3.5-9Z"

  defp line(:check), do: "m5 12.5 4.5 4.5L19 7"

  defp line(:gear),
    do:
      "M12.22 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.73l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.73.73l-.22.38a2 2 0 0 0 .73 2.73l.15.1a2 2 0 0 1 1 1.72v.51a2 2 0 0 1-1 1.74l-.15.09a2 2 0 0 0-.73 2.73l.22.38a2 2 0 0 0 2.73.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.73V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.73l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.73-.73l.22-.39a2 2 0 0 0-.73-2.73l-.15-.08a2 2 0 0 1-1-1.74v-.5a2 2 0 0 1 1-1.74l.15-.09a2 2 0 0 0 .73-2.73l-.22-.38a2 2 0 0 0-2.73-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.73V4a2 2 0 0 0-2-2ZM15 12a3 3 0 1 1-6 0 3 3 0 0 1 6 0Z"

  defp line(:window),
    do: "M14 4h6v6M20 4l-8 8M18 14v4a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h4"

  defp line(:steps), do: "M9 6.5h11M9 12h11M9 17.5h11M4.5 6.5h.01M4.5 12h.01M4.5 17.5h.01"

  defp line(:share),
    do: "M12 15V3.5m0 0L8 7.5m4-4 4 4M6 11.5v7a1.5 1.5 0 0 0 1.5 1.5h9a1.5 1.5 0 0 0 1.5-1.5v-7"
end
