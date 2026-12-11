defmodule LoopyardWeb.UI.Rail do
  @moduledoc """
  What the left column is made of, and the agent switcher with it: the bar
  across its top, the places, the agents under their headings, an agent's
  row and its mark. `RailLive` holds the data and composes these; nothing
  else draws an agent's row.
  """
  use Phoenix.Component

  import LoopyardWeb.UI, only: [icon_link: 1]

  import LoopyardWeb.UI.Display, only: [week_used_share: 1, week_slices: 1, line_icon: 1]

  import LoopyardWeb.UI.Look
  import LoopyardWeb.UI.Graph

  alias LoopyardWeb.Presence

  attr :me, :any, default: nil, doc: "the name this browser goes by"
  attr :people, :list, required: true, doc: "who has Loopyard open, and the agents each is on"
  attr :agents, :list, required: true

  slot :inner_block, doc: "the fleet, over whoever is here"

  @doc """
  The column's foot, well apart from the agents and held to the bottom
  when they run long: the fleet, then anyone else here.
  """
  def rail_foot(assigns) do
    ~H"""
    <div class="sticky bottom-0 mt-auto bg-brand-paper-shade pb-2 pt-10 dark:bg-brand-ink-raised">
      {render_slot(@inner_block)}
      <%!-- Anyone else here is named in full: a letter alone says nothing. --%>
      <p id="people" class="flex flex-wrap gap-1 px-3 pt-2 empty:hidden">
        <span
          :for={{name, ids} <- @people}
          :if={not Presence.same?(name, @me)}
          title={name <> " · " <> looking_at(ids, @agents)}
          class={["inline-flex h-7 max-w-24 items-center rounded-full px-2 text-meta", inset_class()]}
        >
          <span class="truncate">{name}</span>
          <span class="sr-only">, {looking_at(ids, @agents)}</span>
        </span>
      </p>
    </div>
    """
  end

  attr :on, :boolean, default: false, doc: "the page is Home, or a page under it"
  attr :beside, :boolean, default: false, doc: "beside an agent: Home replaces it"
  attr :accounts, :list, required: true, doc: "every account: the week across them"
  attr :machines, :list, required: true, doc: "`Loopyard.Machines.list/0`"
  attr :vitals, :map, required: true, doc: "each machine's vitals, by id"
  attr :remote, :any, required: true, doc: "`Loopyard.Remote.status/0`"
  attr :ports, :integer, required: true

  @doc """
  Everything that is not an agent, under the agents and apart from them:
  a row for each part of Home, the week's inference burning down first,
  then each machine, remote access, devices and ports. "Fleet" opens Home.
  """
  def rail_fleet(assigns) do
    assigns =
      assign(assigns,
        up: match?(%{up: true}, assigns.remote),
        share: week_used_share(assigns.accounts)
      )

    ~H"""
    <div id="rail-fleet" class="pb-1">
      <div class="box-content flex h-6 items-center pb-0.5 pl-3 pr-1">
        <.link
          id="rail-home"
          navigate="/"
          aria-current={@on && "page"}
          data-shell={if @beside, do: "inline", else: "push"}
          title="Home: the agents, inference, machines and devices"
          class={[
            "focus-ring -mx-1 rounded px-1 text-meta font-semibold",
            if(@on, do: "text-neutral-900 dark:text-neutral-100", else: quiet_class()),
            "hover:text-neutral-900 dark:hover:text-neutral-100"
          ]}
        >
          Fleet ›
        </.link>
      </div>
      <.fleet_row :if={@accounts != []} to="/accounts" label="Inference" sign={:fuel}>
        <.week_slices accounts={@accounts} class="h-1 w-16" />
        <span class="w-9 text-right tabular-nums">
          {if @share, do: "#{round(@share * 100)}%", else: "–"}
        </span>
      </.fleet_row>
      <.fleet_row
        :for={m <- @machines}
        to={"/machines/" <> m.machine.id}
        label={m.machine.name || m.machine.id}
        sign={:machine}
      >
        <%= if m.attached do %>
          <% v = @vitals[m.machine.id] || %{} %>
          <span class="tabular-nums">
            CPU {cpu_text(v)} · Mem {mem_text(v)}
          </span>
        <% else %>
          <span class={tone_class(:bad)}>Offline</span>
        <% end %>
      </.fleet_row>
      <.fleet_row to="/remote" label="Remote access" sign={:globe}>
        <span class={@up && tone_class(:good)}>{if @up, do: "On", else: "Off"}</span>
      </.fleet_row>
      <.fleet_row to="/people" label="Devices" sign={:laptop} />
      <.fleet_row to="/ports" label="Ports" sign={:plug}>
        <span :if={@ports > 0} class="tabular-nums">{@ports} open</span>
      </.fleet_row>
    </div>
    """
  end

  attr :to, :string, required: true
  attr :label, :string, required: true
  attr :sign, :atom, required: true
  slot :inner_block, doc: "its state, quietly, at the row's end"

  # One part of the fleet as a row, its sign in the agents' icon column.
  defp fleet_row(assigns) do
    ~H"""
    <.link navigate={@to} data-shell="push" class={[row_class(false, false), "gap-3 md:min-h-7"]}>
      <span class={["flex h-5 w-5 flex-none items-center justify-center", quiet_class()]}>
        <.line_icon :if={@sign in [:globe, :laptop, :plug]} name={@sign} class="h-4 w-4" />
        <svg
          :if={@sign == :machine}
          viewBox="0 0 20 20"
          fill="currentColor"
          class="h-4 w-4"
          aria-hidden="true"
        >
          <path d="M3.5 4A1.5 1.5 0 0 0 2 5.5v7A1.5 1.5 0 0 0 3.5 14H8v1.5H6.5a.75.75 0 0 0 0 1.5h7a.75.75 0 0 0 0-1.5H12V14h4.5a1.5 1.5 0 0 0 1.5-1.5v-7A1.5 1.5 0 0 0 16.5 4h-13Z" />
        </svg>
        <svg
          :if={@sign == :fuel}
          viewBox="0 0 20 20"
          fill="none"
          stroke="currentColor"
          stroke-width="1.8"
          stroke-linecap="round"
          class="h-4 w-4"
          aria-hidden="true"
        >
          <path d="M3.5 13.5a6.5 6.5 0 1 1 13 0M10 13.5l3-4" />
        </svg>
      </span>
      <span class="min-w-0 flex-1 truncate text-meta font-medium">{@label}</span>
      <span class={["flex flex-none items-center gap-2 text-meta", quiet_class()]}>
        {render_slot(@inner_block)}
      </span>
    </.link>
    """
  end

  defp cpu_text(%{cpus: n, cpu: cpu}) when is_integer(n) and n > 0 and is_number(cpu),
    do: "#{round(min(cpu / (n * 100), 1) * 100)}"

  defp cpu_text(_), do: "–"

  defp mem_text(%{mem_used_kb: used, mem_total_kb: total})
       when is_number(used) and is_number(total) and total > 0,
       do: "#{round(used / total * 100)}"

  defp mem_text(_), do: "–"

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
        "focus-ring tap-target inline-flex h-11 items-center gap-2 rounded-lg px-3 text-meta aria-pressed:text-brand-iris dark:aria-pressed:text-brand-iris-bright",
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

  attr :switcher, :boolean,
    default: false,
    doc: "a phone's page of agents: targets sized for a finger"

  slot :inner_block, required: true, doc: "how the agents are listed"

  @doc """
  The top of the column, the same on every screen: how the agents are
  listed, and a new one. Nothing else: the way home and everything that is
  not an agent is at the foot.
  """
  def rail_head(assigns) do
    ~H"""
    <div class={[
      "flex flex-none items-center gap-2 pl-3 pr-1",
      if(@switcher, do: "h-14", else: "h-10")
    ]}>
      <div class="min-w-0 flex-1">{render_slot(@inner_block)}</div>
      <.icon_link
        id={if @switcher, do: "new-agent", else: "rail-new-agent"}
        to="/agents/new"
        label="New agent"
        icon={:plus}
        small={!@switcher}
        data-shell="sheet"
        data-shell-toolbar
      />
    </div>
    """
  end

  attr :sections, :list, required: true, doc: "`{heading, agents}`, in order"
  attr :statuses, :map, required: true
  attr :current, :string, default: nil, doc: "the agent the page is about"

  attr :beside, :boolean,
    default: false,
    doc: "beside an agent, or in the switcher: a row replaces it"

  attr :add, :boolean, default: false, doc: "each heading is a group, with a plus that adds to it"

  @doc "The agents under their headings."
  def agent_list(assigns) do
    ~H"""
    <%!-- A heading belongs to the agents under it: close to them, with more
    room above it than between it and its first agent. --%>
    <section :for={{group, agents} <- @sections} class="pt-6 first:pt-3">
      <.list_head label={if @add and group == "", do: "Agents", else: group}>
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
      <ul class="space-y-px">
        <li :for={agent <- agents}>
          <.agent_row
            agent={agent}
            status={@statuses[agent.id] || %{}}
            on={agent.id == @current}
            beside={@beside}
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
    <div class="box-content flex h-6 items-center pb-0.5 pl-3 pr-1">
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
      class={[
        row_class(@on, false),
        "gap-3 py-1.5 md:py-1 data-[over]:ring-2 data-[over]:ring-inset data-[over]:ring-brand-iris/50"
      ]}
    >
      <%!-- Files dropped on the row go to this agent's message box: the
      page goes there and takes them (`data-drop-agent`, in app.js). --%>
      <% {doing, tone} = status_words(@status) %>
      <%!-- The mark holds the icons' column, so the names fall on one line down the page. --%>
      <.agent_mark tone={tone} />
      <span class="min-w-0 flex-1">
        <%!-- The names are a sidebar's size, as the system's are (on a phone that size is the body's). --%>
        <span class={[
          "block truncate text-meta leading-5",
          if(@on, do: "font-semibold", else: "font-medium")
        ]}>{@agent.name}</span>
        <span class={["block truncate text-meta leading-4", quiet_class()]}>
          {(tone == :live && @status[:doing] && going_words(@status) == nil && @status[:doing]) ||
            doing}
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
      class="h-5 w-8 flex-none"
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
    <span title={@label} class={["flex h-5 w-5 flex-none", tone_class(@tone)]}>
      <%!-- The tile and its sign are one drawing, so the native app, which
      takes the mark beside a name as a picture (`data-shell-mark`), has the
      whole tile and not a sign floating in space. --%>
      <svg class="h-5 w-5" viewBox="0 0 20 20" fill="none" aria-hidden="true">
        <rect width="20" height="20" rx="6" fill="currentColor" fill-opacity="0.15" />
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

  # A chosen row is shaded, and its words are semibold unless the row sets
  # its own weights (an agent's: the name heavier, the line under it never).
  defp row_class(on, weighted) do
    [
      "focus-ring flex min-h-11 items-center rounded-lg px-3 py-1 text-left text-body md:min-h-8",
      if(on,
        do: ["bg-black/10 dark:bg-white/15", weighted && "font-semibold"],
        else: hover_class()
      )
    ]
  end
end
