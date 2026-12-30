defmodule LoopyardWeb.UI.Frame do
  @moduledoc """
  The frames a page is drawn in, and nothing else: the columns, the bar over
  the middle, the places' tabs, sheets.

  Loopyard is three columns: the agents on the left, the page in the middle,
  the details of what the page is about on the right. In the app the
  operating system owns them: each column is its own web view in a native
  split (`data-shell-pane`), and the bar over the middle is native
  (`data-shell-chrome`). In a browser the frame draws the same three columns
  itself, from a phone's width to a desktop's.

  So only this module knows about columns, bars, panes and sheets, and says
  what the app takes over (`data-shell-*`). What fills a frame (rows,
  tiles, figures) knows nothing of where it is drawn.
  """
  use Phoenix.Component

  import LoopyardWeb.UI, only: [icon_link: 1, icon_button_class: 0, flash_line: 1, glass_class: 0]
  import LoopyardWeb.UI.Display, only: [line_icon: 1, gear_icon: 1]
  import LoopyardWeb.UI.Look

  # --- page chrome ---

  attr :active, :atom, required: true
  attr :socket, :any, required: true
  attr :me, :any, default: nil, doc: "the person this page is for (`Loopyard.Person`)"
  attr :flash, :map, default: %{}
  attr :narrow, :boolean, default: false, doc: "a form: lines no longer than reading width"

  attr :centered, :boolean,
    default: false,
    doc: "a step of setting up: the form sits in the middle of a wide screen"

  attr :title, :string, default: nil, doc: "the page's heading"

  attr :back, :any, default: nil, doc: "the page this one is inside, for the ‹ above the title"
  attr :back_label, :string, default: nil, doc: "that page's name"

  attr :present, :string,
    default: nil,
    doc: "how the native app shows this page (`sheet` for every page of a flow it opens as one)"

  attr :home, :boolean, default: false, doc: "this page is where a phone starts from"

  attr :settings, :boolean,
    default: false,
    doc: "the gear in a phone's bar, as on the home page, on a page that has a way back"

  attr :list_first, :boolean,
    default: false,
    doc:
      "where a browser starts: on a phone the agents are the page and this page stands down, as the app's sidebar is its start"

  attr :panes, :boolean,
    default: false,
    doc: "the app draws the agents as a pane of its own (`Me`): no copy of them here"

  attr :tabs, :boolean,
    default: false,
    doc: "one of Home's own pages: the tabs lead it, and the tab in force is its title"

  attr :add, :string,
    default: nil,
    doc:
      "where a new one of what the page lists is made: a plus in a phone's bar and the app's toolbar"

  attr :add_label, :string, default: "New"

  slot :action, doc: "at the end of the title's line"
  slot :sub, doc: "under the title: what the thing is, in a line or two"
  slot :inner_block, required: true
  slot :side, doc: "beside the page on a wide screen, under it otherwise: what is added here"

  @doc """
  A page of places: the control plane. From a tablet's width up the column
  of agents is beside it, as beside an agent (`focus`), with the week's ring
  at its foot; on a wide screen there is an optional column on the right. A phone's home
  page leads to the places through its settings, and every other page has
  the way back to it across the top. The page's way back and its title are
  the frame's; what follows is the page's own.
  """
  def shell(assigns) do
    # A page inside one of Home's places (an account, a machine, a port, a
    # person) keeps that place's tabs over it, its place's tab in force: a
    # wide window's way up, as the phone's ‹ is. A sheet keeps none. A page
    # further in (a machine's memory) keeps them too, and names the page it
    # is part of over its title.
    depth =
      if !assigns.tabs and is_nil(assigns.present), do: depth(assigns.back), else: 0

    assigns = assign(assigns, within: depth > 0, deep: depth > 1)

    ~H"""
    <div class="flex h-page" data-shell-present={@present}>
      <%!-- The agents, and the week's ring at the foot, on these pages too
      (from a tablet's width up): without them Home seemed to be a dead end
      in the app, with no way back to an agent and no usage. A sheet has
      none. --%>
      <%!-- In a browser the start is the agents (`list_first`): on a phone
      the column is the whole page and Home is one step in, from its top. --%>
      <.agents_column
        :if={@present != "sheet"}
        socket={@socket}
        me={@me}
        active={@active}
        first={@list_first}
        panes={@panes}
      />
      <div class={["relative flex min-w-0 flex-1 flex-col", @list_first && "max-md:hidden"]}>
        <%!-- A phone's bar: Loopyard's name on the home page, with the way
        to the settings (the places are there); the way up everywhere else.
        The native app draws its own bar in its place, on every window,
        titled as the page is, with the plus and the gear as its buttons. --%>
        <.bar title={@title || "Loopyard"} class="md:hidden">
          <div class="flex min-h-14 items-center gap-minor px-major">
            <span :if={@home} class="inline-flex min-h-11 items-center gap-near">
              <Brand.mark class="h-6 w-6" />
              <span class="text-lead font-semibold">Loopyard</span>
            </span>
            <%!-- Up one: to the place the page is inside (an account to
            Accounts, a machine to Machines), else Home, which is `/home`:
            a browser starts on the agents at `/`. --%>
            <.back_link
              :if={!@home}
              to={(is_binary(@back) && @back) || "/home"}
              label={@back_label || if(is_binary(@back) and @back != "/", do: "Back", else: "Home")}
              shown
              mark={(!is_binary(@back) or @back == "/") and !@back_label}
            />
            <span class="ml-auto" />
            <.bar_add :if={@add} to={@add} label={@add_label} />
            <.link
              :if={@home or @settings}
              navigate="/settings"
              data-shell="push"
              title="Settings"
              aria-label="Settings"
              data-shell-item="settings"
              data-shell-icon="gear"
              data-shell-label="Settings"
              class={icon_button_class()}
            >
              <.gear_icon class="h-6 w-6" />
            </.link>
          </div>
        </.bar>
        <div class="pt-bar wide-pt-safe min-h-0 flex-1 overflow-y-auto overscroll-contain pb-bar xl:flex xl:overflow-hidden">
          <main class={[
            "min-w-0 px-mid pb-apart pt-major md:px-major xl:flex-1 xl:overflow-y-auto"
          ]}>
            <%!-- Over the page's own width: the places are in the same spot on
            every page, however narrow what follows is. --%>
            <%!-- What can be done sits in the tabs' line only on the places
            themselves, whose titles the tabs stand for; a page within one
            keeps its title, and its action beside it, once. --%>
            <.place_tabs :if={@tabs or @within} active={@active} me={@me}>
              <%= if @tabs do %>
                {render_slot(@action)}
                <%!-- The place's add, one way everywhere: the app's
                toolbar has it as its +, a phone's bar as its + (`bar_add`),
                and a wide browser here, at the end of the tabs, in words.
                `in-toolbar` hides this one in the app. Home's is a new
                agent, which the column beside it has at its foot. --%>
                <.link
                  :if={@add && @active != :agents}
                  id="place-add"
                  navigate={@add}
                  data-shell={add_shell(@add)}
                  class={[LoopyardWeb.UI.button_class(:primary), "in-toolbar"]}
                >
                  {@add_label}
                </.link>
              <% end %>
            </.place_tabs>
            <div class={[
              @narrow && !@centered &&
                if(@present == "sheet", do: "mx-auto max-w-lg", else: "max-w-2xl"),
              @centered && "mx-auto max-w-4xl md:pt-[8vh] xl:[zoom:1.15] min-[2000px]:[zoom:1.4]"
            ]}>
              <%!-- What is asking to be let in, on a phone's Home and
              places, where the column that says it is not beside the page:
              the column's own rows (`AskingLineLive`). --%>
              <div
                :if={@present != "sheet" and !@list_first and (@home or @tabs or @settings)}
                class="md:hidden"
              >
                {Phoenix.Component.live_render(@socket, LoopyardWeb.AskingLineLive,
                  id: "asking-line-live",
                  session: %{"me" => me_id(assigns), "active" => @active && to_string(@active)}
                )}
              </div>
              <.flash_line flash={@flash} />
              <%!-- No link back drawn in the page: it named one place, and was
              wrong whenever the reader had come from another. The browser's
              back and the app's own ‹ go where the reader really was. --%>
              <header
                :if={@title}
                class={[
                  "page-head mb-major px-mid",
                  @tabs && @sub == [] && "md:mb-0"
                ]}
              >
                <%!-- Up one, for a wide browser. A phone's bar and the app's have
                     their own ‹. --%>
                <.link
                  :if={@deep}
                  id="page-up"
                  navigate={@back}
                  class={[
                    "in-toolbar focus-ring hidden min-h-9 items-center gap-minor text-meta font-semibold md:inline-flex",
                    quiet_class(),
                    "hover:text-neutral-900 dark:hover:text-neutral-100"
                  ]}
                >
                  <.line_icon name={:back} class="-ml-minor size-4" weight="2.2" />{@back_label}
                </.link>
                <%!-- The title takes the room it needs; what can be done sits at the
                     end of its line, or on a line of its own when there is no room. --%>
                <div class="flex flex-wrap items-center gap-x-mid gap-y-near">
                  <h1
                    data-shell-heading
                    class={
                      [
                        # Every page's title is Home's size: one size for a
                        # page's name, so no page has a small one under the bar.
                        "min-w-0 grow basis-1/2 break-words font-semibold text-display tracking-tight",
                        @tabs && "md:hidden"
                      ]
                    }
                  >
                    {@title}
                  </h1>
                  <div
                    :if={@action != [] or (@add && @within)}
                    class={[
                      "flex shrink-0 gap-near whitespace-nowrap",
                      @tabs && "md:hidden"
                    ]}
                  >
                    {render_slot(@action)}
                    <%!-- In a box of its own, which hides it: a button's own
                    display would win. On a phone the + in the bar is it. --%>
                    <span :if={@add && @within} class="in-toolbar max-md:hidden">
                      <.link
                        id="page-add"
                        navigate={@add}
                        data-shell={add_shell(@add)}
                        class={LoopyardWeb.UI.button_class(:primary)}
                      >
                        {@add_label}
                      </.link>
                    </span>
                  </div>
                </div>
                {render_slot(@sub)}
              </header>
              <%!-- Its own box, so the first section under the title starts at
              the title's spacing rather than adding its own. --%>
              <div>{render_slot(@inner_block)}</div>
            </div>
          </main>
          <aside
            :if={@side != []}
            class="px-mid pb-apart xl:w-[var(--side-w)] xl:flex-none xl:overflow-y-auto xl:bg-brand-paper-shade xl:pt-major dark:xl:bg-brand-ink-raised"
          >
            {render_slot(@side)}
          </aside>
        </div>
        <.drawer_tab />
      </div>
    </div>
    """
  end

  attr :active, :atom, required: true
  attr :me, :any, default: nil
  slot :inner_block, doc: "at the end of the tabs' line: what the page can do"

  @doc """
  Home's tabs, from a tablet's width up: the agents at a glance, the fleet,
  the machines and the ports are one place seen four ways, so they are
  tabs across its top and the tab in force is the page's title. A phone
  has the settings for this. They are words to read at the page's own
  size, the one in force in a soft capsule, with no rule under them: small
  words over a hairline are what heads a list, and these read as that.

  A tab switches the place, it does not go anywhere: it takes the page's
  entry in the history (`replace`) rather than adding one, so back from a
  place is where the reader was before the places, however many tabs were
  looked at. The app switches in place for the same reason.
  """
  def place_tabs(assigns) do
    ~H"""
    <nav
      aria-label="Home"
      class="mb-major hidden min-h-11 flex-wrap items-center gap-x-mid gap-y-near px-minor md:flex lg:px-0"
    >
      <div class="flex flex-wrap items-center gap-minor">
        <.link
          :for={{key, label, to, _} <- places()}
          navigate={to}
          replace
          aria-current={to_string(@active) == key && "page"}
          class={[
            "focus-ring inline-flex min-h-9 items-center rounded-full px-near text-body font-medium lg:px-mid",
            if(to_string(@active) == key,
              do: inset_class(),
              else: [
                quiet_class(),
                hover_class(),
                "hover:text-neutral-900 dark:hover:text-neutral-100"
              ]
            )
          ]}
        >
          {label}
        </.link>
      </div>
      <span class="ml-auto flex items-center gap-mid pr-near lg:pr-mid">
        {render_slot(@inner_block)}
      </span>
    </nav>
    """
  end

  @doc """
  What the native app is told about getting around on a phone: one section,
  the agents. Its page (`/agents`, the column as a page) is the screen to
  the left of whatever is open, pulled in from the left edge or by the
  button the app's bar wears. One tab alone draws no bar.
  """
  def drawer_tab(assigns) do
    ~H"""
    <nav data-shell-tabs hidden>
      <a
        href="/agents"
        data-shell-tab="agents"
        data-shell-root="/"
        data-shell-section="Agents"
        data-shell-section-icon="sidebar.left"
        aria-current="page"
      >
        Agents
      </a>
    </nav>
    """
  end

  # Each destination shares its icon with the rest of the app.
  @places [
    {"agents", "Home", "/", :home},
    {"accounts", "Inference", "/inference", :usage},
    {"fleet", "Agents", "/activity", :agent},
    {"machines", "Machines", "/machines", :laptop},
    {"software", "Software", "/software", :package},
    {"ports", "Ports", "/ports", :plug},
    {"devices", "Devices", "/devices", :tablet},
    {"people", "People", "/people", :person}
  ]

  @doc "The places, in order: the rail lists them, and a phone's settings page all but the first."
  def places, do: @places

  # How far inside one of Home's places a page is, by the page it goes back
  # to: 1 for a machine, 2 for that machine's memory, 0 for neither.
  defp depth(back) when is_binary(back) do
    cond do
      Enum.any?(places(), fn {_key, _label, to, _} -> to == back end) ->
        1

      Enum.any?(
        ~w(/accounts/ /machines/ /ports/ /devices/ /people/),
        &String.starts_with?(back, &1)
      ) ->
        2

      true ->
        0
    end
  end

  defp depth(_back), do: 0

  # A new agent is asked for over what is open, and goes when it is made;
  # adding an account, a machine or a device is somewhere to go, pushed
  # like any other page.
  defp add_shell("/agents/new" <> _), do: "sheet"
  defp add_shell(_to), do: "push"

  attr :socket, :any, required: true
  attr :me, :any, default: nil
  attr :active, :atom, default: nil
  attr :current, :string, default: nil

  attr :panes, :boolean,
    default: false,
    doc: "the app draws this column as a pane of its own: its copy here stays empty"

  attr :first, :boolean, default: false, doc: "the page a browser starts on: a phone's whole page"

  attr :page, :boolean,
    default: false,
    doc:
      "the column is the whole page (`/agents`): the page the app shows as its sidebar, and a phone's drawer"

  @doc """
  The agents, the left column. From a tablet's width up it is beside every
  page; on a phone it is the drawer, a page of its own (`page`).
  `data-shell-sidebar` tells the native app it is a wide window's sidebar:
  a link to a row in it stays in place there instead of opening a new
  screen. `data-shell-pane`: the app's wide window shows the column's own
  page (`/agents`) in the platform's split, and this copy goes
  (`html.shell-panes`, app.css).
  """
  def agents_column(assigns) do
    ~H"""
    <%!-- The column's show and hide, for the native app: its toolbar draws
    the button and clicks this one (`data-shell-item="sidebar"`). --%>
    <button
      :if={!@page}
      type="button"
      hidden
      data-shell-item="sidebar"
      aria-label="Agents"
      phx-click={Phoenix.LiveView.JS.toggle_class("rail-folded", to: "html")}
    ></button>
    <aside
      data-shell-sidebar={!@page}
      data-shell-pane={!@page && "/agents"}
      data-list-first={@first}
      class={[
        "relative flex-none md:flex md:w-[var(--rail-w)]",
        column_class(),
        if(@first or @page, do: "flex w-full", else: "hidden")
      ]}
    >
      <%!-- As wide as the column whatever the column is, and the part that
      scrolls: the column slides shut around it (app.css). Where the app
      draws it as a pane the rail's own LiveView is not started a second
      time. --%>
      <div
        :if={!@panes}
        class={[
          "flex flex-none flex-col overflow-y-auto overscroll-contain safe-area-top md:w-[var(--rail-w)]",
          if(@first or @page, do: "w-full", else: "w-72")
        ]}
      >
        {Phoenix.Component.live_render(@socket, LoopyardWeb.RailLive,
          id: "rail",
          container: {:div, class: "flex min-h-[calc(100%_+_1px)] flex-none flex-col pb-end"},
          session: rail_session(assigns)
        )}
      </div>
      <.resize_edge :if={!@page and !@panes} column="rail" label="Width of the agents" />
    </aside>
    """
  end

  defp rail_session(%{page: true} = assigns),
    do: %{"active" => nil, "current" => nil, "me" => me_id(assigns), "switcher" => true}

  defp rail_session(assigns) do
    %{
      "active" => assigns.active && to_string(assigns.active),
      "current" => assigns.current,
      "me" => me_id(assigns),
      "home" => if(assigns.first, do: "/home", else: "/")
    }
  end

  # The rail is told who it is for by id: a name is only a name.
  defp me_id(%{me: %{id: id}}), do: id
  defp me_id(_assigns), do: nil

  attr :named, :string, required: true, doc: "the pane's name, for the window's title"
  slot :inner_block, required: true

  @doc """
  A column of the app's wide window as a page of its own (the page the
  main one names as its `side_pane`): what the column shows and nothing
  else. However narrow, it is no phone: its menus hang under what opened
  them (`data-pane-page`, app.css).
  """
  def pane(assigns) do
    ~H"""
    <meta name="shell:title" content={@named} />
    <div
      data-pane-page
      class="page-shade h-page overflow-y-auto overscroll-contain bg-brand-paper-shade safe-area-top dark:bg-brand-ink-raised"
    >
      {render_slot(@inner_block)}
    </div>
    """
  end

  attr :app, :boolean,
    required: true,
    doc: "drawn for the native app (`LoopyardWeb.Shell.app?/1`)"

  attr :back, :string, required: true, doc: "what the page is of: a browser's way back"
  attr :back_label, :string, default: "Back"
  attr :title, :string, required: true
  attr :named, :string, default: nil, doc: "the window's name where it differs from the title"
  attr :facts, :any, default: nil
  attr :flash, :map, default: %{}
  attr :follow, :boolean, default: true
  attr :column, :boolean, default: false, doc: "what is in it is the settings page"

  attr :fill, :boolean,
    default: false,
    doc: "what is in it takes the whole middle and scrolls itself (a terminal)"

  attr :wide, :boolean,
    default: false,
    doc: "a column that takes a wide window's room (three columns of settings)"

  slot :mark
  slot :status
  slot :action
  slot :inner_block, required: true
  slot :foot

  @doc """
  A page that stands by itself: an agent's settings, a turn, a command's
  output. The one frame for every such page, so each is the same thing in
  each place: in the app a window of its own on a Mac and a sheet on a
  phone or an iPad (its link says `data-shell="window"`; every page of it
  declares the flow, which is what a sheet needs and what makes a link out
  of it land where it was opened from), with no column beside it; in a
  browser a page with the way back to what it is of.

  It never navigates away when it is finished: `Hyperkit.Shell.close/2`.
  """
  def window(assigns) do
    ~H"""
    <.focus
      named={@named || @title}
      present={@app && "sheet"}
      back={!@app && @back}
      back_label={@back_label}
      title={@title}
      facts={@facts}
      flash={@flash}
      follow={@follow and !@fill}
      fill={@fill}
    >
      <:mark :if={@mark != []}>{render_slot(@mark)}</:mark>
      <:status :if={@status != []}>{render_slot(@status)}</:status>
      <:action :if={@action != []}>{render_slot(@action)}</:action>
      <%!-- A column of settings: narrow in the middle, and its menus hang
      under what opened them at any width (`data-pane-page`, app.css). --%>
      <div
        :if={@column}
        class={["mx-auto max-w-4xl pb-major", @wide && "xl:max-w-6xl"]}
        data-pane-page
        data-wide-page={@wide}
      >
        {render_slot(@inner_block)}
      </div>
      <%= if !@column do %>
        {render_slot(@inner_block)}
      <% end %>
      <:foot :if={@foot != []}>{render_slot(@foot)}</:foot>
    </.focus>
    """
  end

  attr :back, :string, default: nil, doc: "where the ‹ goes; none for a page with nowhere back"

  attr :named, :string,
    default: nil,
    doc: "the window's name in the app (and a browser tab's), where the page has one of its own"

  attr :back_label, :string, default: "Back"
  attr :title, :string, required: true
  attr :facts, :any, default: nil

  attr :add, :string,
    default: nil,
    doc: "where a new one is made: a plus at the end of the bar, and in the app's toolbar"

  attr :add_label, :string, default: "New"

  attr :title_link, :string, default: nil

  attr :wide_add, :string,
    default: nil,
    doc: "where a new one is made, from the toolbar of the app's wide window only"

  attr :flash, :map, default: %{}
  attr :follow, :boolean, default: true, doc: "keep to the newest as it arrives"

  attr :fill, :boolean,
    default: false,
    doc: "what is in it takes the whole middle, edge to edge, and scrolls itself (a terminal)"

  slot :status, doc: "beside the title"
  slot :destination, doc: "a compact choice opposite the title, even beside a details column"
  slot :action, doc: "at the end of the bar"
  slot :inner_block, required: true
  slot :foot, doc: "pinned to the bottom"

  attr :drop, :string,
    default: nil,
    doc: "an upload's ref: files dropped anywhere in the middle go to it"

  attr :socket, :any, default: nil, doc: "given, the rail is the left column"
  attr :me, :any, default: nil, doc: "the person this page is for (`Loopyard.Person`)"
  attr :current, :string, default: nil, doc: "the agent this page is about, for the rail"

  attr :panes, :boolean,
    default: false,
    doc: "the native app draws the columns as panes: their copies here stay empty"

  attr :present, :string,
    default: nil,
    doc:
      "how the native app shows the page (`data-shell-present`): a `sheet`'s way back closes it; a `push` page a sheet's flow lands on is pushed over the screen beneath"

  slot :side, doc: "a column on the right, on a wide screen: about what is in the middle"

  attr :side_pane, :string,
    default: nil,
    doc:
      "the right column as a page of its own: the app's wide window shows that page in its split instead (`data-shell-pane`)"

  attr :side_views, :list,
    default: [],
    doc:
      "what the right column can show, each `%{pane:, label:, icon:}`: the app's toolbar picks between them (`data-shell-item=\"inspector\"` with a pane each)"

  slot :detail,
    doc: "one thing from the middle, opened: laid over the whole page"

  slot :mark,
    doc: "before the title: the thing's state as a mark, as its row in the column has it"

  @doc """
  A page about one thing going on (an agent, a sub-agent): the bar and the
  foot stay put and only the middle scrolls, keeping to the newest.
  """
  def focus(assigns) do
    ~H"""
    <%!-- One, two or three columns by width. A phone has the middle only: its
    way to the left column is the ‹, its way to the right one is the page's
    own. Each column scrolls by itself; the window never does. --%>
    <meta :if={@named} name="shell:title" content={@named} />
    <div class="relative flex h-page" data-shell-present={@present}>
      <.agents_column :if={@socket} socket={@socket} me={@me} current={@current} panes={@panes} />
      <%!-- The whole column takes a dropped file; only the message box
      lights up while one is held over it (`[data-dropbox]` in app.css). --%>
      <div phx-drop-target={@drop} class="relative flex min-w-0 flex-1 flex-col">
        <%!-- Centre a title on its own. With a destination, give the title
        the leading edge and keep the choice at the other end. The app
        takes both from this same header for its native bar. --%>
        <.bar solid={@destination != []} class={(@side != [] and @destination == []) && "xl:hidden"}>
          <div class={[
            "min-h-14 items-center gap-near",
            if(@destination == [],
              do:
                "mx-auto grid max-w-3xl grid-cols-[minmax(2.75rem,1fr)_minmax(0,auto)_minmax(2.75rem,1fr)] px-mid md:px-major",
              else: "chat-column flex"
            )
          ]}>
            <div class={[
              "flex items-center justify-start",
              @destination != [] && @socket && "md:hidden"
            ]}>
              <.back_link
                :if={@back}
                to={@back}
                label={@back_label}
                present={@present}
                native
                class={@socket && "md:hidden"}
              />
              <%!-- With no way back the mark holds the same column, so the title stays put. --%>
              <span :if={!@back} class="inline-flex min-h-11 min-w-8 items-center justify-start">
                <Brand.mark class="h-6 w-6" />
              </span>
            </div>
            <%!-- Keep both lines of text on the smallest phones. The mark
            repeats the state written under the title. --%>
            <span
              :if={@destination != [] and @mark != []}
              data-shell-mark
              class="hidden flex-none min-[360px]:block"
            >
              {render_slot(@mark)}
            </span>
            <div class={[
              "min-w-0 py-minor",
              if(@destination == [], do: "text-center", else: "flex-1")
            ]}>
              <%!-- The state is short and always whole; a long name is what
              gets cut. --%>
              <p class={["flex items-center gap-near", @destination == [] && "justify-center"]}>
                <span
                  :if={@destination == [] and @mark != []}
                  data-shell-mark
                  class="mr-minor flex-none"
                >
                  {render_slot(@mark)}
                </span>
                <a
                  :if={@title_link}
                  href={@title_link}
                  data-shell-title
                  data-shell="window"
                  class="focus-ring min-w-0 truncate rounded-lg text-body font-semibold hover:underline"
                >{@title}</a>
                <span
                  :if={!@title_link}
                  data-shell-title
                  class="min-w-0 truncate text-body font-semibold"
                >{@title}</span>
                <span :if={@status != []} class="flex-none">{render_slot(@status)}</span>
              </p>
              <%!-- One line, cut short where it runs out: the bar keeps its height. --%>
              <p :if={@facts} data-shell-subtitle class={["truncate text-meta", quiet_class()]}>
                {@facts}
              </p>
            </div>
            <div class={[
              "flex items-center justify-end gap-minor",
              @destination != [] && "min-w-0 max-w-[50%]"
            ]}>
              {render_slot(@destination)}
              <.bar_add :if={@add} to={@add} label={@add_label} />
              <%!-- For the app's wide window alone (`data-shell-toolbar="only"`):
              the way home, the plus, and the right column's show and hide. --%>
              <a
                :if={@wide_add}
                hidden
                href="/"
                data-shell-item="home"
                data-shell-icon="house"
                data-shell-label="Home"
                data-shell-toolbar="only"
              ></a>
              <a
                :if={@wide_add}
                hidden
                href={@wide_add}
                data-shell={add_shell(@wide_add)}
                data-shell-item="add"
                data-shell-icon="plus"
                data-shell-label={@add_label}
                data-shell-toolbar="only"
              ></a>
              <button
                :if={@side != []}
                type="button"
                hidden
                data-shell-item="inspector"
                aria-label="Details"
                phx-click={Phoenix.LiveView.JS.toggle_class("side-flip", to: "html")}
              ></button>
              {render_slot(@action)}
            </div>
          </div>
        </.bar>
        <%!-- Only the conversation scrolls; the foot is under it, in the
        column, not in what scrolls: a message box growing a line makes the
        conversation a line shorter and moves nothing in it. The reading
        column ends in one gap (`pb-major`), the same as the one between turns,
        so whatever is last (an answer, the working line) stands as far
        from the box as from what came before it. --%>
        <div :if={@fill} class="pt-bar flex min-h-0 flex-1 flex-col">
          <.flash_line flash={@flash} />
          {render_slot(@inner_block)}
        </div>
        <div
          :if={!@fill}
          id="conversation"
          phx-hook={@follow && "Scroll"}
          phx-mounted={
            @follow && Phoenix.LiveView.JS.ignore_attributes(["data-away", "data-fresh", "style"])
          }
          class={[
            "pt-bar isolate flex min-h-0 flex-1 flex-col overflow-y-auto overscroll-contain",
            (@side != [] and @destination == []) && "xl:!pt-0"
          ]}
        >
          <div class="chat-column flex-1 pt-mid pb-major">
            <.flash_line flash={@flash} />
            {render_slot(@inner_block)}
          </div>
        </div>
        <%!-- With no box at the foot (a turn, a command, a sub-agent, opened
        to be watched), the way back to the latest stands over the end of the
        conversation itself, shown only while the reader is away from it. --%>
        <div
          :if={@follow and @foot == []}
          class="pointer-events-none relative z-10 h-0 flex-none"
        >
          <div class="to-latest">
            <.to_latest />
          </div>
        </div>
        <div :if={@foot != []} class="relative z-10 flex-none">
          <%!-- Shown only while the reader is away from the end (the Scroll
            hook marks the conversation `data-away`): back to the latest. --%>
          <div :if={@follow} class="absolute -top-14 left-1/2 -translate-x-1/2">
            <.to_latest />
          </div>
          {render_slot(@foot)}
        </div>
      </div>
      <%!-- Never pressed in the page: the app draws them in its toolbar
      and loads the one picked in its column. --%>
      <button
        :for={view <- @side_views}
        type="button"
        hidden
        data-shell-item="inspector"
        data-shell-pane={view.pane}
        data-shell-icon={view[:icon]}
        data-shell-label={view.label}
      ></button>
      <aside
        :if={@side != [] and @detail == []}
        data-side
        data-shell-inspector
        data-shell-pane={@side_pane}
        class="relative hidden w-[var(--side-w)] flex-none bg-brand-paper-shade xl:flex dark:bg-brand-ink-raised"
      >
        <%!-- As wide as the column whatever the column is, and the part that
        scrolls: the column slides shut around it (app.css). --%>
        <div
          :if={!(@panes and @side_pane)}
          class="flex w-[var(--side-w)] flex-none flex-col overflow-y-auto overscroll-contain safe-area-top"
        >
          {render_slot(@side)}
        </div>
        <.resize_edge :if={!(@panes and @side_pane)} column="side" label="Width of the details" />
      </aside>
      <.drawer_tab :if={@present != "sheet"} />
      <%!-- Laid over the whole page on every screen: a thing opened to look
      at takes all the room there is (a picture as large as the window), and
      closing it is back where you were. It was a narrow right column on a
      wide screen, where a picture had to be pinched to be seen. --%>
      <section
        :if={@detail != []}
        id="detail"
        class="absolute inset-0 z-40 flex flex-col overflow-y-auto overscroll-contain bg-brand-paper pb-bar safe-area-top dark:bg-brand-ink"
      >
        {render_slot(@detail)}
      </section>
    </div>
    """
  end

  @doc """
  The way back to the newest, for a conversation the reader has scrolled
  away from (the `Scroll` hook marks it `data-away`; app.css shows this only
  then). When something new came in below meanwhile (`data-fresh`) it says
  so: New, then the arrow. Ink: conspicuous, and meaning nothing more.
  """
  def to_latest(assigns) do
    ~H"""
    <button
      type="button"
      data-bottom
      aria-label="Go to the latest"
      title="Go to the latest"
      class={["pointer-events-auto hidden gap-minor", round_class(:ink)]}
    >
      <span data-fresh-label class="text-meta font-semibold">New</span>
      <.line_icon name={:arrow_down} class="h-5 w-5" weight="2.4" />
    </button>
    """
  end

  attr :id, :string, required: true

  attr :title, :string, required: true, doc: "what it is: the app's sheet is titled so too"
  attr :close, :string, required: true, doc: "what it was opened over, where closing it goes"
  attr :present, :string, default: "sheet", values: ["sheet", "popover"]

  attr :class, :any,
    default: "px-near pb-major",
    doc: "around what is under the head: rows keep the head's gutter"

  slot :inner_block, required: true

  @doc """
  Something opened over a page, to choose or add something and go back: a
  model, an account, files. In the app it is a sheet whose
  own bar names it and closes it, so its head here is a browser's alone
  (`data-shell-chrome`). `Hyperkit.Shell.close/2` closes it in either.
  """
  def sheet(assigns) do
    ~H"""
    <div
      id={@id}
      data-shell-present={@present}
      class="mx-auto max-w-md"
    >
      <.sheet_head title={@title} close={@close} />
      <div class={@class}>{render_slot(@inner_block)}</div>
    </div>
    """
  end

  attr :title, :string, required: true
  attr :close, :string, required: true, doc: "where the cross leads: what this was opened over"
  attr :patch, :boolean, default: false, doc: "the page it was opened over is this one"
  attr :id, :string, default: "close"
  attr :level, :string, default: "h1"

  attr :chrome, :string,
    default: "header",
    doc: "what the app takes it for: the page's header, or another part of the page (`detail`)"

  slot :inner_block, doc: "before the cross: what can be done with what is open"

  @doc """
  The top of something opened over a page: what it is, and a cross that
  goes back. As tall as a page's bar. The app draws its own in its place.
  """
  def sheet_head(assigns) do
    ~H"""
    <div
      data-shell-chrome={@chrome}
      data-shell-title={@chrome == "header" && @title}
      class="flex h-14 flex-none items-center pl-major pr-near"
    >
      <.dynamic_tag tag_name={@level} class="min-w-0 flex-1 truncate text-body font-semibold">
        {@title}
      </.dynamic_tag>
      {render_slot(@inner_block)}
      <.icon_link
        id={@id}
        to={if(!@patch, do: @close)}
        patch={if(@patch, do: @close)}
        label="Close"
        icon={:cross}
        data-shell="dismiss"
      />
    </div>
    """
  end

  # --- the parts every frame is made of ---

  attr :title, :string, default: nil, doc: "the page's title, for the app's own bar"
  attr :solid, :boolean, default: false, doc: "keep scrolling text out from behind the controls"
  attr :class, :any, default: nil
  slot :inner_block, required: true

  @doc """
  The bar over the middle column. It lies over what scrolls (`pt-bar` keeps
  the start of that clear of it), blurred by default. The native app draws its own bar
  in its place (`data-shell-chrome`), on every window.
  """
  def bar(assigns) do
    ~H"""
    <header
      data-shell-chrome="header"
      data-shell-title={@title}
      class={[
        "absolute inset-x-0 top-0 z-20 safe-area-top",
        if(@solid, do: "bg-brand-paper dark:bg-brand-ink", else: glass_class()),
        bar_shadow(),
        @class
      ]}
    >
      {render_slot(@inner_block)}
    </header>
    """
  end

  attr :to, :string, required: true
  attr :label, :string, required: true, doc: "where it goes"
  attr :shown, :boolean, default: false, doc: "the label is written beside the arrow"
  attr :mark, :boolean, default: false, doc: "Loopyard's mark beside the arrow: the way is home"

  attr :native, :boolean,
    default: false,
    doc: "the app's bar takes it as its own back button (`data-shell-item`)"

  attr :present, :string, default: nil, doc: "a `sheet`'s way back closes it"
  attr :class, :any, default: nil

  @doc "The way back, at the start of a bar: the same arrow on every page."
  def back_link(assigns) do
    ~H"""
    <.link
      navigate={@to}
      data-shell-item={@native && "back"}
      data-shell-label={@native && @label}
      data-shell={@present == "sheet" && "dismiss"}
      aria-label={!@shown && @label}
      title={!@shown && @label}
      class={[
        "focus-ring tap-target inline-flex min-h-11 min-w-8 items-center justify-start gap-near",
        @shown && "min-w-0",
        @class
      ]}
    >
      <.line_icon name={:back} class="-ml-minor h-6 w-6 flex-none" />
      <Brand.mark :if={@mark} class="h-6 w-6 flex-none" />
      <span :if={@shown} class="truncate text-body font-semibold">{@label}</span>
    </.link>
    """
  end

  attr :to, :string, required: true
  attr :label, :string, required: true

  @doc "A plus at the end of a bar: where a new one of what the page lists is made."
  def bar_add(assigns) do
    ~H"""
    <.icon_link
      to={@to}
      label={@label}
      icon={:plus}
      data-shell={add_shell(@to)}
      data-shell-item="add"
      data-shell-icon="plus"
      data-shell-label={@label}
    />
    """
  end

  attr :to, :string, required: true
  attr :label, :string, required: true

  @doc """
  A plus in the app's toolbar over a column that is a page of its own (the
  sidebar): declared as a page's header is, nothing of it drawn here, and
  pressed for the person by the app (Hyperkit's pane items). A browser, and
  an app too old to draw it, see nothing, and keep the column's own button.
  """
  def pane_add(assigns) do
    ~H"""
    <header hidden data-shell-chrome="header">
      <a
        hidden
        href={@to}
        data-shell={add_shell(@to)}
        data-shell-item="add"
        data-shell-icon="plus"
        data-shell-label={@label}
      ></a>
    </header>
    """
  end

  attr :column, :string, required: true, doc: "`rail` (its right edge) or `side` (its left)"
  attr :label, :string, required: true

  # A column's inner edge, dragged to make it wider or narrower, in a
  # browser (the app's split has its own). Unseen until pointed at; arrow
  # keys move it too, and a double click puts it back. app.js keeps the
  # width per browser, and `Layouts.columns_style/1` draws it from there.
  defp resize_edge(assigns) do
    ~H"""
    <div
      data-resize={@column}
      role="separator"
      aria-orientation="vertical"
      aria-label={@label}
      tabindex="0"
      title="Drag to resize. Double-click to reset."
      class={[
        "absolute inset-y-0 z-30 hidden w-1.5 cursor-col-resize md:block",
        if(@column == "rail", do: "right-0", else: "left-0")
      ]}
    >
    </div>
    """
  end

  @doc "The shade of a column beside the middle: the agents' and the details'."
  def column_class, do: "bg-brand-paper-shade dark:bg-brand-ink-raised"

  # A bar across the top casts a soft shadow on what passes under it, so it
  # reads as lying over the page. One owner, for every top bar.
  defp bar_shadow, do: "shadow-md shadow-black/5 dark:shadow-black/40"
end
