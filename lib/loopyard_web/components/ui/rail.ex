defmodule LoopyardWeb.UI.Rail do
  @moduledoc """
  What the left column is made of, and the agent switcher with it: the bar
  across its top, the places, the agents under their headings, an agent's
  row and its mark. `RailLive` holds the data and composes these; nothing
  else draws an agent's row.
  """
  use Phoenix.Component

  import LoopyardWeb.UI, only: [icon_link: 1]

  import LoopyardWeb.UI.Display,
    only: [gear_icon: 1, week_used: 1, week_used_share: 1, week_stack: 1, ring: 1]

  import LoopyardWeb.UI.Look

  alias LoopyardWeb.Presence

  attr :label, :string, required: true
  attr :used, :any, required: true, doc: "a share, 0 to 1, or nil when not read"

  # One of the machine's dials: what it is drawn in its middle, how full
  # beneath.
  defp dial(assigns) do
    ~H"""
    <span class="flex items-center gap-2" title={@label}>
      <.ring parts={[@used]} label={@label} class="w-8 flex-none">
        <.usage_icon kind={@label} />
      </.ring>
      <span class="text-meta tabular-nums">
        <span class="sr-only">{@label}</span>
        {if @used, do: "#{round(@used * 100)}%", else: "–"}
      </span>
    </span>
    """
  end

  attr :kind, :string, required: true

  # What each ring is of, drawn rather than spelled: a spark for inference,
  # a chip, a memory stick, a drive.
  defp usage_icon(assigns) do
    ~H"""
    <svg
      class={["h-4 w-4", quiet_class()]}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.8"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <%= case @kind do %>
        <% "Inference" -> %>
          <path d="M12 3.5l1.9 5.1a2 2 0 0 0 1.2 1.2l5.1 1.9-5.1 1.9a2 2 0 0 0-1.2 1.2L12 20l-1.9-5.2a2 2 0 0 0-1.2-1.2L3.8 11.7l5.1-1.9a2 2 0 0 0 1.2-1.2z" />
        <% "CPU" -> %>
          <rect x="6.5" y="6.5" width="11" height="11" rx="1.5" />
          <path d="M10 3.5v3M14 3.5v3M10 17.5v3M14 17.5v3M3.5 10h3M3.5 14h3M17.5 10h3M17.5 14h3" />
        <% "Memory" -> %>
          <rect x="3.5" y="7" width="17" height="9" rx="1.5" />
          <path d="M7.5 16v2.5M11 16v2.5M14.5 16v2.5M18 16v2.5M7.5 10.5v2M11 10.5v2M14.5 10.5v2" />
        <% _disk -> %>
          <rect x="3.5" y="13" width="17" height="6.5" rx="1.5" />
          <path d="M5.5 13l2.2-7a1.5 1.5 0 0 1 1.4-1h5.8a1.5 1.5 0 0 1 1.4 1l2.2 7" />
          <path d="M16.5 16.25h.01" />
      <% end %>
    </svg>
    """
  end

  # How full the machine is, each a share: CPU from what its processes take
  # (else its load) over its cores, memory held, disk written.
  defp machine_meters(m) do
    cpu =
      cond do
        m.cpus && m.cpu -> min(m.cpu / 100 / m.cpus, 1.0)
        m.cpus && m.load -> min(m.load / m.cpus, 1.0)
        true -> nil
      end

    mem = m.mem_total_kb && m.mem_used_kb && m.mem_used_kb / m.mem_total_kb
    disk = m.disk_total_kb && m.disk_free_kb && 1 - m.disk_free_kb / m.disk_total_kb
    [{"CPU", cpu}, {"Memory", mem}, {"Disk", disk}]
  end

  attr :me, :any, default: nil, doc: "the name this browser goes by"
  attr :people, :list, required: true, doc: "who has Loopyard open, and the agents each is on"
  attr :agents, :list, required: true
  attr :active, :string, default: nil, doc: "the place the page is in"
  attr :accounts, :list, required: true, doc: "every account: the week's ring is the way to them"
  attr :machine, :map, default: nil, doc: "`Loopyard.Vitals.machine/1` of the machine in view"
  attr :sound_id, :string, default: "sound", doc: "the sound button's id (one per page)"

  @doc """
  The column's foot, the same on every page and held to the bottom: what
  is true everywhere, and nothing that is a place. Anyone else here, then
  one row: the week as a ring with what is left of it (the way to the
  accounts), sound and you.
  """
  def rail_foot(assigns) do
    ~H"""
    <div class="sticky bottom-0 mt-auto bg-brand-paper-shade pb-2 pt-4 dark:bg-brand-ink-raised">
      <%!-- Anyone else here is named in full: a letter alone says nothing. --%>
      <p id="people" class="flex flex-wrap gap-1 px-3 pb-1 empty:hidden">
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
      <%!-- What is being used, at a glance, the same on every screen. The
      week of inference is a bar (it runs down and does not come back till
      the week turns): a box per account, the figure beside it. The machine
      is three dials (they rise and fall): one way in to its page. --%>
      <.link
        id="usage-inference"
        navigate="/accounts"
        data-shell="push"
        title={"Inference this week, across the accounts: " <> (week_used(@accounts) || "not read yet")}
        aria-current={@active == "accounts" && "page"}
        class={[row_class(@active == "accounts"), "gap-2"]}
      >
        <.usage_icon kind="Inference" />
        <span class="sr-only">Inference this week</span>
        <.week_stack accounts={@accounts} class="min-w-0 flex-1" />
        <span class="w-9 flex-none text-right text-meta tabular-nums">
          {if share = week_used_share(@accounts), do: "#{round(share * 100)}%", else: "–"}
        </span>
      </.link>
      <.link
        :if={@machine}
        id="usage-machine"
        navigate={"/machines/" <> @machine.id}
        data-shell="push"
        title="This machine: its CPU, memory and disk over the last half hour"
        aria-current={@active == "machines" && "page"}
        class={[row_class(@active == "machines"), "justify-between gap-2"]}
      >
        <.dial :for={{label, used} <- machine_meters(@machine)} label={label} used={used} />
      </.link>
      <%!-- You, then what is yours to set: sound on this device, settings. --%>
      <div class="mt-2 flex items-center gap-1 border-t border-black/5 px-1 pt-2 dark:border-white/10">
        <a
          :if={@me}
          href="/hello"
          data-shell="sheet"
          title={"You are " <> @me <> ". Change your name"}
          class={[row_class(false), "min-w-0 flex-1 gap-2 !px-2"]}
        >
          <.you_face me={@me} />
          <span class="truncate text-meta">{@me}</span>
        </a>
        <span :if={!@me} class="flex-1" />
        <.link
          navigate="/"
          data-shell="push"
          title="Home: everything that is not an agent"
          aria-label="Loopyard"
          aria-current={@active == "home" && "page"}
          class={[
            "focus-ring tap-target inline-flex h-11 w-11 flex-none items-center justify-center rounded-lg md:h-8 md:w-8",
            hover_class()
          ]}
        >
          <Brand.mark class="h-5 w-5" />
        </.link>
        <%!-- Aural is hidden while it is not ready; its page is still at /aural. --%>
        <button
          type="button"
          id={@sound_id}
          phx-hook="Sound"
          phx-update="ignore"
          aria-pressed="false"
          title="Sound: a chime when an agent finishes, needs you or is in trouble"
          class={[
            "focus-ring tap-target inline-flex h-11 w-11 items-center justify-center rounded-lg md:h-8 md:w-8 aria-pressed:text-brand-iris dark:aria-pressed:text-brand-iris-bright",
            quiet_class(),
            hover_class()
          ]}
        >
          <svg class="h-4 w-4" viewBox="0 0 20 20" fill="currentColor" aria-hidden="true">
            <path d="M9.4 3.3a.75.75 0 0 1 1.1.7v12a.75.75 0 0 1-1.2.6L5.4 13.5H3.5A1.5 1.5 0 0 1 2 12V8a1.5 1.5 0 0 1 1.5-1.5h1.9l4-3.2Zm3.9 3.4a.75.75 0 0 1 1 0 4.6 4.6 0 0 1 0 6.6.75.75 0 1 1-1-1.1 3.1 3.1 0 0 0 0-4.4.75.75 0 0 1 0-1.1Z" />
          </svg>
          <span data-word class="sr-only">Sound off</span>
        </button>
        <.link
          id="settings"
          navigate="/settings"
          data-shell="push"
          title="Settings"
          aria-label="Settings"
          class={[
            "focus-ring tap-target inline-flex h-11 w-11 flex-none items-center justify-center rounded-lg md:h-8 md:w-8",
            quiet_class(),
            hover_class()
          ]}
        >
          <.gear_icon class="h-5 w-5" />
        </.link>
      </div>
    </div>
    """
  end

  attr :me, :string, required: true

  defp you_face(assigns) do
    ~H"""
    <span
      aria-hidden="true"
      class={[
        "inline-flex h-7 w-7 flex-none items-center justify-center rounded-full text-meta font-semibold uppercase",
        inset_class(),
        tone_class(:live)
      ]}
    >
      {String.first(@me)}
    </span>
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
      if(@switcher, do: "h-14", else: "h-12")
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
    <section :for={{group, agents} <- @sections} class="pt-4">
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
    <div class="box-content flex h-6 items-center pb-1.5 pl-3 pr-1">
      <h2 class="placard min-w-0 flex-1 truncate">{@label}</h2>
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
        row_class(@on),
        "gap-3 py-1.5 data-[over]:ring-2 data-[over]:ring-inset data-[over]:ring-brand-iris/50"
      ]}
    >
      <%!-- Files dropped on the row go to this agent's message box: the
      page goes there and takes them (`data-drop-agent`, in app.js). --%>
      <% {doing, tone} = status_words(@status) %>
      <%!-- The mark holds the icons' column, so the names fall on one line down the page. --%>
      <.agent_mark tone={tone} />
      <span class="min-w-0 flex-1">
        <span class="block truncate leading-5">{@agent.name}</span>
        <span class={["block truncate text-meta leading-4", quiet_class()]}>
          {doing}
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
    assigns = assign(assigns, top: top, count: length(assigns.steps))

    ~H"""
    <span
      :if={Enum.any?(@steps, &(&1 > 0))}
      class="flex h-5 w-8 flex-none items-end gap-px"
      role="img"
      aria-label={"#{Enum.sum(@steps)} steps in the last ten minutes"}
    >
      <span
        :for={{n, i} <- Enum.with_index(@steps)}
        class={[
          "w-0.5 flex-1 rounded-sm",
          if(n > 0,
            do: "bg-brand-iris/70 dark:bg-brand-iris-bright/70",
            else: "bg-black/10 dark:bg-white/10"
          ),
          (@live and i == @count - 1 and n > 0) && "activity-now"
        ]}
        style={"height: #{max(2, round(min(n, @top) / @top * 20))}px"}
      ></span>
    </span>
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

  defp row_class(on) do
    [
      "focus-ring flex min-h-11 items-center rounded-lg px-3 py-1 text-left text-body md:min-h-8",
      if(on,
        do: "bg-black/10 font-semibold dark:bg-white/15",
        else: hover_class()
      )
    ]
  end
end
