defmodule LoopyardWeb.UI do
  @moduledoc """
  The frame every page is drawn in, and the controls on it. With the tones
  (`UI.Look`), the ways of showing things (`UI.Display`) and the wording
  (`UI.Words`), and the left column's parts (`UI.Rail`), it is everything a
  page is composed of; `html_helpers` in `LoopyardWeb` imports all five.

  Type uses only the five sizes of the scale (`text-meta`, `text-body`,
  `text-lead`, `text-title`, `text-hero`); anything tappable is at least 44px
  tall (`min-h-11`); see .claude/skills/ui-build.
  """
  use Phoenix.Component

  import LoopyardWeb.UI.Display, only: [line_icon: 1, gear_icon: 1]
  import LoopyardWeb.UI.Look

  # --- page chrome ---

  attr :active, :atom, required: true
  attr :socket, :any, required: true
  attr :me, :any, default: nil, doc: "the name this browser goes by"
  attr :flash, :map, default: %{}
  attr :narrow, :boolean, default: false, doc: "a form: lines no longer than reading width"

  attr :centered, :boolean,
    default: false,
    doc: "a step of setting up: the form sits in the middle of a wide screen"

  attr :title, :string, default: nil, doc: "the page's heading"

  attr :hero, :boolean,
    default: false,
    doc: "the title is the name of the one thing the page is about"

  attr :display, :boolean,
    default: false,
    doc: "the title is the page's identity, at the largest size: Home, named for this Loopyard"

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
    # wide window's way up, as the phone's ‹ is. A sheet keeps none.
    assigns =
      assign(assigns,
        within:
          !assigns.tabs and is_nil(assigns.present) and is_binary(assigns.back) and
            Enum.any?(places(), fn {_key, _label, to, _} -> to == assigns.back end)
      )

    ~H"""
    <div class="flex h-page" data-shell-present={@present}>
      <%!-- The agents, and the week's ring at the foot, on these pages too
      (from a tablet's width up): without them Home seemed to be a dead end
      in the app, with no way back to an agent and no usage. A sheet has
      none. --%>
      <%!-- In a browser the start is the agents (`list_first`): on a phone
      the column is the whole page and Home is one step in, from its top. --%>
      <.rail
        :if={@present != "sheet"}
        socket={@socket}
        me={@me}
        active={@active}
        first={@list_first}
      />
      <div class={["relative flex min-w-0 flex-1 flex-col", @list_first && "max-md:hidden"]}>
        <%!-- A phone's bar: Loopyard's name on the home page, with the way
        to the settings (the places are there); the way home everywhere
        else. It starts on the titles' edge. It lies over the page, which
        scrolls under it (`pt-bar` keeps the page's start clear). --%>
        <%!-- The native app draws its own bar in its place
        (`data-shell-chrome`), titled as the page is, with the plus as its
        button (`data-shell-item`; `data-shell-toolbar` puts it in a wide
        window's toolbar too). --%>
        <header
          data-shell-chrome="header"
          data-shell-title={@title || "Loopyard"}
          data-shell-title-drawn
          class={[
            "absolute inset-x-0 top-0 z-20 safe-area-top md:hidden",
            glass_class(),
            bar_shadow()
          ]}
        >
          <div class="flex min-h-14 items-center gap-1 px-6">
            <span :if={@home} class="inline-flex min-h-11 items-center gap-2">
              <Brand.mark class="h-6 w-6" />
              <span class="text-lead font-semibold">Loopyard</span>
            </span>
            <%!-- Up one: to the place the page is inside (an account to
            Accounts, a machine to Machines), else Home, which is `/home`:
            a browser starts on the agents at `/`. (The app draws its own
            bar in this one's place.) --%>
            <.link
              :if={!@home}
              navigate={(is_binary(@back) && @back) || "/home"}
              class="focus-ring tap-target inline-flex min-h-11 min-w-0 items-center gap-2"
            >
              <span class={["text-lead", quiet_class()]} aria-hidden="true">‹</span>
              <Brand.mark
                :if={(!is_binary(@back) or @back == "/") and !@back_label}
                class="h-6 w-6"
              />
              <span class="truncate text-body font-semibold">
                {@back_label || if(is_binary(@back) and @back != "/", do: "Back", else: "Home")}
              </span>
            </.link>
            <span class="ml-auto" />
            <.icon_link
              :if={@add}
              to={@add}
              label={@add_label}
              icon={:plus}
              data-shell={add_shell(@add)}
              data-shell-item="add"
              data-shell-icon="plus"
              data-shell-label={@add_label}
              data-shell-toolbar
            />
            <.link
              :if={@home or @settings}
              navigate="/settings"
              title="Settings"
              aria-label="Settings"
              class={[
                "focus-ring inline-flex h-11 w-11 flex-none items-center justify-center rounded-lg",
                hover_class()
              ]}
            >
              <.gear_icon class="h-6 w-6" />
            </.link>
          </div>
        </header>
        <div class="pt-bar wide-pt-safe min-h-0 flex-1 overflow-y-auto overscroll-contain pb-bar xl:flex xl:overflow-hidden">
          <main class={[
            "min-w-0 px-3 pb-10 pt-6 md:px-6 xl:flex-1 xl:overflow-y-auto"
          ]}>
            <div class={[
              @narrow && !@centered && "max-w-2xl",
              @centered && "mx-auto max-w-4xl md:pt-[8vh] xl:[zoom:1.15] min-[2000px]:[zoom:1.4]"
            ]}>
              <.flash_line flash={@flash} />
              <%!-- No link back drawn in the page: it named one place, and was
              wrong whenever the reader had come from another. The browser's
              back and the app's own ‹ go where the reader really was. --%>
              <%!-- The page's own title, in the app's wide window too: the
              page draws it (`data-shell-title-drawn`), the toolbar does not. --%>
              <.place_tabs :if={@tabs or @within} active={@active} me={@me}>
                {render_slot(@action)}
              </.place_tabs>
              <header
                :if={@title}
                class={[
                  "page-head mb-6 px-3",
                  @tabs && @sub == [] && "md:mb-0"
                ]}
              >
                <%!-- The title takes the room it needs; what can be done sits at the
                     end of its line, or on a line of its own when there is no room. --%>
                <div class="flex flex-wrap items-center gap-x-3 gap-y-2">
                  <h1
                    data-shell-heading
                    class={[
                      "min-w-0 grow basis-1/2 break-words font-semibold",
                      cond do
                        @display -> "text-display tracking-tight"
                        @hero -> "text-hero"
                        true -> "text-title"
                      end,
                      @tabs && "md:hidden"
                    ]}
                  >
                    {@title}
                  </h1>
                  <div
                    :if={@action != []}
                    class={[
                      "flex shrink-0 gap-2 whitespace-nowrap",
                      @tabs && "md:hidden"
                    ]}
                  >
                    {render_slot(@action)}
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
            class="px-3 pb-16 xl:w-96 xl:flex-none xl:overflow-y-auto xl:bg-brand-paper-shade xl:pt-6 dark:xl:bg-brand-ink-raised"
          >
            {render_slot(@side)}
          </aside>
        </div>
        <.drawer_tab />
      </div>
    </div>
    """
  end

  attr :me, :any, default: nil

  @doc """
  You, as your initial. Over the page, not in place of it: the native app
  shows it as a sheet (in the drawer a plain link would load inside the
  drawer; a popover hung off a Mac's toolbar title, far from this).
  """
  def you(assigns) do
    ~H"""
    <a
      :if={@me}
      href="/people/me"
      title={"You are " <> @me <> ". Your devices and name"}
      class={[face_class(), "focus-ring tap-target", tone_class(:live)]}
    >
      <span aria-hidden="true">{String.first(@me)}</span>
      <span class="sr-only">You are {@me}. Your devices and name</span>
    </a>
    """
  end

  # A person as a round tile with their initial.
  defp face_class do
    [
      "inline-flex h-7 w-7 flex-none items-center justify-center rounded-full text-meta font-semibold uppercase ring-2 ring-brand-paper-shade dark:ring-brand-ink-raised",
      inset_class()
    ]
  end

  attr :active, :atom, required: true
  attr :me, :any, default: nil
  slot :inner_block, doc: "at the end of the tabs' line: what the page can do"

  @doc """
  Home's tabs, from a tablet's width up: the agents at a glance, the fleet,
  the machines and the ports are one place seen four ways, so they are
  tabs across its top and the tab in force is the page's title. A phone
  has the settings for this. Drawn as `segmented` is.
  """
  def place_tabs(assigns) do
    ~H"""
    <nav
      aria-label="Home"
      class="mx-3 mb-6 hidden h-12 items-end gap-5 border-b border-black/10 md:flex dark:border-white/10"
    >
      <.link
        :for={{key, label, to, _} <- places()}
        navigate={to}
        aria-current={to_string(@active) == key && "page"}
        class={[
          "focus-ring -mb-px inline-flex min-h-9 items-center border-b-2 text-meta font-semibold",
          if(to_string(@active) == key,
            do: "border-neutral-900 dark:border-neutral-100",
            else: [
              "border-transparent",
              quiet_class(),
              "hover:text-neutral-900 dark:hover:text-neutral-100"
            ]
          )
        ]}
      >
        {label}
      </.link>
      <%!-- The line is one height with or without something at its end, so
      the tabs stand still from one page to the next. --%>
      <span class="ml-auto flex items-center gap-3 self-center">
        {render_slot(@inner_block)}
        <.you me={@me} />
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

  # Each place: its key, its name, where it is, and its drawing (20 by 20).
  @places [
    {"agents", "Home", "/",
     "M3 4.5A1.5 1.5 0 0 1 4.5 3h3A1.5 1.5 0 0 1 9 4.5v3A1.5 1.5 0 0 1 7.5 9h-3A1.5 1.5 0 0 1 3 7.5v-3Zm8 0A1.5 1.5 0 0 1 12.5 3h3A1.5 1.5 0 0 1 17 4.5v3A1.5 1.5 0 0 1 15.5 9h-3A1.5 1.5 0 0 1 11 7.5v-3Zm-8 8A1.5 1.5 0 0 1 4.5 11h3A1.5 1.5 0 0 1 9 12.5v3A1.5 1.5 0 0 1 7.5 17h-3A1.5 1.5 0 0 1 3 15.5v-3Zm8 0a1.5 1.5 0 0 1 1.5-1.5h3a1.5 1.5 0 0 1 1.5 1.5v3a1.5 1.5 0 0 1-1.5 1.5h-3a1.5 1.5 0 0 1-1.5-1.5v-3Z"},
    {"fleet", "Inference", "/inference",
     "M3 11a1 1 0 0 1 1-1h2a1 1 0 0 1 1 1v5a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1v-5Zm5.5-4a1 1 0 0 1 1-1h1a1 1 0 0 1 1 1v9a1 1 0 0 1-1 1h-1a1 1 0 0 1-1-1V7ZM14 4a1 1 0 0 0-1 1v11a1 1 0 0 0 1 1h2a1 1 0 0 0 1-1V5a1 1 0 0 0-1-1h-2Z"},
    {"accounts", "Accounts", "/accounts",
     "M10 10a3.5 3.5 0 1 0 0-7 3.5 3.5 0 0 0 0 7Zm-6.5 6.2c0-2.9 2.9-4.7 6.5-4.7s6.5 1.8 6.5 4.7c0 .4-.4.8-.8.8H4.3c-.4 0-.8-.4-.8-.8Z"},
    {"machines", "Machines", "/machines",
     "M3.5 4A1.5 1.5 0 0 0 2 5.5v7A1.5 1.5 0 0 0 3.5 14H8v1.5H6.5a.75.75 0 0 0 0 1.5h7a.75.75 0 0 0 0-1.5H12V14h4.5a1.5 1.5 0 0 0 1.5-1.5v-7A1.5 1.5 0 0 0 16.5 4h-13Z"},
    {"ports", "Ports", "/ports",
     "M8.5 2.75a.75.75 0 0 0-1.5 0V5h-.5A1.5 1.5 0 0 0 5 6.5V9a5 5 0 0 0 4.25 4.94v3.31a.75.75 0 0 0 1.5 0v-3.31A5 5 0 0 0 15 9V6.5A1.5 1.5 0 0 0 13.5 5H13V2.75a.75.75 0 0 0-1.5 0V5h-3V2.75Z"},
    {"devices", "Devices", "/devices",
     "M6.5 2h7A1.5 1.5 0 0 1 15 3.5v13a1.5 1.5 0 0 1-1.5 1.5h-7A1.5 1.5 0 0 1 5 16.5v-13A1.5 1.5 0 0 1 6.5 2Zm.5 2v11h6V4H7Z"},
    {"people", "People", "/people",
     "M7 8a3 3 0 1 0 0-6 3 3 0 0 0 0 6Zm7.5 1a2.5 2.5 0 1 0 0-5 2.5 2.5 0 0 0 0 5ZM1.6 16.5c0-3 2.4-5 5.4-5s5.4 2 5.4 5c0 .3-.2.5-.5.5H2.1a.5.5 0 0 1-.5-.5Zm12.3.5h4a.5.5 0 0 0 .5-.5c0-2.3-1.7-4-3.9-4-.8 0-1.5.2-2.1.6.9 1 1.5 2.3 1.5 3.9Z"}
  ]

  @doc "The places, in order: the rail lists them, and a phone's settings page all but the first."
  def places, do: @places

  # A new agent is asked for over what is open, and goes when it is made;
  # adding an account, a machine or a device is somewhere to go, pushed
  # like any other page.
  defp add_shell("/agents/new" <> _), do: "sheet"
  defp add_shell(_to), do: "push"

  attr :socket, :any, required: true
  attr :me, :any, default: nil
  attr :active, :atom, default: nil
  attr :current, :string, default: nil
  attr :panes, :boolean, default: false
  attr :first, :boolean, default: false, doc: "the page a browser starts on: a phone's whole page"

  # The left column, from a tablet's width up. `data-shell-sidebar` tells
  # the native app it is a wide window's sidebar: a link to a row in it
  # stays in place there instead of opening a new screen.
  defp rail(assigns) do
    ~H"""
    <%!-- The column's show and hide, for the native app: its toolbar draws
    the button and clicks this one (`data-shell-item="sidebar"`). --%>
    <button
      type="button"
      hidden
      data-shell-item="sidebar"
      aria-label="Agents"
      phx-click={Phoenix.LiveView.JS.toggle_class("rail-folded", to: "html")}
    ></button>
    <%!-- `data-shell-pane`: the column is also a page of its own, the
    agents (`/agents`). The app's wide window shows that page in the
    platform's split, which a person can resize and fold, and this copy
    goes (`html.shell-panes`, app.css). --%>
    <aside
      data-shell-sidebar
      data-shell-pane="/agents"
      data-list-first={@first}
      class={[
        "flex-none bg-brand-paper-shade md:flex md:w-72 dark:bg-brand-ink-raised",
        if(@first, do: "flex w-full", else: "hidden")
      ]}
    >
      <%!-- As wide as the column whatever the column is, and the part that
      scrolls: the column slides shut around it (app.css). --%>
      <%!-- Where the app draws it as a pane, the column only names its
      page: the rail's own LiveView is not started a second time. --%>
      <div
        :if={!@panes}
        class={[
          "flex flex-none flex-col overflow-y-auto overscroll-contain safe-area-top md:w-72",
          if(@first, do: "w-full", else: "w-72")
        ]}
      >
        {Phoenix.Component.live_render(@socket, LoopyardWeb.RailLive,
          id: "rail",
          container: {:div, class: "flex min-h-[calc(100%_+_1px)] flex-none flex-col pb-end"},
          session: %{
            "active" => @active && to_string(@active),
            "current" => @current,
            "me" => @me,
            "home" => if(@first, do: "/home", else: "/")
          }
        )}
      </div>
    </aside>
    """
  end

  attr :back, :string, default: nil, doc: "where the ‹ goes; none for a page with nowhere back"
  attr :back_label, :string, default: "Back"
  attr :title, :string, required: true
  attr :facts, :any, default: nil

  attr :add, :string,
    default: nil,
    doc: "where a new one is made: a plus at the end of the bar, and in the app's toolbar"

  attr :add_label, :string, default: "New"

  attr :wide_add, :string,
    default: nil,
    doc: "where a new one is made, from the toolbar of the app's wide window only"

  attr :flash, :map, default: %{}
  attr :follow, :boolean, default: true, doc: "keep to the newest as it arrives"
  slot :status, doc: "beside the title"
  slot :action, doc: "at the end of the bar"
  slot :cover, doc: "takes the conversation's place, and the foot's, until it is closed"
  slot :inner_block, required: true
  slot :foot, doc: "pinned to the bottom"

  attr :drop, :string,
    default: nil,
    doc: "an upload's ref: files dropped anywhere in the middle go to it"

  attr :socket, :any, default: nil, doc: "given, the rail is the left column"
  attr :me, :any, default: nil, doc: "the name this browser goes by"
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
    <div class="relative flex h-page" data-shell-present={@present}>
      <.rail :if={@socket} socket={@socket} me={@me} current={@current} panes={@panes} />
      <%!-- The whole column takes a dropped file; only the message box
      lights up while one is held over it (`[data-dropbox]` in app.css). --%>
      <div phx-drop-target={@drop} class="relative flex min-w-0 flex-1 flex-col">
        <%!-- Beside a right column the bar would say again what that column
        says (the name, the state, what is running), so it stands down and the
        middle is the conversation alone. --%>
        <%!-- It lies over the conversation, which scrolls under it. `pt-bar`
        keeps the start of what scrolls clear of it. --%>
        <%!-- `bar-band`: where the app's toolbar lies over the page (a Mac's
        window) the bar's words go and its glass stays, behind the toolbar. --%>
        <header class={[
          "bar-band absolute inset-x-0 top-0 z-20 safe-area-top",
          glass_class(),
          bar_shadow(),
          @side != [] && "xl:hidden"
        ]}>
          <%!-- The bar keeps the conversation's own edges: the ‹ starts on its
          left one and what is at the end of the bar stops on its right one,
          each reaching past its mark for a fingertip (`tap-target`). --%>
          <%!-- Three columns: the way back, the title, what is at the end.
          The outer two are as wide as each other, so the title sits in the
          middle of the bar whatever is beside it; all three share one middle
          line. --%>
          <%!-- The native app draws its own bar in this row's place
          (`data-shell-chrome`), with the back and what is at the end as its
          buttons (`data-shell-item`) and the title and facts as its words
          (`data-shell-title`, `data-shell-subtitle`). --%>
          <div
            data-shell-chrome="header"
            data-shell-title-drawn
            class="mx-auto grid min-h-14 max-w-3xl grid-cols-[minmax(2.75rem,1fr)_minmax(0,auto)_minmax(2.75rem,1fr)] items-center gap-2 px-4 md:px-6"
          >
            <div class="flex items-center justify-start">
              <.link
                :if={@back}
                navigate={@back}
                data-shell-item="back"
                data-shell-label={@back_label}
                data-shell={@present == "sheet" && "dismiss"}
                class={[
                  "focus-ring tap-target min-h-11 min-w-8 items-center justify-start",
                  if(@socket, do: "inline-flex md:hidden", else: "inline-flex")
                ]}
                aria-label={@back_label}
                title={@back_label}
              >
                <%!-- The same size and line as the gear at the other end. --%>
                <.line_icon name={:back} class="-ml-1.5 h-6 w-6" />
              </.link>
              <%!-- With no way back the mark holds the same column, so the title stays put. --%>
              <span :if={!@back} class="inline-flex min-h-11 min-w-8 items-center justify-start">
                <Brand.mark class="h-6 w-6" />
              </span>
            </div>
            <div class="min-w-0 py-1 text-center">
              <%!-- The state is short and always whole; a long name is what
              gets cut. --%>
              <p class="flex items-center justify-center gap-2">
                <span :if={@mark != []} data-shell-mark class="mr-1 flex-none">
                  {render_slot(@mark)}
                </span>
                <span data-shell-title class="min-w-0 truncate text-body font-semibold">{@title}</span>
                <span :if={@status != []} class="flex-none">{render_slot(@status)}</span>
              </p>
              <%!-- One line, cut short where it runs out: the bar keeps its height. --%>
              <p :if={@facts} data-shell-subtitle class={["truncate text-meta", quiet_class()]}>
                {@facts}
              </p>
            </div>
            <div class="flex items-center justify-end gap-1">
              <.icon_link
                :if={@add}
                to={@add}
                label={@add_label}
                icon={:plus}
                data-shell={add_shell(@add)}
                data-shell-item="add"
                data-shell-icon="plus"
                data-shell-label={@add_label}
                data-shell-toolbar
              />
              <%!-- For the app's wide window alone, whose toolbar has the
              plus at its end (`only`: a phone's bar leaves it out) and the
              right column's show and hide after it (`inspector`). --%>
              <%!-- The way home from the work, in the app's wide window: a
              house in its toolbar. Home has no column of agents, so this
              and the toolbar's way back are how the two are moved between. --%>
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
        </header>
        <%!-- The app's wide window (a Mac's): the title and its line, drawn by
        the page in the strip its toolbar lies over, at the start of this
        column. The page says it draws them (`data-shell-title-drawn`) and the
        toolbar draws none: laid out with the page, a title is where the
        column is, with nothing to measure or to move. Not shown anywhere
        else (`.drawn-title`, app.css). --%>
        <div class="drawn-title" aria-hidden="true">
          <span :if={@mark != []} class="flex-none">{render_slot(@mark)}</span>
          <span class="min-w-0">
            <span class="block truncate text-body font-semibold leading-5">{@title}</span>
            <span :if={@facts} class={["block truncate text-meta leading-4", quiet_class()]}>
              {@facts}
            </span>
          </span>
        </div>
        <%!-- What covers the conversation is the whole screen under the bar,
        scrolling by itself. The conversation and the message box stay in the
        page, unseen, so what was typed and where it was scrolled to are
        there when the cover goes. --%>
        <div
          :if={@cover != []}
          id="cover"
          class={[
            "pt-bar min-h-0 flex-1 overflow-y-auto overscroll-contain bg-brand-paper-shade pb-safe dark:bg-brand-ink-raised",
            @side != [] && "xl:!pt-0"
          ]}
        >
          {render_slot(@cover)}
        </div>
        <%!-- Only the conversation scrolls; the foot is under it, in the
        column, not in what scrolls: a message box growing a line makes the
        conversation a line shorter and moves nothing in it. The reading
        column ends in one gap (`pb-6`), the same as the one between turns,
        so whatever is last (an answer, the working line) stands as far
        from the box as from what came before it. --%>
        <div
          id="conversation"
          phx-hook={@follow && "Scroll"}
          phx-mounted={@follow && Phoenix.LiveView.JS.ignore_attributes(["data-away", "data-fresh"])}
          class={[
            "pt-bar isolate min-h-0 flex-1 flex-col overflow-y-auto overscroll-contain",
            @side != [] && "xl:!pt-0",
            if(@cover == [], do: "flex", else: "hidden")
          ]}
        >
          <div class="mx-auto w-full max-w-3xl flex-1 px-4 pt-4 pb-6 md:px-6">
            <.flash_line flash={@flash} />
            {render_slot(@inner_block)}
          </div>
        </div>
        <div :if={@foot != []} class={["relative z-10 flex-none", @cover != [] && "hidden"]}>
          <%!-- Shown only while the reader is away from the end (the Scroll
            hook marks the conversation `data-away`): back to the latest. --%>
          <button
            :if={@follow}
            type="button"
            data-bottom
            aria-label="Go to the latest"
            class="focus-ring absolute -top-14 left-1/2 hidden h-11 w-11 -translate-x-1/2 items-center justify-center rounded-full border border-black/10 bg-brand-paper/85 text-neutral-700 shadow-md backdrop-blur-md md:-top-12 md:h-9 md:w-9 dark:border-white/10 dark:bg-brand-ink-raised/85 dark:text-neutral-200"
          >
            <svg
              class="h-5 w-5"
              viewBox="0 0 20 20"
              fill="none"
              stroke="currentColor"
              stroke-width="1.8"
              stroke-linecap="round"
              stroke-linejoin="round"
              aria-hidden="true"
            >
              <path d="M10 4v12M5 11l5 5 5-5" />
            </svg>
          </button>
          {render_slot(@foot)}
        </div>
      </div>
      <aside
        :if={@side != [] and @detail == []}
        data-side
        data-shell-inspector
        data-shell-pane={@side_pane}
        class="hidden w-80 flex-none bg-brand-paper-shade xl:flex dark:bg-brand-ink-raised"
      >
        <%!-- As wide as the column whatever the column is, and the part that
        scrolls: the column slides shut around it (app.css). --%>
        <div
          :if={!(@panes and @side_pane)}
          class="flex w-80 flex-none flex-col overflow-y-auto overscroll-contain safe-area-top"
        >
          {render_slot(@side)}
        </div>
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

  attr :title, :string, required: true
  attr :close, :string, required: true, doc: "where the cross leads: what this was opened over"

  @doc """
  The top of something opened over a page, a switcher say: what it is, and a
  cross that goes back. As tall as a page's bar, on the column's gutter.
  """
  def sheet_head(assigns) do
    ~H"""
    <div class="flex h-14 flex-none items-center pl-5 pr-2">
      <h1 class="min-w-0 flex-1 truncate text-body font-semibold">{@title}</h1>
      <.icon_link id="close" to={@close} label="Close" icon={:cross} />
    </div>
    """
  end

  attr :to, :string, required: true
  attr :label, :string, required: true, doc: "what it does, for a reader who cannot see the sign"
  attr :icon, :atom, required: true, doc: "a `line_icon`"

  attr :small, :boolean,
    default: false,
    doc: "drawn small in a line of text; still 44px to a finger"

  attr :id, :string, default: nil
  attr :rest, :global, doc: "a declaration for the native app, such as `data-shell`"

  @doc "A link that is a sign alone."
  def icon_link(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@to}
      title={@label}
      aria-label={@label}
      {@rest}
      class={[
        "focus-ring inline-flex flex-none items-center justify-center",
        hover_class(),
        if(@small, do: ["tap-target h-6 w-6 rounded-md", quiet_class()], else: "h-11 w-11 rounded-lg")
      ]}
    >
      <.line_icon
        name={@icon}
        class={if @small, do: "h-3.5 w-3.5", else: "h-6 w-6"}
        weight={if @small, do: "2.75", else: "1.7"}
      />
    </.link>
    """
  end

  attr :name, :string, required: true
  attr :href, :string, default: nil, doc: "where it opens, when it can be opened"

  @doc "A file by its name: one attached to a message, sent or about to be."
  def file_chip(assigns) do
    ~H"""
    <.link
      :if={@href}
      href={@href}
      target="_blank"
      rel="noopener"
      class={["focus-ring", file_chip_class(), hover_class()]}
    >
      <.file_chip_inner name={@name} />
    </.link>
    <span :if={!@href} class={file_chip_class()}>
      <.file_chip_inner name={@name} />
    </span>
    """
  end

  defp file_chip_class,
    do: [
      "literal inline-flex min-h-11 max-w-full items-center gap-2 rounded-md px-3 text-meta md:min-h-8",
      inset_class()
    ]

  attr :class, :any, default: "h-4 w-4"

  @doc "The sign for a file that is not a picture."
  def file_icon(assigns) do
    ~H"""
    <svg
      class={["flex-none", @class]}
      viewBox="0 0 20 20"
      fill="none"
      stroke="currentColor"
      stroke-width="1.6"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden="true"
    >
      <path d="M11.5 3H6a1 1 0 0 0-1 1v12a1 1 0 0 0 1 1h8a1 1 0 0 0 1-1V6.5L11.5 3Z" /><path d="M11.5 3v3.5H15" />
    </svg>
    """
  end

  attr :name, :string, required: true

  defp file_chip_inner(assigns) do
    ~H"""
    <.file_icon />
    <span class="truncate">{@name}</span>
    """
  end

  attr :label, :string, required: true, doc: "what is being chosen"
  attr :event, :string, required: true
  attr :name, :string, required: true, doc: "the event's key for the choice"
  attr :value, :string, required: true, doc: "the choice in force"
  attr :options, :list, required: true, doc: "`{value, label}`, in order"
  attr :class, :any, default: nil

  @doc """
  A choice of a few as words on one line over a hairline, the one in force
  in full ink with the line under it drawn dark. No box and no track: it is
  a heading that can be pressed, on the column's own left edge. Both words
  are one weight, so choosing one moves nothing.
  """
  def segmented(assigns) do
    ~H"""
    <div
      role="group"
      aria-label={@label}
      class={["flex gap-5 border-b border-black/10 dark:border-white/10", @class]}
    >
      <button
        :for={{value, label} <- @options}
        type="button"
        phx-click={@event}
        {%{"phx-value-#{@name}" => value}}
        aria-pressed={to_string(@value == value)}
        class={[
          "focus-ring -mb-px min-h-11 border-b-2 text-meta font-semibold md:min-h-9",
          if(@value == value,
            do: "border-neutral-900 dark:border-neutral-100",
            else: [
              "border-transparent",
              quiet_class(),
              "hover:text-neutral-900 dark:hover:text-neutral-100"
            ]
          )
        ]}
      >
        {label}
      </button>
    </div>
    """
  end

  attr :flash, :map, required: true

  @doc "What the last thing done came to, or why it did not, over the page."
  def flash_line(assigns) do
    ~H"""
    <p
      :if={msg = Phoenix.Flash.get(@flash, :error)}
      role="alert"
      class="mb-4 rounded-lg bg-rose-50 px-3 py-2 text-body text-brand-rose dark:bg-rose-950/40 dark:text-brand-rose-bright"
    >
      {msg}
    </p>
    <p
      :if={msg = Phoenix.Flash.get(@flash, :info)}
      role="status"
      class="mb-4 rounded-lg bg-emerald-50 px-3 py-2 text-body text-brand-moss dark:bg-emerald-950/40 dark:text-brand-moss-bright"
    >
      {msg}
    </p>
    """
  end

  attr :label, :string, default: nil, doc: "none for a group that needs no name"
  attr :id, :string, default: nil
  attr :class, :any, default: nil, doc: "where it shows, when not everywhere"

  attr :gutter, :boolean,
    default: false,
    doc: "what is under the label is words and controls, on the words' edge"

  slot :inner_block, required: true

  @doc """
  A part of a page: its label and what is under it, set apart from the part
  before by the one spacing between parts. The first part under a title
  takes the title's spacing instead.
  """
  def section(assigns) do
    ~H"""
    <section id={@id} class={["pt-8 first:pt-0", @class]}>
      <.group_label :if={@label} label={@label} />
      <div :if={@gutter} class="space-y-4 px-3">{render_slot(@inner_block)}</div>
      <%= if !@gutter do %>
        {render_slot(@inner_block)}
      <% end %>
    </section>
    """
  end

  attr :label, :string, required: true
  attr :flush, :boolean, default: false, doc: "over a box, whose edge it shares"

  @doc "The small heading over a group of rows, in the one label voice (`.placard`), on one line however long."
  def group_label(assigns) do
    ~H"""
    <%!-- A part's name as it is written, not in capitals: set apart by its
    weight and its quieter ink, the same in both columns and on every page. --%>
    <h2 class={["truncate pb-1 text-meta font-semibold", quiet_class(), !@flush && "px-3"]}>
      {@label}
    </h2>
    """
  end

  # --- controls ---

  attr :kind, :atom, default: :plain, values: [:primary, :plain, :quiet, :danger]
  attr :type, :string, default: "button"
  attr :class, :string, default: nil

  attr :rest, :global,
    include:
      ~w(id disabled name value form data-earlier data-later data-url phx-hook phx-click phx-value-id phx-value-n phx-value-to phx-value-mode phx-value-answer phx-value-name data-confirm)

  slot :inner_block, required: true

  @doc "A button. Buttons in one row are the same size; fill carries the weight."
  def button(assigns) do
    ~H"""
    <button
      type={@type}
      class={[button_class(@kind), @class]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </button>
    """
  end

  @doc """
  The classes of a button, for a link that is one too. A finger's height on a
  phone; on a screen with a pointer, the height of the text beside it.
  """
  def button_class(kind \\ :plain) do
    [
      "focus-ring inline-flex min-h-11 flex-none items-center justify-center whitespace-nowrap rounded-lg px-4 text-body disabled:opacity-50 md:min-h-9 md:px-3",
      kind == :primary && "bg-brand-iris text-white hover:bg-brand-iris-deep",
      kind == :plain && [inset_class(), "hover:bg-black/10 dark:hover:bg-white/15"],
      kind == :quiet && [soft_class(), hover_class()],
      # Undoing work: the amber of the striped part it takes away.
      kind == :caution &&
        "bg-brand-amber-bright font-medium text-brand-ink hover:brightness-95 dark:hover:brightness-110",
      kind == :danger &&
        "bg-brand-rose/10 text-brand-rose hover:bg-brand-rose/15 dark:text-brand-rose-bright"
    ]
  end

  slot :inner_block, required: true

  @doc "Buttons side by side, after what they act on."
  def actions(assigns) do
    ~H"""
    <div class="flex items-center gap-2">{render_slot(@inner_block)}</div>
    """
  end

  # A bar across the top casts a soft shadow on what passes under it, so it
  # reads as lying over the page. One owner, for every top bar.
  defp bar_shadow, do: "shadow-md shadow-black/5 dark:shadow-black/40"

  attr :class, :string, default: nil

  @doc """
  The way to Aural, a sound to work to (`packages/aural`), in a tab of its
  own so it plays on whatever is done here. Nothing is drawn when the
  package is not there.
  """
  def aural_link(assigns) do
    ~H"""
    <a
      :if={Code.ensure_loaded?(Aural.Plug)}
      href="/aural"
      target="_blank"
      rel="noopener"
      title="Aural: a sound to work to, in its own tab"
      aria-label="Aural: a sound to work to"
      class={[
        "focus-ring tap-target inline-flex items-center justify-center rounded-lg",
        quiet_class(),
        hover_class(),
        @class
      ]}
    >
      <svg
        class="h-4 w-4"
        viewBox="0 0 20 20"
        fill="none"
        stroke="currentColor"
        stroke-width="1.75"
        stroke-linecap="round"
        aria-hidden="true"
      >
        <path d="M3 8.5v3M6.5 5.5v9M10 3v14M13.5 6.5v7M17 8.5v3" />
      </svg>
    </a>
    """
  end

  @doc """
  What floats over a page (a bar, the message box, the arrow back to the
  latest): the page's own colour, a little let through and blurred, so what
  passes under it is felt and not read.
  """
  def glass_class, do: "bg-brand-paper/85 backdrop-blur-md dark:bg-brand-ink/85"

  # The label of a control: the one label voice, over it.
  defp label_class, do: "placard block pb-1.5"

  attr :n, :integer, required: true
  attr :label, :string, required: true
  attr :hint, :string, default: nil
  slot :inner_block, required: true

  @doc """
  One step of something made in steps: its number, what is being chosen, a
  line on why, and the way to choose. The number sits beside the step's name; on a
  wide screen the choices line up under the name, on a narrow one they take
  the whole width.
  """
  def step(assigns) do
    ~H"""
    <section class="grid grid-cols-[1.75rem_minmax(0,1fr)] gap-x-3 md:gap-x-4">
      <span
        class={[
          "flex h-7 w-7 items-center justify-center rounded-full text-meta font-semibold",
          inset_class()
        ]}
        aria-hidden="true"
      >
        {@n}
      </span>
      <h2 class="min-w-0 text-body font-semibold leading-7">{@label}</h2>
      <div class="col-span-2 min-w-0 md:col-span-1 md:col-start-2">
        <p :if={@hint} class={["pb-3 text-meta", quiet_class()]}>{@hint}</p>
        {render_slot(@inner_block)}
      </div>
    </section>
    """
  end

  attr :label, :string, required: true, doc: "said to a reader; the step above shows it"
  attr :name, :string, required: true
  attr :value, :any, default: nil
  attr :options, :list, required: true, doc: "maps: `value`, `title`, and maybe `line`, `note`"

  @doc """
  One of a few, as cards: each says what it is, a line about it and a note,
  and the chosen one is ringed. For a choice worth reading before making.
  """
  def pick(assigns) do
    ~H"""
    <fieldset>
      <legend class="sr-only">{@label}</legend>
      <%!-- Columns that may shrink (`grid-cols-1`) and cards that may too
      (`min-w-0`): a long name ends in an ellipsis, it does not widen the page. --%>
      <div class="grid grid-cols-1 gap-2 sm:grid-cols-2">
        <label
          :for={option <- @options}
          class={[
            "flex min-h-11 min-w-0 cursor-pointer flex-col justify-center gap-0.5 px-3 py-3 has-[:checked]:ring-2 has-[:checked]:ring-brand-iris has-[:focus-visible]:ring-2 has-[:focus-visible]:ring-brand-iris dark:has-[:checked]:ring-brand-iris-bright",
            card_class()
          ]}
        >
          <input
            type="radio"
            name={@name}
            value={option.value}
            checked={to_string(option.value) == to_string(@value || "")}
            class="sr-only"
          />
          <span class="flex items-baseline gap-2">
            <span class="min-w-0 flex-1 truncate text-body font-semibold">{option.title}</span>
            <span :if={option[:note]} class={["placard flex-none", tone_class(:live)]}>
              {option.note}
            </span>
          </span>
          <span :if={option[:line]} class={["break-words text-meta", quiet_class()]}>{option.line}</span>
        </label>
      </div>
    </fieldset>
    """
  end

  attr :label, :string, required: true
  attr :hint, :string, default: nil
  slot :inner_block, required: true

  @doc "A labelled form field; the control goes in the slot."
  def field(assigns) do
    ~H"""
    <label class="block">
      <span class={label_class()}>{@label}</span>
      {render_slot(@inner_block)}
      <span :if={@hint} class={["block pt-1.5 text-meta", quiet_class()]}>{@hint}</span>
    </label>
    """
  end

  attr :type, :string, default: "text"
  attr :name, :string, required: true
  attr :value, :any, default: nil

  attr :literal, :boolean,
    default: false,
    doc: "what goes in is machine text: a path, a code, a token"

  attr :class, :any, default: nil, doc: "where it sits: padding only"

  attr :rest, :global,
    include: ~w(placeholder autocomplete maxlength required readonly form phx-debounce aria-label)

  @doc "A box to type in. Every one on every page is this."
  def input(assigns) do
    ~H"""
    <input
      type={@type}
      name={@name}
      value={@value}
      class={[input_class(), @literal && "literal", @class]}
      {@rest}
    />
    """
  end

  attr :label, :string, required: true
  attr :name, :string, required: true
  attr :value, :any, default: nil
  attr :options, :list, required: true, doc: "`{text, value}` or `{text, value, note}`"

  attr :quiet, :boolean,
    default: false,
    doc: "the label is already said above; keep it for a reader only"

  @doc """
  One of a few, all in view: a labelled box of rows, each with its radio
  button, what it is and a note at the end. No menu to open.
  """
  def choice(assigns) do
    ~H"""
    <fieldset>
      <legend class={[label_class(), @quiet && "sr-only"]}>
        {@label}
      </legend>
      <div class={box_class()}>
        <label
          :for={option <- @options}
          class={[
            "flex min-h-11 cursor-pointer items-center gap-3 px-3 py-1 text-body has-[:checked]:bg-brand-iris/10 md:min-h-9",
            hover_class()
          ]}
        >
          <input
            type="radio"
            name={@name}
            value={elem(option, 1)}
            checked={to_string(elem(option, 1)) == to_string(@value || "")}
            class="h-4 w-4 flex-none accent-brand-iris"
          />
          <span class="min-w-0 flex-1 truncate">{elem(option, 0)}</span>
          <span
            :if={tuple_size(option) == 3 and elem(option, 2)}
            class={["flex-none text-meta", quiet_class()]}
          >
            {elem(option, 2)}
          </span>
        </label>
      </div>
    </fieldset>
    """
  end

  @doc "The classes of a text input or select, so every one looks the same."
  def input_class,
    do: [
      "focus-ring block min-h-11 w-full rounded-lg border-0 px-3 text-body md:min-h-9",
      inset_class()
    ]

  attr :state, :map, required: true, doc: "`Loopyard.SignIn.state/0`"

  @doc """
  The steps of a Claude sign-in under way: open the address, come back with
  the code. The page it is on handles `sign_in_code` and `sign_in_cancel`.
  """
  def sign_in_steps(assigns) do
    ~H"""
    <div id="sign-in" class="space-y-3">
      <div
        :if={@state.phase in [:starting, :exchanging]}
        class={["flex items-center gap-3 rounded-xl p-4 text-body", surface_class()]}
      >
        <span
          class="size-4 flex-none animate-spin rounded-full border-2 border-current border-t-transparent opacity-60"
          aria-hidden="true"
        ></span>
        {if @state.phase == :starting, do: "Opening Claude sign-in…", else: "Checking with Claude…"}
      </div>

      <div :if={@state.phase == :awaiting_code} class="space-y-3">
        <section class={["rounded-xl p-4", surface_class()]}>
          <.sign_in_step n="1" title="Sign in to Claude">
            Sign in on Claude's page with the account to add.
          </.sign_in_step>
          <a
            href={@state.url}
            target="_blank"
            rel="noopener"
            data-shell="external"
            class={[button_class(:plain), "mt-3 w-full"]}
          >
            Open Claude sign-in ↗
          </a>
        </section>

        <section class={["rounded-xl p-4", surface_class()]}>
          <.sign_in_step n="2" title="Paste the code">
            When you are signed in, Claude shows a code. Copy it and paste it here.
          </.sign_in_step>
          <form id="sign-in-code" phx-submit="sign_in_code" class="mt-3 space-y-2">
            <.input
              name="code"
              literal
              class="h-12 w-full"
              aria-label="The code from Claude"
              placeholder="Paste the code"
              autocomplete="off"
              autocapitalize="off"
              spellcheck="false"
            />
            <.button type="submit" kind={:primary} class="w-full">Finish</.button>
          </form>
        </section>
      </div>

      <div
        :if={@state.phase == :failed}
        role="alert"
        class="rounded-xl bg-brand-rose/10 p-4 text-body text-brand-rose dark:text-brand-rose-bright"
      >
        {@state.error}
      </div>

      <div :if={@state.phase in [:starting, :awaiting_code, :exchanging]} class="text-center">
        <.button kind={:quiet} phx-click="sign_in_cancel">Cancel</.button>
      </div>
    </div>
    """
  end

  attr :n, :string, required: true
  attr :title, :string, required: true
  slot :inner_block

  defp sign_in_step(assigns) do
    ~H"""
    <div class="flex gap-3">
      <span class="flex size-7 flex-none items-center justify-center rounded-full bg-brand-iris text-meta font-semibold text-white">
        {@n}
      </span>
      <div class="min-w-0">
        <p class="text-body font-semibold">{@title}</p>
        <p class={["text-meta", quiet_class()]}>{render_slot(@inner_block)}</p>
      </div>
    </div>
    """
  end

  attr :row, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :editing, :any, default: nil
  attr :at, :string, default: "page"
  attr :navigate, :string, default: nil, doc: "changed on a page of its own, which this opens"
  attr :window, :string, default: nil, doc: "a page this opens in a window of its own"
  slot :inner_block

  @doc """
  One thing that is set: what it is called on the left, what it is now on the
  right. Pressing it (`edit`, with the row) opens the way to change it, in
  place; one changed elsewhere opens that page instead.
  """
  def setting(%{navigate: to} = assigns) when is_binary(to) do
    ~H"""
    <.link navigate={@navigate} id={"setting-#{@row}-#{@at}"} class={setting_class()}>
      <span class={["flex-none", quiet_class()]}>{@label}</span>
      <span class="min-w-0 flex-1 truncate text-right">{@value}</span>
      <span aria-hidden="true" class={["w-3 flex-none text-center", faint_class()]}>›</span>
    </.link>
    """
  end

  def setting(%{window: to} = assigns) when is_binary(to) do
    ~H"""
    <a
      href={@window}
      target="_blank"
      rel="noopener"
      id={"setting-#{@row}-#{@at}"}
      class={setting_class()}
    >
      <span class={["flex-none", quiet_class()]}>{@label}</span>
      <span class="min-w-0 flex-1 truncate text-right">{@value}</span>
      <span aria-hidden="true" class={["w-3 flex-none text-center", faint_class()]}>↗</span>
    </a>
    """
  end

  def setting(assigns) do
    ~H"""
    <div>
      <button
        type="button"
        phx-click="edit"
        phx-value-row={@row}
        aria-expanded={to_string(@editing == @row)}
        id={"setting-#{@row}-#{@at}"}
        class={setting_class()}
      >
        <span class={["flex-none", quiet_class()]}>{@label}</span>
        <span class="min-w-0 flex-1 truncate text-right">{@value}</span>
        <span aria-hidden="true" class={["w-3 flex-none text-center", faint_class()]}>
          {if @editing == @row, do: "⌄", else: "›"}
        </span>
      </button>
      <div :if={@editing == @row} class="px-3 pb-4 pt-1">
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  defp setting_class,
    do: [
      "focus-ring flex min-h-11 w-full items-center gap-3 px-3 py-1 text-left text-body",
      hover_class()
    ]

  attr :to, :string, required: true

  attr :what, :string,
    required: true,
    doc: "said to a reader: `Open this <what> in a window of its own`"

  attr :class, :any, default: nil

  @doc """
  A link to one thing in a conversation, at its own address: a chain, as a
  link is drawn everywhere. It goes there in this window, as any link does;
  the address can be copied from it or opened elsewhere by the browser's own
  means. Not on a phone, where the row has no room for it.
  """
  def permalink(assigns) do
    ~H"""
    <.link
      navigate={@to}
      data-shell="window"
      aria-label={"Open this " <> @what <> " in a window of its own"}
      title={"Open this " <> @what <> " in a window of its own"}
      class={[
        "focus-ring tap-target hidden w-8 flex-none items-center justify-center md:inline-flex",
        "text-neutral-400 hover:text-brand-iris dark:text-neutral-500 dark:hover:text-brand-iris-bright",
        @class
      ]}
    >
      <.line_icon name={:window} class="h-4 w-4" weight="2" />
    </.link>
    """
  end
end
