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
  import LoopyardWeb.UI.Listing

  @doc """
  The tone of anything filled as it is used, the same on every bar: room,
  then getting tight from three quarters, then nearly gone from nine tenths.
  """
  def used_tone(nil), do: nil
  def used_tone(used) when used >= 0.9, do: :bad
  def used_tone(used) when used >= 0.75, do: :warn
  def used_tone(_used), do: :good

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
        "relative flex min-w-0 flex-col gap-mid overflow-hidden rounded-lg px-mid py-mid",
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
      <div :if={@inner_block != []} class="space-y-mid [&:not(:has(*))]:hidden">
        {render_slot(@inner_block)}
      </div>
      <%!-- Positioned, so it sits over the name's link, which covers the tile. --%>
      <div :if={@foot != []} class="relative mt-auto flex flex-wrap gap-minor">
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
    <span class="flex flex-wrap items-center gap-x-mid">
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

  attr :id, :string, default: "scope"
  attr :to, :string, required: true, doc: "the page of them all"
  attr :shown, :string, required: true, doc: "whose these are, as in this machine's"
  attr :all, :string, required: true, doc: "what the whole page has, as in all 18 agents"

  @doc """
  Under the title of a place's page kept to one thing (a machine's agents):
  that it is only those, and the way to them all.
  """
  def scope(assigns) do
    ~H"""
    <p id={@id} class={["pt-minor text-body", quiet_class()]}>
      Only {@shown}. <.text_link navigate={@to} data-shell="push">See {@all}</.text_link>
    </p>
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

  attr :id, :string, default: nil
  attr :navigate, :string, required: true
  attr :icon, :atom, required: true
  attr :label, :string, required: true
  attr :detail, :string, default: nil

  @doc "A link to a page, with its current state beside the name."
  def destination(assigns) do
    ~H"""
    <.row id={@id} navigate={@navigate} data-shell="push" chevron>
      <:icon><.line_icon name={@icon} class={["size-6", tone_class(:live)]} /></:icon>
      <span class="flex flex-wrap items-baseline justify-between gap-x-near">
        <span>{@label}</span>
        <span :if={@detail} class={["min-w-0 truncate text-meta", quiet_class()]}>{@detail}</span>
      </span>
    </.row>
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
        press?: !!assigns.rest[:"phx-click"],
        href: app_link(assigns.href)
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
        <.row_inside icon={@icon} trail={@trail} chevron={@chevron} tone={@tone}>
          {render_slot(@inner_block)}
        </.row_inside>
      </.link>
      <button
        :if={!@link? and @press?}
        type="button"
        class={[row_class(@small, @tone), "focus-ring w-full text-left", hover_class()]}
        {@rest}
      >
        <.row_inside icon={@icon} trail={@trail} chevron={@chevron} tone={@tone}>
          {render_slot(@inner_block)}
        </.row_inside>
      </button>
      <div :if={!@link? and !@press?} class={row_class(@small, @tone)} {@rest}>
        <.row_inside icon={@icon} trail={@trail} chevron={@chevron} tone={@tone}>
          {render_slot(@inner_block)}
        </.row_inside>
      </div>
    </li>
    """
  end

  defp row_class(false, tone),
    do: ["flex min-h-11 items-center gap-mid px-mid py-minor text-body", row_tone(tone)]

  defp row_class(true, tone),
    do: [
      "flex min-h-9 items-center gap-near px-mid py-minor text-meta coarse:min-h-11",
      row_tone(tone)
    ]

  defp row_tone(:quiet), do: quiet_class()
  defp row_tone(:link), do: "text-brand-iris dark:text-brand-iris-bright"
  defp row_tone(_), do: nil

  attr :icon, :list, required: true
  attr :trail, :list, required: true
  attr :chevron, :boolean, required: true
  attr :tone, :atom, required: true
  # A slot is handed on as itself: under another name LiveView takes what it
  # says as never changed, and the row goes stale on a live page.
  slot :inner_block, required: true

  defp row_inside(assigns) do
    ~H"""
    {render_slot(@icon)}
    <span class="min-w-0 flex-1 truncate">{render_slot(@inner_block)}</span>
    <span :if={@trail != []} class="flex-none">{render_slot(@trail)}</span>
    <span :if={@chevron} aria-hidden="true" class={["flex-none", @tone != :link && faint_class()]}>
      ›
    </span>
    """
  end

  @doc "A set of agents in a few words: how many, how many work, how many wait on a person."
  def agents_words([]), do: "None yet"

  def agents_words(agents) do
    waiting = Enum.count(agents, & &1.status.waiting)
    working = fleet_working(agents)

    [
      "#{length(agents)}",
      working > 0 && "#{working} working",
      waiting > 0 && "#{waiting} #{if waiting == 1, do: "needs", else: "need"} you"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  attr :id, :string, required: true
  attr :to, :string, required: true
  attr :icon, :atom, required: true
  attr :label, :string, required: true
  attr :figure, :string, default: nil, doc: "how it is now, at the end of the row"
  attr :used, :any, default: nil, doc: "how full, 0 to 1, as a bar beside the figure"
  attr :line, :string, default: nil, doc: "how it is now, in words under the label"
  attr :detail, :string, default: nil, doc: "one more quiet line under that"
  attr :tone, :atom, default: nil

  @doc """
  One part of a thing with a page of its own, on the page of the whole: how
  it is now, so it need not be opened to know, and the way in to the rest.
  Pages of a machine, an account and a port are made of these.
  """
  def part_row(assigns) do
    assigns = assign(assigns, tone: exceptional(assigns.tone))

    ~H"""
    <.row id={@id} navigate={@to} data-shell="push" chevron>
      <:icon><.line_icon name={@icon} class={["size-5", quiet_class()]} /></:icon>
      {@label}
      <span
        :if={@line}
        class={[
          "block whitespace-normal text-meta",
          if(@tone, do: tone_class(@tone), else: quiet_class())
        ]}
      >
        {@line}
      </span>
      <span :if={@detail} class={["block whitespace-normal text-meta", quiet_class()]}>
        {@detail}
      </span>
      <:trail>
        <span class="flex items-center gap-mid">
          <LoopyardWeb.UI.Graph.fill
            :if={@used}
            used={@used}
            tone={@tone}
            label={@label <> " in use"}
            class="w-20 md:w-28"
          />
          <span
            :if={@figure}
            class={[
              "whitespace-nowrap text-right text-meta tabular-nums",
              @used && "min-w-16",
              if(@tone && !@line, do: tone_class(@tone), else: quiet_class())
            ]}
          >
            {@figure}
          </span>
        </span>
      </:trail>
    </.row>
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
        "grid grid-cols-pairs gap-x-mid",
        if(@small, do: "text-meta", else: ["px-mid py-minor text-body", box_class()])
      ]}
      {@rest}
    >
      <%= for {label, value, literal} <- @shown do %>
        <dt class={[if(@small, do: "py-minor", else: "py-minor"), quiet_class()]}>{label}</dt>
        <dd class={[
          "min-w-0 break-words",
          if(@small, do: "py-minor", else: "py-minor"),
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

  attr :copy, :boolean,
    default: false,
    doc: "a command or an address to paste somewhere else: a button copies it"

  attr :rest, :global

  @doc "Code, a command or what one printed, as machine text, wrapping rather than running off."
  def code(%{copy: true} = assigns) do
    ~H"""
    <div class={["relative", @class]}>
      <pre
        class={["literal whitespace-pre-wrap break-words pr-apart text-meta", code_box(@kind)]}
        {@rest}
      >{@text}</pre>
      <button
        type="button"
        data-copy-text={@text}
        aria-label="Copy"
        title="Copy"
        class={[
          "focus-ring group absolute right-1 top-1 flex h-9 w-9 items-center justify-center rounded-md",
          quiet_class(),
          hover_class()
        ]}
      >
        <.line_icon name={:copy} class="h-4 w-4 group-data-[copied]:hidden" />
        <.line_icon
          name={:check}
          class={["hidden h-4 w-4 group-data-[copied]:block", tone_class(:good)]}
        />
        <span class="sr-only" data-copy-said aria-live="polite"></span>
      </button>
    </div>
    """
  end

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

  defp code_box(:block), do: ["rounded-lg p-mid", inset_class()]
  defp code_box(:output), do: ["rounded p-near", inset_class()]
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
    <dl class={["min-w-0 overflow-hidden rounded-lg px-mid py-mid", surface_class()]}>
      <dt class="placard truncate">{@label}</dt>
      <dd class={["truncate text-title font-semibold", @tone && tone_class(@tone)]}>
        {render_slot(@inner_block)}
      </dd>
      <dd :if={@note != []} class={["truncate text-meta", quiet_class()]}>{render_slot(@note)}</dd>
      <dd :if={@foot != []} class="pt-mid">{render_slot(@foot)}</dd>
    </dl>
    """
  end

  attr :id, :string, default: nil
  slot :inner_block, required: true

  @doc "A row of annunciators: two across on a phone, four on a wide screen."
  def figures(assigns) do
    ~H"""
    <div id={@id} class="grid grid-cols-2 gap-mid lg:grid-cols-4 wide:grid-cols-tiles">
      {render_slot(@inner_block)}
    </div>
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
      <.annunciator label="API estimate, 24 h">
        {count(@fleet.spent.tokens_day)} tokens
        <:note>{api_cost(@fleet.spent, :day) || "No estimate"}</:note>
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

  @doc "How many of the fleet's agents are working now."
  def fleet_working(agents),
    do: Enum.count(agents, &(&1.status |> status_words() |> elem(1) == :live))

  # The fullest limit window of any account: `{account row, window}` or nil.
  defp fullest(accounts) do
    for(row <- accounts, window <- Enum.take(row.windows, 1), do: {row, window})
    |> Enum.max_by(fn {_row, window} -> window.used end, fn -> nil end)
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
      <p class="flex items-baseline gap-mid">
        <span class="placard min-w-0 flex-1 truncate">{@label}</span>
        <span class="whitespace-nowrap text-meta">{@value || "–"}</span>
      </p>
      <.gauge :if={@used || @track} used={@used} tone={@tone} label={@label} class="mt-minor" />
      <div :if={@inner_block != []} class="mt-minor">{render_slot(@inner_block)}</div>
      <p :if={@note != []} class={["break-words pt-minor text-meta", quiet_class()]}>
        {render_slot(@note)}
      </p>
    </div>
    """
  end

  attr :window, :map, required: true

  @doc """
  One limit window of an account, to take in at a glance: its name, how
  much of it is used, when it starts again, and a bar in that limit's
  colour (`Graph.limit_color/3`), the same as in every ring and list.
  """
  def meter(assigns) do
    ~H"""
    <div class="min-w-0" data-window={@window.name}>
      <p class="flex items-baseline gap-near text-meta">
        <span class="min-w-0 flex-1 truncate">{first_up(window_name(@window.name))}</span>
        <span :if={until(@window.resets_at)} class={["whitespace-nowrap", quiet_class()]}>
          resets {until(@window.resets_at)}
        </span>
        <span class="w-10 flex-none whitespace-nowrap text-right tabular-nums">
          {percent_text(@window.used)}%
        </span>
      </p>
      <.limit_bar
        name={@window.name}
        used={@window.used}
        label={window_name(@window.name) <> " used"}
        class="mt-minor h-1.5"
      />
    </div>
    """
  end

  # The first letter a capital, the rest as written ("The week (Fable)").
  defp first_up(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest
  defp first_up(other), do: other

  @doc """
  An account's windows in the order every ring and bar draws them
  (`Graph.limits/1`): the week, the 5 hours, then any other, the credit last.
  """
  def windows_in_order(windows) do
    Enum.sort_by(windows, fn w ->
      case w.name do
        "seven_day" -> {0, w.name}
        "five_hour" -> {1, w.name}
        "seven_day_overage_included" -> {3, w.name}
        name -> {2, name}
      end
    end)
  end

  @doc "Average reported weekly usage. A shorter limit can block an account independently."
  def week_used_share(accounts) do
    known =
      for account <- accounts,
          %{name: "seven_day", used: used} when is_number(used) <-
            Loopyard.Accounts.windows(account),
          do: min(max(used, 0.0), 1.0)

    if known != [], do: Enum.sum(known) / length(known)
  end

  @doc "How much of the week is used across the accounts, in words, or nil before any is read."
  def week_used(accounts) do
    if share = week_used_share(accounts), do: "#{percent_text(share)}% used"
  end

  attr :id, :string, default: nil
  attr :title, :string, required: true, doc: "what is not here yet, plainly"

  attr :small, :boolean,
    default: false,
    doc: "in a narrow column (the agents): the column's own sizes"

  slot :inner_block, required: true, doc: "what this place is for, in a sentence or two"
  slot :picture, doc: "what will be here, drawn: the whole of it is then centred under it"
  slot :try, doc: "words to say to an agent that would put something here"
  slot :action, doc: "the one next step, as a button or link"

  @doc """
  A place with nothing in it yet. It never just says so: it says what the
  place is for, and gives the one thing to do next (words to say to an
  agent, or a button), so nobody is left standing. The same on every page.
  """
  def empty(assigns) do
    ~H"""
    <div
      id={@id}
      data-empty
      class={[
        "px-mid",
        cond do
          @picture != [] -> "mx-auto flex max-w-md flex-col items-center pt-major text-center"
          @small -> "pt-major"
          true -> "max-w-xl py-major"
        end
      ]}
    >
      <div :if={@picture != []} class="w-full pb-major" aria-hidden="true">
        {render_slot(@picture)}
      </div>
      <h2 class={[
        "font-semibold",
        cond do
          @picture != [] -> "text-title"
          @small -> "text-body"
          true -> "text-lead"
        end
      ]}>
        {@title}
      </h2>
      <div class={[if(@small, do: "pt-minor text-meta", else: "pt-near text-body"), quiet_class()]}>
        {render_slot(@inner_block)}
      </div>
      <div :if={@try != []} class="pt-major">
        <p class="placard">Try saying to an agent</p>
        <p class={["mt-near rounded-lg px-mid py-mid text-body", inset_class()]}>
          {render_slot(@try)}
        </p>
      </div>
      <div
        :if={@action != []}
        class={[
          "flex flex-wrap gap-near",
          cond do
            @picture != [] -> "justify-center pt-major"
            @small -> "pt-mid"
            true -> "pt-major"
          end
        ]}
      >
        {render_slot(@action)}
      </div>
    </div>
    """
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
      data-shell="push"
      title={@label}
      class={[
        "focus-ring inline-flex min-h-8 min-w-0 max-w-full items-center gap-near rounded px-near text-meta coarse:min-h-11",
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
      <.rows :if={@legend and (@shown != [] or @other > 0)} class="mt-mid">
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
  Agents to compare, a row each with no box around it: what each is doing
  and what it is costing. Its state as the rail's mark and in words, its
  model, what it spent in 24 hours at the end of the line; how full its
  context is; what its process takes; then the account it runs on (a key)
  and the machine it runs on (a computer), each its own link and told apart
  by its sign. Colour only when something is exceptional. The name opens
  the agent, the process its page, the account and the machine their own.
  """
  def board(assigns) do
    biggest =
      assigns.rows
      |> Enum.map(&(Loopyard.Fleet.footprint(&1.proc) || 0))
      |> Enum.max(fn -> 0 end)

    assigns = assign(assigns, biggest: biggest)

    ~H"""
    <.listing
      :if={@rows != []}
      lead="Agent"
      cols={
        ["Context", "Process"] ++
          if(@accounts != [], do: ["Account"], else: []) ++
          if(@machines != [], do: ["Machine"], else: []) ++ ["24 hours"]
      }
      ends={["24 hours"]}
    >
      <.board_tile
        :for={row <- @rows}
        id={@prefix <> row.agent.id}
        row={row}
        at={@at}
        biggest={@biggest}
        account={Enum.find(@accounts, &(&1.account.id == row.agent.account_id))}
        accounts?={@accounts != []}
        machines?={@machines != []}
        machine={Enum.find(@machines, &(&1.machine.id == row.agent.machine_id))}
      />
    </.listing>
    """
  end

  attr :id, :string, required: true
  attr :row, :map, required: true
  attr :at, :integer, required: true
  attr :biggest, :integer, required: true
  attr :account, :map, default: nil
  attr :accounts?, :boolean, required: true
  attr :machines?, :boolean, required: true
  attr :machine, :map, default: nil

  defp board_tile(assigns) do
    row = assigns.row
    {word, tone} = status_words(row.status)
    {pword, ptone} = process_state(Map.put(row, :fleet_at, assigns.at))
    kb = Loopyard.Fleet.footprint(row.proc)

    assigns =
      assign(assigns,
        word: word,
        tone: tone,
        pword: pword,
        ptone: ptone,
        used: context_used(row.meter),
        about:
          [model_name(row.model), row.going > 0 && "#{row.going} inside"]
          |> Enum.filter(& &1)
          |> Enum.join(" · "),
        size:
          [memory(kb), child_processes(row.proc || %{}), cpu(row.proc || %{})]
          |> Enum.filter(& &1)
          |> Enum.join(" · ")
      )

    ~H"""
    <.listing_row id={@id}>
      <:mark><LoopyardWeb.UI.Rail.agent_mark tone={@tone} label={@word} /></:mark>
      <:title>
        <.listing_link navigate={~p"/agents/#{@row.agent.id}"}>
          {@row.agent.name}
        </.listing_link>
      </:title>
      <:sub>
        <span class={tone_class(exceptional(@tone) || (@tone == :live && :live))}>{@word}</span><span :if={
          @about != ""
        }> · {@about}</span>
      </:sub>
      <%!-- How full its context is. --%>
      <:cell label="Context" blank={!@used}>
        <.listing_meter
          :if={@used}
          used={@used}
          tone={exceptional(busy_tone(@used))}
          label="Context"
        >
          {percent_text(@used)}%
        </.listing_meter>
      </:cell>
      <%!-- What its process takes. --%>
      <:cell label="Process">
        <.listing_link navigate={~p"/agents/#{@row.agent.id}/process"} block>
          <span class={["block truncate", tone_class(exceptional(@ptone))]}>{@pword}</span>
          <.listing_note :if={@size != ""}>{@size}</.listing_note>
        </.listing_link>
      </:cell>
      <%!-- Where it runs: its account, then its machine. --%>
      <:cell :if={@accounts?} label="Account" blank={!@account}>
        <.listing_link :if={@account} navigate={~p"/accounts/#{@account.account.id}"} block>
          <span class="block truncate">{@account.account.name}</span>
          <.listing_note :if={exceptional(elem(account_state(@account.state), 1))}>
            <span class={tone_class(elem(account_state(@account.state), 1))}>
              {elem(account_state(@account.state), 0)}
            </span>
          </.listing_note>
        </.listing_link>
      </:cell>
      <:cell :if={@machines?} label="Machine" blank={!@machine}>
        <.listing_link :if={@machine} navigate={~p"/machines/#{@machine.machine.id}"} block>
          <span class="block truncate">{@machine.machine.name}</span>
          <.listing_note :if={!@machine.attached}>
            <span class={tone_class(:bad)}>Offline</span>
          </.listing_note>
        </.listing_link>
      </:cell>
      <:cell label="24 hours" end>
        <span class="font-semibold tabular-nums">{spent_text(@row, :day)}</span>
      </:cell>
    </.listing_row>
    """
  end

  # Colour is for the exceptional: a calm state draws in the quiet ink.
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
        {spent_text(@row, :day)} in 24 h · {spent_text(@row, :week)} in 7 days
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
          @m.attached && machine_made(@m.facts),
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
      <.reading
        :if={@m.attached and @use.disk}
        label="Disk"
        value={"#{round(@use.disk * 100)}% used"}
        used={@use.disk}
        tone={@use[:disk_tone]}
      />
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
          @m[:switching] -> "Updating"
          @m.outdated -> "Needs updating"
          @m[:refused] == :needs_remote_access -> "Needs remote access"
          true -> "Offline"
        end
      }
      tone={
        cond do
          @m.attached -> :good
          # Away on purpose, for a moment: calm.
          @m[:switching] -> nil
          true -> :bad
        end
      }
    />
    """
  end

  attr :use, :map, required: true, doc: "`Loopyard.Fleet.machine/2`"

  @doc """
  A machine's load against its cores, as a reading. Never coloured: a load
  average counts threads waiting on the disk as well as running, so a Mac
  whose cores are mostly idle reads many times its cores (2026-12-21: 77 on
  10 cores at 27% CPU). Only measured CPU warns.
  """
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

  attr :name, :string, required: true
  attr :used, :any, required: true, doc: "the week used, 0 to 1, or nil before it is read"

  attr :word, :string,
    default: nil,
    doc: "how it stands, when not a share: \"Used up\", \"Needs sign-in\""

  attr :strong, :boolean, default: false, doc: "the name in bold, as a card's title"

  attr :limits, :list,
    default: [],
    doc: "`Graph.limits/1`: with more than one, a thin bar for each, in its colour"

  attr :shade, :any,
    default: nil,
    doc:
      "the account's place (`shade/1`): a swatch of its shade before the name, as a key to a chart"

  attr :class, :any, default: nil

  @doc """
  An inference account wherever accounts are listed to choose from: its
  name and state above one labelled bar per limit. Missing readings use
  a dash so they cannot be mistaken for an unused allowance.
  """
  def account_use(assigns) do
    assigns =
      assign(assigns,
        said:
          if(length(assigns.limits) > 1,
            do: assigns.word,
            else:
              assigns.word || (assigns.used && "#{percent_text(assigns.used)}% used") ||
                "Not read yet"
          ),
        tone:
          cond do
            assigns.word == "Needs sign-in" -> :bad
            assigns.word in ["Account limit", "5-hour limit", "Weekly limit"] -> :warn
            true -> quota_tone(assigns.used)
          end
      )

    ~H"""
    <span class={["block min-w-0", @class]} data-account-use>
      <span class="flex items-baseline gap-near">
        <span :if={@shade} class={["size-2.5 flex-none self-center rounded-sm", shade(@shade)]}></span>
        <span class={["min-w-0 flex-1 truncate", @strong && "font-semibold"]}>{@name}</span>
        <span class={[
          "flex-none text-meta tabular-nums",
          if(@tone, do: tone_class(@tone), else: quiet_class())
        ]}>
          {@said}
        </span>
      </span>
      <.fill
        :if={length(@limits) < 2}
        used={@used}
        tone={@tone}
        look={:vivid}
        label={"The week on " <> @name}
        class="mt-minor w-full"
      />
      <span :if={length(@limits) > 1} class="mt-minor block space-y-minor">
        <span
          :for={w <- @limits}
          data-limit={w.name}
          class={[
            "flex items-center gap-near text-meta tabular-nums",
            if(is_number(w.used) && window_alarm(w),
              do: tone_class(window_alarm(w)),
              else: quiet_class()
            )
          ]}
        >
          <span class="w-24 flex-none whitespace-normal break-words" title={window_name(w.name)}>{String.replace_prefix(
            window_name(w.name),
            "the week",
            "Week"
          )}</span>
          <.limit_bar
            :if={is_number(w.used)}
            name={w.name}
            used={w.used}
            label={window_name(w.name) <> " on " <> @name}
            class="h-1 min-w-0 flex-1"
          />
          <span
            :if={!is_number(w.used)}
            class="min-w-0 flex-1 border-t border-dashed border-current opacity-40"
          ></span>
          <span class="w-11 flex-none text-right">{if is_number(w.used),
            do: percent_text(w.used) <> "%",
            else: "—"}</span>
        </span>
      </span>
    </span>
    """
  end

  @app_store "https://apps.apple.com/app/id6843853281"

  @doc "Where the Loopyard app is in the App Store."
  def app_store, do: @app_store

  attr :class, :any, default: "size-6"

  @doc "Apple's logo, filled in the colour of the words around it."
  def apple_logo(assigns) do
    ~H"""
    <svg viewBox="0 0 24 24" aria-hidden="true" class={["flex-none fill-current", @class]}>
      <path d="M12.152 6.896c-.948 0-2.415-1.078-3.96-1.04-2.04.027-3.91 1.183-4.961 3.014-2.117 3.675-.546 9.103 1.519 12.09 1.013 1.454 2.208 3.09 3.792 3.039 1.52-.065 2.09-.987 3.935-.987 1.831 0 2.35.987 3.96.948 1.637-.026 2.676-1.48 3.676-2.948 1.156-1.688 1.636-3.325 1.662-3.415-.039-.013-3.182-1.221-3.22-4.857-.026-3.04 2.48-4.494 2.597-4.559-1.429-2.09-3.623-2.324-4.39-2.376-2-.156-3.675 1.09-4.61 1.09zM15.53 3.83c.843-1.012 1.4-2.427 1.245-3.83-1.207.052-2.662.805-3.532 1.818-.78.896-1.454 2.338-1.273 3.714 1.338.104 2.715-.688 3.559-1.701" />
    </svg>
    """
  end

  attr :id, :string, default: nil

  @doc """
  The way to the app in the App Store: a button like any other beside it,
  Apple's logo and the store's name. Not a copy of Apple's badge, which
  never sat right beside the page's own buttons.
  """
  def app_store_badge(assigns) do
    assigns = assign(assigns, to: @app_store)

    ~H"""
    <a
      id={@id}
      href={@to}
      target="_blank"
      rel="noopener"
      class={[LoopyardWeb.UI.button_class(:plain), "gap-near"]}
    >
      <.apple_logo class="size-4 -mt-px" /> App Store
    </a>
    """
  end

  @doc "The app's own icon, as it is on a home screen."
  attr :class, :any, default: "size-20"

  def app_icon(assigns) do
    ~H"""
    <img
      src="/icons/ios/AppIcon-180.png"
      alt=""
      class={["flex-none rounded-[22%] shadow-sm ring-1 ring-black/5 dark:ring-white/10", @class]}
    />
    """
  end

  attr :name, :atom,
    required: true,
    values: [
      :back,
      :down,
      :cross,
      :hands,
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
      :gear,
      :info,
      :laptop,
      :cpu,
      :memory,
      :disk,
      :phone,
      :tablet,
      :plug,
      :lock,
      :copy,
      :key,
      :folder,
      :camera,
      :arrow_down,
      :arrow_up,
      :arrow_right,
      :reply,
      :bell,
      :mic,
      :dictation,
      :home,
      :usage,
      :polar_star,
      :sun,
      :waves,
      :quill,
      :book,
      :peaks,
      :layers,
      :server,
      :package,
      :sort,
      :person,
      :branch,
      :bubble,
      :brackets,
      :twins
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
      <path :if={@name == :dictation} data-mic-slash d="M3.5 3.5l17 17" />
    </svg>
    """
  end

  defp line(:back), do: "m15 5-7 7 7 7"
  defp line(:down), do: "m6 9 6 6 6-6"
  defp line(:arrow_down), do: "M12 5v14M5.5 12.5 12 19l6.5-6.5"
  defp line(:arrow_up), do: "M12 19V5M5.5 11.5 12 5l6.5 6.5"
  defp line(:arrow_right), do: "M5 12h14M12.5 5.5 19 12l-6.5 6.5"
  defp line(:reply), do: "M9 14 4 9l5-5M4 9h10.5a5.5 5.5 0 0 1 0 11H11"
  defp line(:bell), do: "M6 8a6 6 0 0 1 12 0c0 7 3 9 3 9H3s3-2 3-9M10.3 21a1.94 1.94 0 0 0 3.4 0"

  defp line(:branch), do: "M6 4v13a3 3 0 0 0 3 3h9M6 8a3 3 0 0 0 3 3h9M16 8l3 3-3 3M16 17l3 3-3 3"
  defp line(:home), do: "M3 11 12 3l9 8M5 10v11h5v-7h4v7h5V10"
  defp line(:usage), do: "M4 20v-6h3v6zM10.5 20V9h3v11zM17 20V4h3v16z"

  defp line(:polar_star),
    do:
      "M12 1.5 14 10 22.5 12 14 14 12 22.5 10 14 1.5 12 10 10ZM5 5l2 2m10 10 2 2M19 5l-2 2M7 17l-2 2"

  defp line(:sun),
    do:
      "M17 12a5 5 0 1 1-10 0 5 5 0 1 1 10 0ZM12 2v2M12 20v2M2 12h2m16 0h2M5 5l1.5 1.5m11 11L19 19M5 19l1.5-1.5m11-11L19 5"

  # Whose an agent is, each our own drawing and never the maker's logo
  # (`UI.Home.provider_mark`): one that talks, one that codes, and twins.
  defp line(:bubble),
    do:
      "M6.5 4h11A3.5 3.5 0 0 1 21 7.5v5.5a3.5 3.5 0 0 1-3.5 3.5H12L7 21v-4.5h-.5A3.5 3.5 0 0 1 3 13V7.5A3.5 3.5 0 0 1 6.5 4Z"

  defp line(:brackets), do: "M8.5 5 2.5 12l6 7M15.5 5l6 7-6 7"
  defp line(:twins), do: "M4 3.5q8 4 16 0M4 20.5q8-4 16 0M8.5 5v14M15.5 5v14"

  defp line(:waves),
    do:
      "M2 8c6 0 4-6 10-6s4 6 10 6M2 12c6 0 4-6 10-6s4 6 10 6M2 16c6 0 4-6 10-6s4 6 10 6M2 20c6 0 4-6 10-6s4 6 10 6"

  defp line(:quill),
    do: "M3 21 16 8M6 18v-6l8-8a4.25 4.25 0 0 1 6 6l-2 2h-5l2.5 2.5L12 18H6Z"

  defp line(:book),
    do: "M12 6Q8 3 2 4v15q6-1 10 2 4-3 10-2V4Q16 3 12 6v15M5 8q2-.2 4 1m6 0q2-1.2 4-1"

  defp line(:peaks),
    do:
      "M2 19 9 7l7 12H2Zm11-5 3-5 6 10h-6M6 12l3 1.5 3-1.5M18 4a1.5 1.5 0 1 1-3 0 1.5 1.5 0 1 1 3 0Z"

  defp line(:layers), do: "m12 2 10 5-10 5L2 7Zm-10 10 10 5 10-5M2 17l10 5 10-5"
  defp line(:package), do: "M12 3 4 7v10l8 4 8-4V7zM4 7l8 4 8-4M12 11v10"
  defp line(:server), do: "M4 3h16v10H4zM12 13v3M3 16h18v5H3zM7 18.5h.01M10 18.5h.01M15 18.5h2"
  defp line(:dictation), do: line(:mic)

  defp line(:mic),
    do: "M12 3a3 3 0 0 0-3 3v6a3 3 0 0 0 6 0V6a3 3 0 0 0-3-3ZM19 11a7 7 0 0 1-14 0M12 18v3"

  defp line(:up), do: "m6 15 6-6 6 6"
  defp line(:cross), do: "M6 6l12 12M18 6 6 18"
  # A clock's hands, for a disc that is its face.
  defp line(:hands), do: "M12 5v7.5l5 3"

  defp line(:plus), do: "M12 4.5v15M4.5 12h15"

  defp line(:folder),
    do:
      "M3 7.5A1.5 1.5 0 0 1 4.5 6h4.4l1.8 2h8.8A1.5 1.5 0 0 1 21 9.5v8a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 17.5v-10Z"

  defp line(:camera),
    do:
      "M3 8.5A1.5 1.5 0 0 1 4.5 7h2.3l1.4-2h7.6l1.4 2h2.3A1.5 1.5 0 0 1 21 8.5v9a1.5 1.5 0 0 1-1.5 1.5h-15A1.5 1.5 0 0 1 3 17.5v-9ZM15.5 13a3.5 3.5 0 1 1-7 0 3.5 3.5 0 0 1 7 0Z"

  defp line(:copy), do: "M9 9h10.5v10.5H9zM6 15H4.5V4.5H15V6"
  defp line(:lock), do: "M7.5 10.5V8a4.5 4.5 0 0 1 9 0v2.5M5.5 10.5h13v9.5h-13zM12 14.5v2"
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

  # About this one: a circle with an i, what it is rather than settings.
  defp line(:info),
    do: "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18ZM12 11v5.5M12 7.5v.01"

  defp line(:window),
    do: "M14 4h6v6M20 4l-8 8M18 14v4a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h4"

  defp line(:laptop),
    do: "M5 6.5A1.5 1.5 0 0 1 6.5 5h11A1.5 1.5 0 0 1 19 6.5V15H5V6.5ZM2.5 18.5h19"

  # A machine's three: a processor on its pins, a stick of memory, a drive.
  defp line(:cpu),
    do:
      "M8 6.5h8A1.5 1.5 0 0 1 17.5 8v8a1.5 1.5 0 0 1-1.5 1.5H8A1.5 1.5 0 0 1 6.5 16V8A1.5 1.5 0 0 1 8 6.5ZM10 10h4v4h-4ZM9.5 3v3.5M14.5 3v3.5M9.5 17.5V21M14.5 17.5V21M3 9.5h3.5M3 14.5h3.5M17.5 9.5H21M17.5 14.5H21"

  defp line(:memory),
    do:
      "M3.5 7h17A1 1 0 0 1 21.5 8v8h-19V8A1 1 0 0 1 3.5 7ZM7 10.5v2M12 10.5v2M17 10.5v2M6 16v2.5M10 16v2.5M14 16v2.5M18 16v2.5"

  defp line(:disk),
    do:
      "M6.5 5h11L21 13v4.5A1.5 1.5 0 0 1 19.5 19h-15A1.5 1.5 0 0 1 3 17.5V13L6.5 5ZM3 13h18M16.5 16h.5M7 16h5"

  defp line(:phone),
    do:
      "M8.5 2.5h7A1.5 1.5 0 0 1 17 4v16a1.5 1.5 0 0 1-1.5 1.5h-7A1.5 1.5 0 0 1 7 20V4a1.5 1.5 0 0 1 1.5-1.5ZM11 18.5h2"

  defp line(:tablet),
    do:
      "M6 2.5h12A1.5 1.5 0 0 1 19.5 4v16a1.5 1.5 0 0 1-1.5 1.5H6A1.5 1.5 0 0 1 4.5 20V4A1.5 1.5 0 0 1 6 2.5ZM11 18.5h2"

  # A key, as an account is: what an agent signs in with.
  defp line(:key),
    do:
      "M13 15.5a5.5 5.5 0 1 1-11 0a5.5 5.5 0 1 1 11 0ZM11.4 11.6 21 2M15.5 7.5l2.3 2.3a1 1 0 0 0 1.4 0l2.1-2.1a1 1 0 0 0 0-1.4L19 4"

  defp line(:plug), do: "M9 3v4M15 3v4M6.5 7h11v3.5a5.5 5.5 0 0 1-11 0V7ZM12 16v5"

  defp line(:steps), do: "M9 6.5h11M9 12h11M9 17.5h11M4.5 6.5h.01M4.5 12h.01M4.5 17.5h.01"

  defp line(:share),
    do: "M12 15V3.5m0 0L8 7.5m4-4 4 4M6 11.5v7a1.5 1.5 0 0 0 1.5 1.5h9a1.5 1.5 0 0 0 1.5-1.5v-7"

  defp line(:sort),
    do: "M8 4.5v15m0 0-3.5-3.5M8 19.5l3.5-3.5M16 19.5v-15m0 0-3.5 3.5M16 4.5 19.5 8"

  defp line(:person),
    do:
      "M12 12a3.75 3.75 0 1 0 0-7.5 3.75 3.75 0 0 0 0 7.5ZM4.5 19.5c1-3 4-4.5 7.5-4.5s6.5 1.5 7.5 4.5"

  # The app's own links (`loopyard://route?…`, which the shell takes) are a
  # scheme `<.link>` refuses as a string: it is said as a tuple instead.
  defp app_link("loopyard:" <> rest), do: {:loopyard, rest}
  defp app_link(href), do: href
end
