defmodule LoopyardWeb.UI.Rail do
  @moduledoc """
  What the left column is made of, and the agent switcher with it: the bar
  across its top, the places, the agents under their headings, an agent's
  row and its mark. `RailLive` holds the data and composes these; nothing
  else draws an agent's row.
  """
  use Phoenix.Component

  import LoopyardWeb.UI, only: [icon_link: 1, button_class: 1]

  import LoopyardWeb.UI.Display, only: [week_used_share: 1, empty: 1, line_icon: 1]

  import LoopyardWeb.UI.Look
  import LoopyardWeb.UI.Graph

  attr :me, :any, default: nil, doc: "the id of the person this page is for"
  attr :people, :list, required: true, doc: "who has Loopyard open, and the agents each is on"
  attr :agents, :list, required: true
  attr :switcher, :boolean, default: false, doc: "a phone's page of agents, or the app's sidebar"

  @doc """
  The column's foot, held to the bottom: a new agent, said in words and as
  wide as the column, so it is found without looking; then anyone else here.
  """
  def rail_foot(assigns) do
    assigns =
      assign(assigns,
        others: Enum.reject(assigns.people, &(&1.id == assigns.me))
      )

    # Held to the bottom, and never empty: a new agent floats at its corner,
    # a small filled pill that says what it is, where a phone's own apps
    # keep the button that makes a new one. The list fades out under the
    # foot rather than ending at a band. In a browser the app is beside it,
    # calmly.
    ~H"""
    <div class="pointer-events-none sticky bottom-0 mt-auto bg-gradient-to-t from-brand-paper-shade from-60% to-transparent pb-[max(0.75rem,var(--safe-bottom))] pt-apart dark:from-brand-ink-raised">
      <%!-- Anyone else here is named in full: a letter alone says nothing. --%>
      <p
        :if={@others != []}
        id="people"
        class="pointer-events-auto flex flex-wrap gap-minor px-mid pb-near"
      >
        <span
          :for={%{name: name, agents: ids} <- @others}
          title={name <> " · " <> looking_at(ids, @agents)}
          class={[
            "inline-flex h-7 max-w-24 items-center rounded-full px-near text-meta",
            inset_class()
          ]}
        >
          <span class="truncate">{name}</span>
          <span class="sr-only">, {looking_at(ids, @agents)}</span>
        </span>
      </p>
      <div class="flex items-center gap-near pr-near">
        <a
          href="/app/here"
          id="rail-app"
          class={[
            "browser-only focus-ring pointer-events-auto flex min-w-0 items-center gap-near rounded-lg px-mid py-minor text-meta",
            quiet_class(),
            "hover:text-neutral-900 dark:hover:text-neutral-100"
          ]}
        >
          <.line_icon name={:window} class="size-4" />
          <span class="truncate">Launch app</span>
        </a>
        <.link
          id={if @switcher, do: "new-agent", else: "rail-new-agent"}
          navigate="/agents/new"
          title="New agent"
          data-shell="sheet"
          class={[
            "focus-ring rail-tool rail-add pointer-events-auto ml-auto inline-flex h-10 flex-none items-center gap-minor rounded-full pl-near pr-mid text-body font-medium shadow-lg transition-colors",
            floating_action(:base)
          ]}
        >
          <.line_icon name={:plus} class="h-5 w-5" weight="2" /> New agent
        </.link>
      </div>
    </div>
    """
  end

  attr :device, :map,
    required: true,
    doc:
      "`%{digits:, name:, relayed:}`, a device waiting to be let in, or " <>
        "`%{id:, name:, tail:}`, a machine asking to join"

  attr :prefix, :string, default: "rail-asking-", doc: "its id's start, where it is drawn twice"

  @doc """
  A device asking to be let in, or a machine asking to join, said at the
  top of the column on every page of everyone who can allow it, for as
  long as it waits: the one thing here that is not about an agent, and
  coloured for it. It leads to the page of what is asking (`AskingLive`,
  or the machines asking), where it and its code or key ending are shown
  in full before anything is allowed; the code or key ending is said here
  too, so the two screens can be matched at a glance.
  """
  def rail_asking(assigns) do
    ~H"""
    <.link
      id={@prefix <> (@device[:digits] || @device[:id])}
      navigate={if @device[:id], do: "/machines/asking", else: "/devices/asking"}
      data-shell="push"
      class="focus-ring tap-target mt-near flex min-h-14 items-center gap-mid rounded-lg bg-brand-flame/10 px-mid py-near ring-1 ring-brand-flame/30 hover:bg-brand-flame/15"
    >
      <.line_icon
        name={if @device[:id], do: :laptop, else: :phone}
        class={["size-5 flex-none", tone_class(:ask)]}
      />
      <span class="min-w-0 flex-1">
        <span :if={!@device[:id]} class="block truncate text-body font-semibold leading-5">
          {short(@device.name)} is asking to connect
        </span>
        <%!-- A machine's name is long ("Brad's Mac Studio"): the name on
        its own line, what it wants under it. --%>
        <span :if={@device[:id]} class="block truncate text-body font-semibold leading-5">
          {@device.name}
        </span>
        <span :if={@device[:id]} class={["block truncate text-meta leading-4", quiet_class()]}>
          Asking · key ends <span class="literal">{@device.tail}</span>
        </span>
        <span :if={!@device[:id]} class={["block truncate text-meta leading-4", quiet_class()]}>
          Code {spaced(@device.digits)}{if @device.relayed, do: " · through the relay"}
        </span>
      </span>
      <.line_icon name={:back} class="size-4 flex-none rotate-180 opacity-50" />
    </.link>
    """
  end

  # "Loopyard app on iPhone" is "iPhone" here: the column is narrow.
  defp short("Loopyard app on " <> what), do: what
  defp short(name), do: name

  defp spaced(<<a::binary-size(3), b::binary>>), do: a <> " " <> b
  defp spaced(digits), do: digits

  attr :statuses, :map, required: true, doc: "every agent's status, by id"
  attr :on, :boolean, default: false, doc: "the page is the overview, or a page under it"
  attr :beside, :boolean, default: false, doc: "beside an agent: the server replaces it"
  attr :accounts, :list, required: true, doc: "every account: the week across them"
  attr :name, :string, default: "Loopyard", doc: "this Loopyard's name"
  attr :disk, :any, default: nil, doc: "`{machine, disk}` when a machine's disk is low"
  attr :to, :string, default: "/", doc: "where Home is: `/home` where the agents are the start"
  attr :agents, :list, default: [], doc: "every agent: the names for what the work is"

  @doc """
  The column's top, Home made small: the agents' last ten minutes stacked
  agent by agent, a line saying what that is, and the week's inference used,
  the number inside its ring, as Home's first card has it. Only what Home
  shows; pressed, Home.
  """
  def rail_badge(assigns) do
    counts =
      Enum.frequencies(Enum.map(assigns.statuses, fn {_id, st} -> elem(status_words(st), 1) end))

    # Each agent's steps a minute, the last ten: the busiest four in their
    # own shades, the rest as one, as Home stacks the day.
    busy =
      assigns.statuses
      |> Enum.map(fn {id, st} -> {id, st[:activity] || []} end)
      |> Enum.filter(fn {_, steps} -> length(steps) == 10 and Enum.sum(steps) > 0 end)
      |> Enum.sort_by(fn {_, steps} -> -Enum.sum(steps) end)

    {top, rest} = Enum.split(busy, 4)

    rest_steps =
      if rest != [], do: [rest |> Enum.map(&elem(&1, 1)) |> Enum.zip_with(&Enum.sum/1)], else: []

    names = Map.new(assigns.agents, &{&1.id, &1.name})

    assigns =
      assign(assigns,
        series: Enum.map(top, &elem(&1, 1)) ++ rest_steps,
        keys: Enum.to_list(0..(length(top) - 1)//1) ++ if(rest != [], do: [:rest], else: []),
        names: Enum.map(top, &names[elem(&1, 0)]) ++ if(rest != [], do: ["Others"], else: []),
        most: ((top != [] and length(busy) > 1) && names[elem(hd(top), 0)]) || nil,
        counts: counts,
        all: map_size(assigns.statuses),
        busy: (counts[:live] || 0) > 0,
        share: week_used_share(assigns.accounts),
        parts:
          assigns.accounts
          |> Enum.map(&week_used_share([&1]))
          |> Enum.with_index()
      )

    ~H"""
    <.link
      id="rail-home"
      navigate={@to}
      aria-current={@on && "page"}
      data-shell={if @beside, do: "inline", else: "push"}
      title={@name <> ": the agents, inference, machines and devices"}
      class={
        [
          "focus-ring mt-near md:mt-major flex items-center gap-mid rounded-xl px-mid py-near transition-colors",
          # Shaded only while Home is the page open, as a row is for the agent
          # open; at rest it is plain, a pointer's hover aside.
          if(@on, do: "bg-black/10 dark:bg-white/15", else: hover_class())
        ]
      }
    >
      <%!-- The week's inference: each account's used part in its shade,
      used parts first, and what is used across them inside, as on Home. --%>
      <.dial parts={@parts} share={@share} />
      <%!-- The name and the count always; the ten minutes drawn only where
      there is room beside them. In a column too narrow for both, the
      drawing goes to a second line, which is cut off: the words are never
      squeezed to make room for it. --%>
      <span class="flex h-9 min-w-0 flex-1 flex-wrap content-start items-center gap-x-mid overflow-hidden">
        <%!-- Whose Loopyard this is, and how many of its agents are at it. --%>
        <span class="min-w-28 flex-1">
          <span id="rail-name" class="block truncate text-body font-semibold leading-5">{@name}</span>
          <span
            :if={@disk}
            id="rail-disk"
            class={[
              "block truncate text-meta font-semibold leading-4",
              tone_class(elem(@disk, 1).tone)
            ]}
          >
            Disk {if elem(@disk, 1).tone == :bad, do: "almost full", else: "running low"} on {elem(
              @disk,
              0
            )}
          </span>
          <span
            :if={!@disk}
            id="rail-said"
            class={["block truncate text-meta leading-4", quiet_class()]}
          >
            {short_headline(@counts, @all)}
          </span>
        </span>
        <%!-- The last ten minutes, agent by agent: the rows' ten minutes under
      it, added up, in bars as narrow as theirs. --%>
        <.stack_spark
          :if={@series != []}
          series={@series}
          keys={@keys}
          names={@names}
          label="What the agents did over the last ten minutes, minute by minute"
          class="h-8 w-12 flex-none self-center"
        />
      </span>
      <%!-- Into the next level: all of the fleet, on Home. --%>
      <span class={["flex-none text-title leading-none", quiet_class()]} aria-hidden="true">›</span>
    </.link>
    """
  end

  attr :parts, :list, required: true, doc: "`{used or nil, index}`, an account each"
  attr :share, :any, required: true, doc: "the week used across them, or nil before any is read"

  # A ring of the week's inference, each account an equal share of it, its
  # used part in its shade, used parts first; what is used, inside.
  defp dial(assigns) do
    ~H"""
    <.donut
      id="rail-week"
      arcs={slices(for {used, i} <- @parts, do: {used, stroke_shade(i)})}
      r={15.75}
      width={2.8}
      class="h-14 w-14 flex-none"
      aria-label={
        if @share, do: "#{LoopyardWeb.UI.Words.percent_text(@share)}% of the week's inference used"
      }
    >
      <span class="absolute inset-0 flex items-center justify-center text-meta font-semibold tabular-nums">
        {if @share, do: "#{LoopyardWeb.UI.Words.percent_text(@share)}%", else: "–"}
      </span>
    </.donut>
    """
  end

  # The fleet's state in a few words, under its last ten minutes: how many
  # are working and how many have finished and wait ("2 working · 3
  # ready"). Never "needs you": the agents that need a person say so in
  # their own rows just under it, and the badge says it again only as noise.
  defp short_headline(_counts, 0), do: "No agents yet"

  defp short_headline(counts, _all) do
    case Enum.reject([{counts[:live], "working"}, {counts[:good], "ready"}], fn {n, _} ->
           (n || 0) == 0
         end) do
      [] -> "All quiet"
      parts -> Enum.map_join(parts, " · ", fn {n, word} -> "#{n} #{word}" end)
    end
  end

  attr :id, :string, default: "sound"

  @doc """
  Sound on this device: a chime when an agent finishes, needs you or is in
  trouble. The Sound hook keeps its state on the button.
  """
  def sound_toggle(assigns) do
    ~H"""
    <button
      type="button"
      id={@id}
      phx-hook="Sound"
      phx-update="ignore"
      aria-pressed="false"
      title="Sound: a chime when an agent finishes, needs you or is in trouble"
      class={[
        "focus-ring tap-target inline-flex h-11 items-center gap-near rounded-lg px-mid text-meta aria-pressed:text-brand-iris dark:aria-pressed:text-brand-iris-bright",
        quiet_class(),
        hover_class()
      ]}
    >
      <svg class="h-4 w-4" viewBox="0 0 20 20" fill="currentColor" aria-hidden="true">
        <path d="M9.4 3.3a.75.75 0 0 1 1.1.7v12a.75.75 0 0 1-1.2.6L5.4 13.5H3.5A1.5 1.5 0 0 1 2 12V8a1.5 1.5 0 0 1 1.5-1.5h1.9l4-3.2Zm3.9 3.4a.75.75 0 0 1 1 0 4.6 4.6 0 0 1 0 6.6.75.75 0 1 1-1-1.1 3.1 3.1 0 0 0 0-4.4.75.75 0 0 1 0-1.1Z" />
      </svg>
      <span data-word>Sound off</span>
    </button>
    """
  end

  attr :sort, :string, required: true, doc: "what the rows are sorted by: status or name"
  attr :group, :string, required: true, doc: "what they are under: none, group, machine, account"

  @doc """
  How the agents are listed, with no menu to open: the order is a word that
  a press turns to the other one (status, name), and each thing they can be
  gathered under is a small sign that a press turns on, and a press again
  turns off (their group, their machine, their account). The list answers at
  once, which says what a sign is better than a label would.
  """
  def rail_order(assigns) do
    assigns =
      assign(assigns,
        next: if(assigns.sort == "name", do: "status", else: "name"),
        unders: [
          {"group", "group", :folder},
          {"machine", "machine", :laptop},
          {"account", "account", :person}
        ]
      )

    ~H"""
    <div class="flex min-w-0 items-center gap-minor">
      <button
        type="button"
        id="rail-sort"
        phx-click="sort_by"
        phx-value-by={@next}
        title={"Sorted by #{@sort}. Press to sort by #{@next}."}
        class={[
          "focus-ring rail-tool -ml-near flex h-9 min-w-0 items-center gap-minor rounded-lg px-near text-body font-medium",
          hover_class(),
          quiet_class()
        ]}
      >
        <.line_icon name={:sort} class="h-5 w-5" />
        <span class="truncate">{String.capitalize(@sort)}</span>
      </button>
      <span class="flex-1"></span>
      <div role="group" aria-label="Group by" class="flex flex-none items-center">
        <button
          :for={{by, word, icon} <- @unders}
          type="button"
          id={"rail-group-" <> by}
          phx-click="group_by"
          phx-value-by={if @group == by, do: "none", else: by}
          aria-pressed={to_string(@group == by)}
          aria-label={"Group by " <> word}
          title={
            if @group == by, do: "Grouped by #{word}. Press to ungroup.", else: "Group by #{word}"
          }
          class={[
            "focus-ring rail-tool rail-square inline-flex h-9 w-9 flex-none items-center justify-center rounded-lg",
            hover_class(),
            if(@group == by, do: [inset_class(), tone_class(:live)], else: quiet_class())
          ]}
        >
          <.line_icon name={icon} class="h-5 w-5" />
        </button>
      </div>
    </div>
    """
  end

  attr :switcher, :boolean,
    default: false,
    doc: "a phone's page of agents: targets sized for a finger"

  slot :inner_block, required: true, doc: "how the agents are listed"

  @doc """
  The top of the column, the same on every screen: how the agents are
  listed, and nothing else. A new agent is not one of those choices, and is
  at the foot (`rail_foot/1`) in words.
  """
  def rail_head(assigns) do
    ~H"""
    <div class={[
      "rail-tool mb-minor mt-major flex h-9 flex-none items-center pl-mid pr-minor"
    ]}>
      <div class="min-w-0 flex-1">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  attr :need, :atom, required: true, doc: "`:account` before any agent can be, else `:agent`"

  @doc """
  The list with no agents in it: what to do first. An agent needs an account
  to run on, so with none that is the step offered.
  """
  def rail_empty(assigns) do
    ~H"""
    <.empty id="rail-empty" title="No agents yet" small>
      {if @need == :account,
        do: "Connect a Claude or Codex account, then start an agent on it.",
        else: "An agent is Claude or Codex at work in a folder on one of your machines."}
      <:action>
        <.link
          :if={@need == :account}
          navigate="/accounts/new"
          data-shell="push"
          class={button_class(:primary)}
        >
          Add an account
        </.link>
        <.link
          :if={@need == :agent}
          navigate="/agents/new"
          data-shell="sheet"
          class={button_class(:primary)}
        >
          Start a new agent
        </.link>
      </:action>
    </.empty>
    """
  end

  attr :sections, :list, required: true, doc: "`{heading, agents}`, in order"
  attr :statuses, :map, required: true
  attr :current, :string, default: nil, doc: "the agent the page is about"

  attr :beside, :boolean,
    default: false,
    doc: "beside an agent, or in the switcher: a row replaces it"

  attr :add, :boolean, default: false, doc: "each heading is a group, with a plus that adds to it"

  attr :tags, :boolean,
    default: false,
    doc: "each row says its group: the headings are not groups"

  @doc "The agents under their headings."
  def agent_list(assigns) do
    ~H"""
    <%!-- A heading belongs to the agents under it: close to them, with more
    room above it than between it and its first agent. --%>
    <section :for={{group, agents} <- @sections} class="pt-major first-of-type:pt-minor">
      <%!-- No heading over a list without one (by status): its rows say it. --%>
      <.list_head :if={@add or group != ""} label={if @add and group == "", do: "Agents", else: group}>
        <:action :if={@add}>
          <.icon_link
            to={
              if group == "",
                do: "/agents/new",
                else: "/agents/new?" <> URI.encode_query(group: group)
            }
            label={if group == "", do: "New agent", else: "New agent in " <> group}
            icon={:plus}
            small
            data-shell="sheet"
          />
        </:action>
      </.list_head>
      <ul class="space-y-minor">
        <li :for={agent <- agents}>
          <.agent_row
            agent={agent}
            status={@statuses[agent.id] || %{}}
            on={agent.id == @current}
            beside={@beside}
            tag={if @tags, do: Map.get(agent, :group)}
          />
        </li>
      </ul>
    </section>
    """
  end

  attr :label, :string, required: true
  slot :action, doc: "at the end of the line"

  @doc """
  A heading over a list in the column. One height with or without something
  at its end, so a list does not move when its headings change.
  """
  def list_head(assigns) do
    ~H"""
    <div class="box-content flex h-6 items-center pb-minor pl-mid pr-minor">
      <%!-- A group's name as it was typed, not in capitals: set apart by its
      weight and its quieter ink, as a system sidebar's headings are. --%>
      <h2 class={["min-w-0 flex-1 truncate text-meta font-semibold", quiet_class()]}>{@label}</h2>
      {render_slot(@action)}
    </div>
    """
  end

  attr :agent, :map, required: true
  attr :status, :map, required: true
  attr :on, :boolean, default: false, doc: "the page is about this agent"

  attr :beside, :boolean, default: false, doc: "beside an agent: a row replaces it"
  attr :tag, :any, default: nil, doc: "its group, said after its name where no heading does"

  @doc "An agent as a row that leads to it: its mark, its name, what it is doing."
  def agent_row(assigns) do
    ~H"""
    <%!-- Beside an agent the row loads in the page's place. In the app on a
    phone this column is the screen to the left: a row pushed from there
    takes the main screen's place. --%>
    <.link
      navigate={"/agents/" <> @agent.id}
      aria-current={@on && "page"}
      data-shell={if @beside, do: "inline", else: "push"}
      data-drop-agent={@agent.id}
      data-agent-state={@status[:phase]}
      class={[
        row_class(@on),
        "gap-mid data-[over]:ring-2 data-[over]:ring-inset data-[over]:ring-brand-iris/50"
      ]}
    >
      <%!-- Files dropped on the row go to this agent's message box: the
      page goes there and takes them (`data-drop-agent`, in app.js). --%>
      <% {doing, tone} = status_words(@status) %>
      <%!-- The mark holds the icons' column, so the names fall on one line down the page. --%>
      <.agent_mark tone={tone} />
      <span class="min-w-0 flex-1">
        <%!-- Selection changes the row fill only, so the name keeps its width. --%>
        <span class="block truncate text-body font-medium leading-5">
          {@agent.name}
        </span>
        <%!-- Which group it is filed in, where no heading over it says so,
        leads the second line: every row's begins at the same place, so the
        groups read straight down the column as one, and what it is doing
        follows. After the name they began wherever each name ended. --%>
        <span class={["flex items-baseline gap-minor text-meta leading-4", quiet_class()]}>
          <span
            :if={tone not in [:bad, :warn, :ask] and is_binary(@tag) and @tag != ""}
            data-row-group
            class={["max-w-28 flex-none truncate", soft_class()]}
          >
            {@tag}
          </span>
          <span
            :if={tone not in [:bad, :warn, :ask] and is_binary(@tag) and @tag != ""}
            class="flex-none"
            aria-hidden="true"
          >·</span>
          <span class={[
            "min-w-0 truncate",
            tone in [:ask, :bad, :warn] && tone_class(tone)
          ]}>
            {(tone == :live && @status[:doing] && going_words(@status) == nil && @status[:doing]) ||
              doing}
          </span>
        </span>
      </span>
      <%!-- Words in this agent's box not yet sent (a draft): a small dot in the
      voice colour, drawn by dictation.js from the drafts kept on this device. --%>
      <span
        data-draft-mark={@agent.id}
        role="img"
        aria-label="Draft not sent"
        title="Draft not sent"
        class="hidden h-6 w-6 flex-none items-center justify-center"
      >
        <span class="h-2 w-2 rounded-full bg-brand-voice dark:bg-brand-voice-bright"></span>
      </span>
      <%!-- The agent being spoken to: dictation follows the person from
      agent to agent, and this says whose box the words go to. A press on it
      stops listening (dictation.js shows it and takes the press). --%>
      <span
        data-dictation-mark={@agent.id}
        role="button"
        aria-label="Stop dictation"
        title="Stop dictation"
        class="dictation-mark hidden h-6 w-6 flex-none items-center justify-center rounded-full"
      >
        <svg
          class="h-3.5 w-3.5"
          viewBox="0 0 24 24"
          fill="none"
          stroke="currentColor"
          stroke-width="2.2"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
        >
          <rect x="9" y="3" width="6" height="11" rx="3" />
          <path d="M5 11a7 7 0 0 0 14 0M12 18v3" />
        </svg>
      </span>
      <.activity steps={@status[:activity] || []} live={tone == :live} />
    </.link>
    """
  end

  attr :steps, :list, required: true, doc: "steps a minute, the last ten, oldest first"
  attr :live, :boolean, default: false

  # The last ten minutes of an agent's steps as ten bars, one a minute,
  # redrawn once a minute (the agent tells the screens no more often). While
  # it works the newest bar breathes, by opacity alone: the compositor's
  # work, not the page's. Nothing is drawn for an agent quiet all ten.
  defp activity(assigns) do
    top = max(Enum.max(assigns.steps, fn -> 0 end), 6)
    assigns = assign(assigns, bars: Enum.map(assigns.steps, &(min(&1, top) / top)))

    ~H"""
    <.spark
      :if={Enum.any?(@steps, &(&1 > 0))}
      bars={@bars}
      look={if @live, do: :vivid, else: :still}
      live={@live}
      label={"#{Enum.sum(@steps)} steps in the last ten minutes"}
      class={["h-5 w-8 flex-none", !@live && "opacity-60"]}
    />
    """
  end

  # "Ana · api, website": who, and the agents they have open.
  defp looking_at(ids, agents) do
    case agents |> Enum.filter(&(&1.id in ids)) |> Enum.map_join(", ", & &1.name) do
      "" -> "Looking around"
      names -> "On " <> names
    end
  end

  attr :tone, :atom, required: true

  attr :label, :string,
    default: nil,
    doc: "the state in words, where no word stands beside the mark"

  @doc """
  An agent's state as a mark the size of the places' icons: Loopyard's own
  mark turning while it works, otherwise a tile in the state's colour with a
  sign in it, so the state reads without the colour too. The one mark for an
  agent's state: in the column's rows and before the name on its own page.
  """
  def agent_mark(%{tone: :live} = assigns) do
    ~H"""
    <span
      title={@label}
      class={["flex h-5 w-5 flex-none items-center justify-center", tone_class(:live)]}
    >
      <Brand.mark class="h-5 w-5" animated />
      <span :if={@label} class="sr-only">{@label}</span>
    </span>
    """
  end

  def agent_mark(assigns) do
    ~H"""
    <span
      title={@label}
      class={[
        "flex h-5 w-5 flex-none",
        tone_class(@tone)
      ]}
    >
      <%!-- The tile and its sign are one drawing, so the native app, which
      takes the mark beside a name as a picture (`data-shell-mark`), has the
      whole tile and not a sign floating in space. --%>
      <svg class="h-5 w-5" viewBox="0 0 20 20" fill="none" aria-hidden="true">
        <rect
          width="20"
          height="20"
          rx="6"
          fill="currentColor"
          fill-opacity="0.15"
        />
        <path
          d={sign(@tone)}
          transform="translate(4 4)"
          stroke="currentColor"
          stroke-width="1.8"
          stroke-linecap="round"
          stroke-linejoin="round"
        />
      </svg>
      <span :if={@label} class="sr-only">{@label}</span>
    </span>
    """
  end

  # Ready: a tick. Waiting for a person: a question. Trouble or caution: a
  # stroke and a point. At rest: two bars.
  defp sign(:good), do: "M2.5 6.5 5 9l4.5-6"
  defp sign(:ask), do: "M4 4.2a2 2 0 1 1 3 1.8c-.7.4-1 .8-1 1.5M6 10v.1"
  defp sign(:quiet), do: "M4.2 3.5v5M7.8 3.5v5"
  defp sign(_), do: "M6 2.5v4.5M6 9.8v.1"

  defp row_class(on) do
    [
      "focus-ring flex min-h-11 items-center rounded-lg px-mid py-minor text-left text-body",
      if(on, do: "bg-black/10 dark:bg-white/15", else: hover_class())
    ]
  end
end
