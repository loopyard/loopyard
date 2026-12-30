defmodule LoopyardWeb.UI.Panel do
  @moduledoc """
  The column beside an agent, drawn from one small set of parts so every
  group in it reads the same way:

    * `panel_group/1` — a group: its name, and on the same line WHAT it is
      (the machine's name, the account's name) with a way in. Tapping the
      line opens it.
    * `panel_fact/1` — a word and its value, for what is so (folder, model).
    * `panel_stat/1` — a measure: its word, a small picture, its figure. The
      picture is a row of bars rising from zero for a measure over time
      (`bars`), a bar for how much of something is used (`used`), or none.

  Every row sits on one grid: word | picture | figure. The figure is always
  at the right edge, in tabular numbers; words are in the label ink, values
  and figures in the body ink. Pictures are grey: the column is for
  watching, and colour there is kept for a state that needs a person. Where a
  pointer can hover, even that colour is muted until the group is hovered.
  """
  use Phoenix.Component

  import LoopyardWeb.UI.Look
  import LoopyardWeb.UI.Graph
  import LoopyardWeb.UI.Display, only: [line_icon: 1, account_use: 1]

  attr :title, :string, required: true
  attr :class, :any, default: nil, doc: "placement in the parent grid"
  slot :inner_block, required: true

  @doc "A titled group of controls on the settings page."
  def settings_group(assigns) do
    ~H"""
    <section class={["min-w-0 space-y-mid", @class]}>
      <h2 class="text-title font-semibold">{@title}</h2>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  slot :inner_block, required: true

  @doc "One labelled setting. The control keeps its own form and events."
  def settings_field(assigns) do
    ~H"""
    <div id={@id}>
      <h3 class={["pb-near text-meta font-medium", quiet_class()]}>{@label}</h3>
      {render_slot(@inner_block)}
    </div>
    """
  end

  # word | picture | figure
  @grid "grid grid-cols-[4.5rem_minmax(0,1fr)_4.75rem] items-center gap-x-mid"

  attr :label, :string, default: nil
  attr :identity, :string, default: nil, doc: "what this group is: a machine's or account's name"
  attr :navigate, :string, default: nil
  attr :shell, :string, default: "push", doc: "how the app opens it: `push` or `sheet`"
  attr :title, :string, default: nil
  attr :id, :string, default: nil
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  slot :popover,
    doc: """
    where what the group is gets changed, in place: the line opens it as the
    web's own popover under it (light-dismissed, no window), in the app as in
    a browser, so it is the same as every other menu in the column (handed to
    the app as a popover of the `navigate` page it came out a different
    thing, with a title, somewhere else, Dec 2026)
    """

  def panel_group(assigns) do
    assigns = assign(assigns, :pop, assigns[:id] && assigns[:id] <> "-pop")

    ~H"""
    <%!-- Its graphs are calm (grey) until a pointer rests on their row
    (`LoopyardWeb.UI.Graph`); an exceptional one is in colour always. --%>
    <section
      id={@id}
      class={[
        "pt-apart first:pt-0",
        @class
      ]}
      {@rest}
    >
      <button
        :if={@popover != [] && @pop}
        type="button"
        popovertarget={@pop}
        title={@title}
        data-panel-head
        style={"anchor-name: --#{@pop}"}
        class={[
          "focus-ring flex min-h-9 w-full items-center gap-near rounded-lg px-mid text-left",
          hover_class()
        ]}
      >
        <.head label={@label} identity={@identity} />
        <span aria-hidden="true" class={["flex flex-none items-center", faint_class()]}>
          <LoopyardWeb.UI.Display.line_icon name={:down} class="h-3.5 w-3.5" weight="2" />
        </span>
      </button>
      <.panel_popover :if={@popover != [] && @pop} id={@pop}>
        {render_slot(@popover)}
      </.panel_popover>
      <.link
        :if={@navigate && (@popover == [] or !@pop)}
        navigate={@navigate}
        data-shell={@shell}
        title={@title}
        data-panel-head
        class={["focus-ring flex min-h-9 items-center gap-near rounded-lg px-mid", hover_class()]}
      >
        <.head label={@label} identity={@identity} />
        <span aria-hidden="true" class={faint_class()}>›</span>
      </.link>
      <div
        :if={!@navigate and @label}
        data-panel-head
        class="flex min-h-9 items-center gap-near px-mid"
      >
        <.head label={@label} identity={@identity} />
      </div>
      <dl class={[grid(), "px-mid text-meta"]}>
        {render_slot(@inner_block)}
      </dl>
    </section>
    """
  end

  defp head(assigns) do
    ~H"""
    <%!-- A group's name in full ink and weight, over rows whose words are
    quiet: the heading is what the eye finds first, and the groups are told
    apart by the space between them (apart) against none between rows. --%>
    <h2 class="flex-none text-meta font-semibold text-neutral-900 dark:text-neutral-100">{@label}</h2>
    <span :if={@identity} class="min-w-0 flex-1 truncate text-right text-meta">
      {@identity}
    </span>
    <span :if={!@identity} class="flex-1"></span>
    """
  end

  attr :label, :string, required: true
  attr :title, :string, default: nil
  attr :mono, :boolean, default: false, doc: "a path: cut at the front, where paths differ"
  attr :navigate, :string, default: nil, doc: "where it is changed; the row is then tappable"
  attr :shell, :string, default: "sheet"

  attr :popover, :string,
    default: nil,
    doc: "the id of a popover it opens, under it, to change it in place"

  attr :popup_role, :string, default: "menu", values: ~w(menu dialog)
  attr :rest, :global
  slot :inner_block, required: true

  @doc """
  A word and its value; tappable when it can be changed: with a ⌄ when it
  opens a menu in place (`popover`, its opener anchored as `--<id>`), a ›
  when it leads to a page.
  """
  def panel_fact(%{popover: pop} = assigns) when is_binary(pop) do
    ~H"""
    <button
      type="button"
      popovertarget={@popover}
      aria-haspopup={@popup_role}
      style={"anchor-name: --#{@popover}"}
      title={@title}
      class={[
        "focus-ring graph-host col-span-3 -mx-mid grid min-h-7 coarse:min-h-11 grid-cols-subgrid items-center rounded-md px-mid text-left",
        hover_class()
      ]}
      {@rest}
    >
      <span class={["truncate", quiet_class()]}>{@label}</span>
      <span class="col-span-2 flex min-w-0 items-center justify-end gap-near">
        <span class="min-w-0 truncate text-right">{render_slot(@inner_block)}</span>
        <span aria-hidden="true" class={["flex flex-none items-center", faint_class()]}>
          <LoopyardWeb.UI.Display.line_icon name={:down} class="h-3.5 w-3.5" weight="2" />
        </span>
      </span>
    </button>
    """
  end

  def panel_fact(assigns) do
    ~H"""
    <.row navigate={@navigate} shell={@shell} title={@title} {@rest}>
      <dt class={["truncate", quiet_class()]}>{@label}</dt>
      <dd class={[
        "col-span-2 flex min-w-0 items-center gap-near",
        @mono && "literal"
      ]}>
        <span
          :if={@mono}
          class="min-w-0 flex-1 truncate text-right [direction:rtl]"
        ><bdi>{render_slot(@inner_block)}</bdi></span>
        <span :if={!@mono} class="min-w-0 flex-1 truncate text-right">{render_slot(@inner_block)}</span>
        <span :if={@navigate} aria-hidden="true" class={["flex-none", faint_class()]}>›</span>
      </dd>
    </.row>
    """
  end

  attr :label, :string, required: true
  attr :figure, :string, default: nil
  attr :bars, :list, default: nil, doc: "readings over time, as `bars/2` makes them"
  attr :used, :any, default: nil, doc: "0 to 1: how much is used, as a bar"
  attr :tone, :atom, default: nil, doc: "only when it is exceptional: `:warn` or `:bad`"
  attr :limit, :string, default: nil, doc: "a limit's name: its bar in that limit's colour"
  attr :title, :string, default: nil, doc: "more about it, for a pointer resting on it"
  attr :rest, :global

  @doc """
  A measure: word | picture | figure. Grey and quiet unless `tone` says it
  is exceptional, when the figure and the bar take that colour.
  """
  # With no graph, share the entire row between the label and value.
  def panel_stat(%{bars: nil, used: nil} = assigns) do
    ~H"""
    <div
      class="col-span-3 flex min-h-7 items-baseline justify-between gap-mid py-minor"
      title={@title}
      {@rest}
    >
      <dt class={["flex-none", quiet_class()]}>{@label}</dt>
      <dd class={["min-w-0 break-words text-right tabular-nums", @tone && tone_class(@tone)]}>
        {@figure || "–"}
      </dd>
    </div>
    """
  end

  def panel_stat(assigns) do
    ~H"""
    <.row title={@title} {@rest}>
      <dt class={["truncate", quiet_class()]}>{@label}</dt>
      <dd class="min-w-0">
        <.spark :if={@bars} bars={@bars} tone={@tone} />
        <.fill :if={is_number(@used) and !@limit} used={@used} tone={@tone} label={@label} />
        <LoopyardWeb.UI.Graph.limit_bar
          :if={is_number(@used) and @limit}
          name={@limit}
          used={@used}
          label={@label}
        />
      </dd>
      <dd class={["truncate text-right tabular-nums", @tone && tone_class(@tone)]}>
        {@figure || "–"}
      </dd>
    </.row>
    """
  end

  attr :navigate, :string, default: nil
  attr :shell, :string, default: "sheet"
  attr :title, :string, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  # One row of the grid, spanning it and sharing its columns; a link when it
  # leads to where its value is changed.
  defp row(assigns) do
    ~H"""
    <div class="graph-host col-span-3 grid grid-cols-subgrid items-center" title={@title} {@rest}>
      <.link
        :if={@navigate}
        navigate={@navigate}
        data-shell={@shell}
        class={[
          "focus-ring col-span-3 -mx-mid grid min-h-7 coarse:min-h-11 grid-cols-subgrid items-center rounded-lg px-mid",
          hover_class()
        ]}
      >
        {render_slot(@inner_block)}
      </.link>
      <div :if={!@navigate} class="col-span-3 grid min-h-7 grid-cols-subgrid items-center">
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  attr :sign, :atom,
    default: nil,
    values: [nil, :page, :window, :menu],
    doc: "what pressing it does: a page (›), a window or browser (↗), a menu here (⌄)"

  attr :detail, :string, default: nil, doc: "a short quiet word at the right: a port, a count"
  attr :sub, :string, default: nil, doc: "a quiet line under its name: whose it is"
  attr :mono, :boolean, default: false, doc: "the name is an address or a command"
  attr :popover, :string, default: nil, doc: "the id of the menu it opens, under it"
  attr :rest, :global, include: ~w(href target rel navigate)
  slot :icon, doc: "its kind, in the icons' column"
  slot :figure, doc: "in the detail's place, one that moves by itself (a time ticking)"
  slot :inner_block, required: true

  @doc """
  One thing in a list in the column: a background command, a sub-agent, a
  dev server. A line like every other row of a group (`panel_fact`), the
  thing's name in the body ink where a fact has its word, its kind as a
  small sign before it, a quiet word after it, and the sign of what a press
  does. The things of a group read as a list because they are rows of one
  height and one inset, nothing between them.
  """
  def panel_item(assigns) do
    ~H"""
    <button
      :if={@popover}
      type="button"
      popovertarget={@popover}
      aria-haspopup="menu"
      style={"anchor-name: --#{@popover}"}
      class={[item_class(), hover_class()]}
      {@rest}
    >
      <.item_inside
        icon={@icon}
        figure={@figure}
        detail={@detail}
        mono={@mono}
        sub={@sub}
        sign={:menu}
      >
        {render_slot(@inner_block)}
      </.item_inside>
    </button>
    <.link :if={!@popover} class={[item_class(), hover_class()]} {@rest}>
      <.item_inside
        icon={@icon}
        figure={@figure}
        detail={@detail}
        mono={@mono}
        sub={@sub}
        sign={@sign}
      >
        {render_slot(@inner_block)}
      </.item_inside>
    </.link>
    """
  end

  defp item_class,
    do:
      "focus-ring col-span-3 -mx-mid flex min-h-7 coarse:min-h-11 min-w-0 items-center gap-near rounded-md px-mid text-left"

  defp item_inside(assigns) do
    ~H"""
    <span
      :if={@icon != []}
      aria-hidden="true"
      class={["flex w-4 flex-none justify-center", quiet_class()]}
    >
      {render_slot(@icon)}
    </span>
    <span :if={!@sub} class={["min-w-0 flex-1 truncate", @mono && "literal"]}>{render_slot(
      @inner_block
    )}</span>
    <span :if={@sub} class="min-w-0 flex-1 py-minor">
      <span class={["block truncate", @mono && "literal"]}>{render_slot(@inner_block)}</span>
      <span class={["block truncate", quiet_class()]}>{@sub}</span>
    </span>
    <span :if={@detail} class={["flex-none tabular-nums", quiet_class()]}>{@detail}</span>
    {render_slot(@figure)}
    <span
      :if={@sign}
      aria-hidden="true"
      class={["flex w-3.5 flex-none justify-center", faint_class()]}
    >
      <span :if={@sign == :page}>›</span>
      <LoopyardWeb.UI.Display.line_icon
        :if={@sign == :window}
        name={:window}
        class="h-3.5 w-3.5"
        weight="2"
      />
      <LoopyardWeb.UI.Display.line_icon
        :if={@sign == :menu}
        name={:down}
        class="h-3.5 w-3.5"
        weight="2"
      />
    </span>
    """
  end

  attr :rest, :global,
    include: ~w(href target rel popovertarget popovertargetaction phx-hook data-text data-shell)

  slot :icon
  slot :inner_block, required: true

  @doc """
  One thing to do in a menu (open, copy): the same row as a choice
  (`menu_choice`), its sign where a choice has its tick. A link when it
  has an `href`, else a button.
  """
  def menu_item(assigns) do
    link? = assigns.rest[:href] != nil

    assigns =
      assign(assigns,
        tag: if(link?, do: "a", else: "button"),
        rest: if(link?, do: assigns.rest, else: Map.put(assigns.rest, :type, "button"))
      )

    ~H"""
    <.dynamic_tag
      tag_name={@tag}
      role="menuitem"
      class={[
        "focus-ring flex min-h-9 w-full items-center gap-minor rounded-md py-minor pl-minor pr-mid text-left text-body coarse:min-h-11",
        "[@media(hover:hover)]:hover:bg-black/5 active:bg-black/10 dark:[@media(hover:hover)]:hover:bg-white/10 dark:active:bg-white/15"
      ]}
      {@rest}
    >
      <span class={["flex w-5 flex-none justify-center", quiet_class()]} aria-hidden="true">
        {render_slot(@icon)}
      </span>
      <span class="min-w-0 flex-1 truncate">{render_slot(@inner_block)}</span>
    </.dynamic_tag>
    """
  end

  attr :id, :string,
    required: true,
    doc: "its opener says `popovertarget` with it, and is anchored as `--<id>`"

  attr :title, :string,
    default: nil,
    doc:
      "a head that names it, with a cross: for a page of settings, which a choice does not close"

  attr :start, :boolean,
    default: false,
    doc:
      "hangs from its opener's leading edge (an opener at the left of the page), else its trailing"

  attr :wide, :boolean,
    default: false,
    doc:
      "a picker to look through before choosing (a machine, a folder): a window in the middle of a wide screen, a sheet on a phone"

  attr :rest, :global
  slot :inner_block, required: true

  @doc """
  What a tap opens over the page, to change something where it is: every
  menu, and an agent's settings. The web's own popover (`popover`), so it is
  shut by Escape, by a tap outside it, or by its opener again, with no
  script; the page under it stays as it was. Where it is drawn is the
  stylesheet's (`.panel-popover` in app.css): hung from its opener on a
  screen with room, a sheet from the bottom edge on a phone's width. One
  with a `title` is a page of settings: wider, taller, and a centred card in
  the app's wide window, whose opener is the app's own toolbar.
  """
  def panel_popover(assigns) do
    ~H"""
    <div
      id={@id}
      popover
      class={["panel-popover", @start && "pop-start", @title && "pop-page", @wide && "pop-wide"]}
      style={"position-anchor: --#{@id}"}
      {@rest}
    >
      <div :if={@title} class="flex items-center gap-near pl-mid">
        <h2 class="min-w-0 flex-1 truncate text-body font-semibold">{@title}</h2>
        <LoopyardWeb.UI.icon_button
          label="Close"
          icon={:cross}
          popovertarget={@id}
          popovertargetaction="hide"
        />
      </div>
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :open, :boolean, default: nil
  attr :rest, :global
  slot :face, doc: "A compact preview when closed. The label still names the control."
  slot :inner_block, required: true

  @doc """
  A setting and its current value. The summary doubles as Back.
  A lazy list supplies `open` as it loads choices. For a local list the
  browser owns that attribute, even while the conversation updates.
  """
  def picker_field(assigns) do
    ~H"""
    <details
      id={@id}
      data-picker-field
      open={@open}
      phx-mounted={if is_nil(@open), do: Phoenix.LiveView.JS.ignore_attributes("open")}
    >
      <summary
        class={[
          "focus-ring flex min-h-11 cursor-pointer list-none items-center gap-near rounded-md px-mid py-minor [&::-webkit-details-marker]:hidden",
          hover_class()
        ]}
        {@rest}
      >
        <.line_icon name={:back} class="picker-back hidden h-3.5 w-3.5" weight="2" />
        <span class={["shrink-0", @face != [] && "picker-label"]}>{@label}</span>
        <span :if={@face == []} class={["picker-value ml-auto truncate", quiet_class()]}>
          {@value || "Choose"}
        </span>
        <span :if={@face != []} class="picker-value flex min-w-0 flex-1 items-center gap-near">
          {render_slot(@face)}
        </span>
        <.line_icon
          name={:back}
          class={["picker-value h-3.5 w-3.5 shrink-0 rotate-180", faint_class()]}
          weight="2"
        />
      </summary>
      {render_slot(@inner_block)}
    </details>
    """
  end

  attr :label, :string, default: nil, doc: "what the choices are of (a heading over them)"

  attr :keep_label, :boolean,
    default: false,
    doc: "show the heading even alone: it says something the opener does not (an address)"

  attr :class, :any, default: nil
  slot :inner_block, required: true

  @doc """
  A group of choices in a menu, under its heading (seen only when the menu
  has more than one group). Choices are rows of one weight with a hairline
  between them, as a system's menus are: what reads as a list of things to
  tap, not a page of text with one line in bold.
  """
  def menu_group(assigns) do
    ~H"""
    <div
      role="group"
      aria-label={@label}
      class={[
        "[&+&]:mt-minor [&+&]:border-t [&+&]:border-black/10 [&+&]:pt-minor dark:[&+&]:border-white/10",
        @class
      ]}
    >
      <%!-- A menu of one group needs no heading: the row that opened it
      already says what it is. Screen readers still hear it. --%>
      <p
        :if={@label}
        class={[
          "px-mid pb-minor pt-near text-meta font-medium",
          !@keep_label && "[[role=group]:only-child>&]:sr-only",
          quiet_class()
        ]}
      >
        {@label}
      </p>
      <div class="[&>*+*]:border-t [&>*+*]:border-black/5 dark:[&>*+*]:border-white/5">
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  attr :class, :any, default: nil
  slot :inner_block, required: true, doc: "what the column is about: its name"
  slot :sub, doc: "what it is doing, under the name"
  slot :mark, doc: "before the name: its state as the left column's rows show it"
  slot :action, doc: "at the right: a button for the column"

  @doc """
  The top of a column: a name, and under it, small, what it is doing, as
  the agents' column's badge has it. The same in every column, close to
  what it heads.
  """
  def column_head(assigns) do
    ~H"""
    <%!-- The left column's row, a size up: the name and its line set close
    as one block, the mark centred on both. --%>
    <div class={["flex items-center gap-near px-mid py-near", @class]}>
      <div :if={@mark != []} class="flex size-10 flex-none items-center justify-center">
        {render_slot(@mark)}
      </div>
      <div class="min-w-0 flex-1">
        <div class="truncate text-lead font-semibold leading-snug">{render_slot(@inner_block)}</div>
        <div :if={@sub != []} class="truncate text-meta leading-4">{render_slot(@sub)}</div>
      </div>
      {render_slot(@action)}
    </div>
    """
  end

  attr :id, :string, required: true
  attr :name, :string, required: true, doc: "the field's name in the form"
  attr :value, :string, required: true
  attr :event, :string, required: true, doc: "what the form sends, on Enter or on leaving it"
  attr :label, :string, required: true, doc: "what it is, for a reader"
  attr :class, :any, default: nil, doc: "its type: it looks like the text it stands for"
  slot :inner_block, doc: "hidden fields sent with it"

  @doc """
  Text changed where it stands: it reads as the text itself, and pressed
  it is a field with only the caret to say so: no box, no ring. Kept a moment after the
  typing stops, so nothing is lost to a press that does not take the keys
  (the app's toolbar Done); no button beside it.
  """
  def edit_in_place(assigns) do
    ~H"""
    <form id={@id} phx-submit={@event} phx-change={@event} class="min-w-0 flex-1">
      {render_slot(@inner_block)}
      <input
        id={@id <> "-field"}
        name={@name}
        value={@value}
        aria-label={@label}
        phx-debounce="500"
        autocomplete="off"
        spellcheck="false"
        required
        class={[
          "w-full min-w-0 cursor-text truncate border-0 bg-transparent p-0 text-inherit outline-none focus:outline-none focus:ring-0",
          @class
        ]}
      />
    </form>
    """
  end

  attr :on, :boolean, default: false, doc: "the choice in force: ticked"
  attr :sub, :string, default: nil, doc: "a line under it"
  attr :multiline, :boolean, default: false, doc: "align the tick with the first line"
  attr :disabled, :boolean, default: false
  attr :size, :string, default: "text-body"
  attr :rest, :global, include: ~w(popovertarget popovertargetaction)
  slot :icon, doc: "before the choice: what it is, drawn (an effort's bars)"
  slot :inner_block, required: true

  @doc """
  One choice in a menu: the choice in plain weight, a line under it if it
  has one, and a tick at the trailing edge for the one in force. Nothing is
  held open at the leading edge, so a menu's words line up with its
  heading and with the row that opened it. The row lights on hover where
  there is hover, and as it is pressed.
  """
  def menu_choice(assigns) do
    ~H"""
    <button
      type="button"
      role="menuitemradio"
      aria-checked={to_string(@on)}
      disabled={@disabled}
      class={[
        "focus-ring flex min-h-9 w-full items-center gap-mid rounded-md px-mid py-minor text-left coarse:min-h-11",
        !@disabled &&
          "[@media(hover:hover)]:hover:bg-black/5 active:bg-black/10 dark:[@media(hover:hover)]:hover:bg-white/10 dark:active:bg-white/15",
        @disabled && !@on && "opacity-60",
        @size
      ]}
      {@rest}
    >
      <span
        :if={@icon != []}
        class={["flex flex-none items-center", @multiline && "h-[1lh] self-start"]}
        aria-hidden="true"
      >
        {render_slot(@icon)}
      </span>
      <span class="min-w-0 flex-1">
        <span class="block truncate">{render_slot(@inner_block)}</span>
        <span :if={@sub} class={["block text-meta", quiet_class()]}>{@sub}</span>
      </span>
      <span
        class={[
          "flex w-4 flex-none justify-center text-brand-iris dark:text-brand-iris-bright",
          @multiline && "h-[1lh] items-center self-start"
        ]}
        aria-hidden="true"
      >
        <.line_icon :if={@on} name={:check} class="h-3.5 w-3.5" weight="3.3" />
      </span>
    </button>
    """
  end

  attr :rows, :list, required: true, doc: "as `LoopyardWeb.AgentAccountLive.choices/0` gives them"
  attr :current, :string, required: true, doc: "the id of the account in use"
  attr :moving, :string, default: nil, doc: "the id of the account a move is going to"
  attr :working, :boolean, required: true
  attr :popover, :string, default: nil, doc: "the popover it is in, closed by a choice"
  attr :label, :string, default: nil

  @doc """
  Every account as a choice in a menu: its name, and under it how it stands
  ("3% used", "Used up"). The current account is ticked. Choosing another
  starts a handoff that can interrupt an active turn. Until it completes,
  the destination shows "Moving…" and all choices are disabled.
  """
  def account_choices(assigns) do
    ~H"""
    <div role="menu" data-account-choices aria-label={@label}>
      <% groups = Enum.chunk_by(@rows, &Loopyard.Accounts.maker(&1.account)) %>
      <.menu_group
        :for={rows <- groups}
        label={if length(groups) > 1, do: Loopyard.Accounts.maker(hd(rows).account), else: @label}
      >
        <.menu_choice
          :for={row <- rows}
          on={row.account.id == @current}
          multiline
          disabled={@moving != nil or row.account.id == @current}
          phx-click="move"
          phx-value-to={row.account.id}
          phx-value-mode="drain"
          popovertarget={@popover}
          popovertargetaction={@popover && "hide"}
          data-account-choice={row.account.id}
        >
          <.account_use
            name={row.account.name}
            used={row.used}
            limits={row[:limits] || []}
            word={if @moving == row.account.id, do: "Moving…", else: row.word}
          />
        </.menu_choice>
      </.menu_group>
    </div>
    <p
      :if={@working and is_nil(@moving) and length(@rows) > 1}
      class={["px-mid pb-near pt-minor text-meta", quiet_class()]}
    >
      Switching accounts can interrupt this turn.
    </p>
    """
  end

  @doc """
  Readings over time as bar heights, 0 to 1: the span from the first
  reading to the last cut into `count` equal stretches, each as high as the
  highest reading in it, against `floor` or the highest reading if more,
  from zero. A stretch with no reading holds the last one. nil with fewer
  than two readings. `points` are `{at, value}`, oldest first.
  """
  def bars(points, floor, count \\ 48) do
    case points do
      [_, _ | _] ->
        {first, _} = hd(points)
        {last, _} = List.last(points)
        span = max(last - first, 1)
        top = points |> Enum.map(&elem(&1, 1)) |> Enum.max() |> max(floor)

        highest =
          points
          |> Enum.group_by(fn {at, _} -> min(trunc((at - first) / span * count), count - 1) end)
          |> Map.new(fn {i, readings} ->
            {i, readings |> Enum.map(&elem(&1, 1)) |> Enum.max()}
          end)

        # A stretch with no reading of its own holds the one before it: the
        # readings come when they come, and a gap is not a zero.
        {heights, _} =
          Enum.map_reduce(0..(count - 1), 0, fn i, held ->
            v = Map.get(highest, i, held)
            {Float.round(min(v / top, 1.0), 3), v}
          end)

        heights

      _ ->
        nil
    end
  end

  attr :on, :boolean, default: false
  attr :disabled, :boolean, default: false
  attr :sub, :string, default: nil, doc: "a word after it: a limit reached"
  attr :rest, :global, include: ~w(popovertarget popovertargetaction)
  slot :icon, doc: "its sign, in the icons' column"
  slot :inner_block, required: true

  @doc """
  One of a set chosen in place, in a group's list: the models, the
  efforts. The row is the left column's (`list_row_class`), filled while
  it is the one chosen, with a tick at its end.
  """
  def panel_choice(assigns) do
    ~H"""
    <button
      type="button"
      role="menuitemradio"
      aria-checked={to_string(@on)}
      disabled={@disabled}
      class={[list_row_class(@on, :line), "w-full gap-near", @disabled && !@on && "opacity-60"]}
      {@rest}
    >
      <span :if={@icon != []} aria-hidden="true" class="flex w-5 flex-none justify-center">
        {render_slot(@icon)}
      </span>
      <span class="min-w-0 flex-1 truncate">{render_slot(@inner_block)}</span>
      <span :if={@sub} class={["flex-none text-meta", quiet_class()]}>{@sub}</span>
      <span
        :if={@on}
        aria-hidden="true"
        class="flex size-4 flex-none items-center justify-center rounded-full bg-brand-iris text-white dark:bg-brand-iris-bright"
      >
        <LoopyardWeb.UI.Display.line_icon name={:check} class="size-2.5" weight="3.3" />
      </span>
    </button>
    """
  end

  defp grid, do: @grid
end
