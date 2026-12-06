defmodule LoopyardWeb.UI.Rail do
  @moduledoc """
  What the left column is made of, and the agent switcher with it: the bar
  across its top, the places, the agents under their headings, an agent's
  row and its mark. `RailLive` holds the data and composes these; nothing
  else draws an agent's row.
  """
  use Phoenix.Component

  import LoopyardWeb.UI, only: [places: 0, icon_link: 1, aural_link: 1]
  import LoopyardWeb.UI.Look

  alias LoopyardWeb.Presence

  attr :me, :any, default: nil, doc: "the name this browser goes by"
  attr :people, :list, required: true, doc: "who has Loopyard open, and the agents each is on"
  attr :agents, :list, required: true

  @doc "The column's top bar: the way home, sound, anyone else here, and you."
  def rail_top(assigns) do
    ~H"""
    <div class="flex h-14 flex-none items-center gap-1">
      <.link
        navigate="/"
        class="focus-ring inline-flex min-h-11 min-w-11 items-center justify-center"
        aria-label="Loopyard"
      >
        <Brand.mark class="h-6 w-6" />
      </.link>
      <div class="ml-auto flex items-center gap-1">
        <.aural_link class="h-8 w-8" />
        <button
          type="button"
          id="sound"
          phx-hook="Sound"
          phx-update="ignore"
          aria-pressed="false"
          title="Sound: a chime when an agent finishes, needs you or is in trouble"
          class={[
            "focus-ring tap-target inline-flex h-8 w-8 items-center justify-center rounded-lg aria-pressed:text-brand-iris dark:aria-pressed:text-brand-iris-bright",
            quiet_class(),
            hover_class()
          ]}
        >
          <svg class="h-4 w-4" viewBox="0 0 20 20" fill="currentColor" aria-hidden="true">
            <path d="M9.4 3.3a.75.75 0 0 1 1.1.7v12a.75.75 0 0 1-1.2.6L5.4 13.5H3.5A1.5 1.5 0 0 1 2 12V8a1.5 1.5 0 0 1 1.5-1.5h1.9l4-3.2Zm3.9 3.4a.75.75 0 0 1 1 0 4.6 4.6 0 0 1 0 6.6.75.75 0 1 1-1-1.1 3.1 3.1 0 0 0 0-4.4.75.75 0 0 1 0-1.1Z" />
          </svg>
          <span data-word class="sr-only">Sound off</span>
        </button>
        <%!-- Anyone else here is named in full: a letter alone says nothing. --%>
        <span id="people" class="flex min-w-0 items-center gap-1">
          <span
            :for={{name, ids} <- @people}
            :if={not Presence.same?(name, @me)}
            title={name <> " · " <> looking_at(ids, @agents)}
            class={[
              "inline-flex h-7 max-w-24 items-center rounded-full px-2 text-meta",
              inset_class()
            ]}
          >
            <span class="truncate">{name}</span>
            <span class="sr-only">, {looking_at(ids, @agents)}</span>
          </span>
        </span>
        <a
          :if={@me}
          href="/hello"
          title={"You are " <> @me <> ". Change your name"}
          class={[face_class(), "focus-ring tap-target", tone_class(:live)]}
        >
          <span aria-hidden="true">{String.first(@me)}</span>
          <span class="sr-only">You are {@me}. Change your name</span>
        </a>
      </div>
    </div>
    """
  end

  attr :active, :atom, default: nil, doc: "the place the page is in"

  @doc "The places, one row each."
  def place_list(assigns) do
    ~H"""
    <div class="space-y-px">
      <.link
        :for={{key, label, to, drawing} <- places()}
        navigate={to}
        aria-current={@active == key && "page"}
        class={[row_class(@active == key), "gap-3"]}
      >
        <svg
          class={["h-5 w-5 flex-none p-0.5", quiet_class()]}
          viewBox="0 0 20 20"
          fill="currentColor"
          fill-rule="evenodd"
          aria-hidden="true"
        >
          <path d={drawing} />
        </svg>
        {label}
      </.link>
    </div>
    """
  end

  attr :sections, :list, required: true, doc: "`{heading, agents}`, in order"
  attr :statuses, :map, required: true
  attr :current, :string, default: nil, doc: "the agent the page is about"
  attr :add, :boolean, default: false, doc: "each heading is a group, with a plus that adds to it"

  @doc """
  The agents under their headings. Beside an agent the same list is the
  native app's agent switcher, the menu under the agent's name in its bar
  (Hyperkit's `data-shell-menu`): each heading a section, each row an item
  with its state as an icon and a second line. One list, so it is as live
  as the column is, and a browser draws nothing more.
  """
  def agent_list(assigns) do
    ~H"""
    <div data-shell-menu={@current != nil} class="contents">
      <section
        :for={{group, agents} <- @sections}
        role="group"
        aria-label={heading(group, @add)}
        class="pt-4"
      >
        <.list_head label={heading(group, @add)}>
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
              data-shell-label="New agent"
              data-shell-icon="plus"
            />
          </:action>
        </.list_head>
        <ul class="space-y-px">
          <li :for={agent <- agents}>
            <.agent_row
              agent={agent}
              status={@statuses[agent.id] || %{}}
              on={agent.id == @current}
              beside={@current != nil}
            />
          </li>
        </ul>
      </section>
    </div>
    """
  end

  defp heading("", true), do: "Agents"
  defp heading(group, _add), do: group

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
  attr :beside, :boolean, default: false, doc: "the page is about an agent: a row replaces it"

  @doc "An agent as a row that leads to it: its mark, its name, what it is doing."
  def agent_row(assigns) do
    {doing, tone} = status_words(assigns.status)
    assigns = assign(assigns, doing: doing, tone: tone)

    ~H"""
    <.link
      navigate={"/agents/" <> @agent.id}
      aria-current={@on && "page"}
      data-shell={if @beside, do: "inline", else: "push"}
      data-shell-icon={shell_icon(@tone)}
      data-drop-agent={@agent.id}
      class={[
        row_class(@on),
        "gap-3 py-1.5 data-[over]:ring-2 data-[over]:ring-inset data-[over]:ring-brand-iris/50"
      ]}
    >
      <%!-- Files dropped on the row go to this agent's message box: the
      page goes there and takes them (`data-drop-agent`, in app.js). --%>
      <%!-- The mark holds the icons' column, so the names fall on one line down the page. --%>
      <.agent_mark tone={@tone} />
      <span class="min-w-0 flex-1">
        <span data-shell-title class="block truncate leading-5">{@agent.name}</span>
        <span data-shell-subtitle class={["block truncate text-meta leading-4", quiet_class()]}>
          {@doing}
        </span>
      </span>
    </.link>
    """
  end

  # "Ana · api, website": who, and the agents they have open.
  defp looking_at(ids, agents) do
    case agents |> Enum.filter(&(&1.id in ids)) |> Enum.map_join(", ", & &1.name) do
      "" -> "Looking around"
      names -> "On " <> names
    end
  end

  # A person as a round tile with their initial.
  defp face_class do
    [
      "inline-flex h-7 w-7 flex-none items-center justify-center rounded-full text-meta font-semibold uppercase ring-2 ring-brand-paper-shade dark:ring-brand-ink-raised",
      inset_class()
    ]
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
        "relative flex h-5 w-5 flex-none items-center justify-center overflow-hidden rounded-md",
        tone_class(@tone)
      ]}
    >
      <span class="absolute inset-0 bg-current opacity-15" aria-hidden="true"></span>
      <svg
        class="relative h-3 w-3"
        viewBox="0 0 12 12"
        fill="none"
        stroke="currentColor"
        stroke-width="1.8"
        stroke-linecap="round"
        stroke-linejoin="round"
        aria-hidden="true"
      >
        <path d={sign(@tone)} />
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

  # The state's sign as the SF Symbol nearest it, for the app's switcher.
  defp shell_icon(:live), do: "ellipsis.circle"
  defp shell_icon(:good), do: "checkmark.circle"
  defp shell_icon(:ask), do: "questionmark.circle"
  defp shell_icon(:quiet), do: "pause.circle"
  defp shell_icon(_), do: "exclamationmark.circle"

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
