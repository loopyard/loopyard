defmodule LoopyardWeb.UI do
  @moduledoc """
  The few pieces every page shares, and how facts are worded.

  Type uses only the five sizes of the scale (`text-meta`, `text-body`,
  `text-lead`, `text-title`, `text-hero`); anything tappable is at least 44px
  tall (`min-h-11`); see .claude/skills/ui-build.
  """
  use Phoenix.Component

  # --- page chrome ---

  attr :active, :atom, required: true
  attr :socket, :any, required: true
  attr :me, :any, default: nil, doc: "the name this browser goes by"
  attr :flash, :map, default: %{}
  attr :narrow, :boolean, default: false, doc: "a form: lines no longer than reading width"
  slot :inner_block, required: true
  slot :side, doc: "beside the page on a wide screen, under it otherwise: what is added here"

  @doc """
  A page of places. The same frame as `focus`: the rail on the left from a
  tablet's width up, the page in the middle filling what is left, and on a
  wide screen an optional column on the right. A phone has the four places
  across the top instead of the rail.
  """
  def shell(assigns) do
    ~H"""
    <div class="flex h-dvh">
      <.rail socket={@socket} me={@me} active={@active} />
      <div class="flex min-w-0 flex-1 flex-col">
        <header class="z-20 flex-none bg-brand-paper safe-area-top md:hidden dark:bg-brand-ink">
          <nav class="flex h-14 items-center justify-between px-3" aria-label="Loopyard">
            <.place to="/" on={@active == :agents}>Agents</.place>
            <.place to="/fleet" on={@active == :fleet}>Fleet</.place>
            <.place to="/accounts" on={@active == :accounts}>Accounts</.place>
            <.place to="/machines" on={@active == :machines}>Machines</.place>
          </nav>
        </header>
        <div class="min-h-0 flex-1 overflow-y-auto overscroll-contain xl:flex xl:overflow-hidden">
          <main class="min-w-0 px-3 pb-10 pt-6 xl:flex-1 xl:overflow-y-auto xl:px-6">
            <div class={@narrow && "max-w-2xl"}>
              <.flash_line flash={@flash} />
              {render_slot(@inner_block)}
            </div>
          </main>
          <aside
            :if={@side != []}
            class="px-3 pb-16 xl:w-96 xl:flex-none xl:overflow-y-auto xl:bg-brand-paper-shade xl:pt-6 dark:xl:bg-brand-ink-raised"
          >
            {render_slot(@side)}
          </aside>
        </div>
      </div>
    </div>
    """
  end

  attr :socket, :any, required: true
  attr :me, :any, default: nil
  attr :active, :atom, default: nil
  attr :current, :string, default: nil

  # The left column, from a tablet's width up.
  defp rail(assigns) do
    ~H"""
    <aside class="hidden w-72 flex-none flex-col overflow-y-auto overscroll-contain bg-brand-paper-shade safe-area-top md:flex dark:bg-brand-ink-raised">
      {Phoenix.Component.live_render(@socket, LoopyardWeb.RailLive,
        id: "rail",
        container: {:div, class: "flex min-h-full flex-col"},
        session: %{
          "active" => @active && to_string(@active),
          "current" => @current,
          "me" => @me
        }
      )}
    </aside>
    """
  end

  attr :back, :string, default: nil, doc: "where the ‹ goes; none for a page with nowhere back"
  attr :back_label, :string, default: "Back"
  attr :title, :string, required: true
  attr :facts, :string, default: nil
  attr :flash, :map, default: %{}
  attr :follow, :boolean, default: true, doc: "keep to the newest as it arrives"
  slot :status, doc: "beside the title"
  slot :action, doc: "at the end of the bar"
  slot :under, doc: "under the bar, still pinned"
  slot :inner_block, required: true
  slot :foot, doc: "pinned to the bottom"
  attr :socket, :any, default: nil, doc: "given, the rail is the left column"
  attr :me, :any, default: nil, doc: "the name this browser goes by"
  attr :current, :string, default: nil, doc: "the agent this page is about, for the rail"
  slot :side, doc: "a column on the right, on a wide screen: about what is in the middle"

  @doc """
  A page about one thing going on (an agent, a sub-agent): the bar and the
  foot stay put and only the middle scrolls, keeping to the newest.
  """
  def focus(assigns) do
    ~H"""
    <%!-- One, two or three columns by width. A phone has the middle only: its
    way to the left column is the ‹, its way to the right one is the page's
    own. Each column scrolls by itself; the window never does. --%>
    <div class="flex h-dvh">
      <.rail :if={@socket} socket={@socket} me={@me} current={@current} />
      <div class="flex min-w-0 flex-1 flex-col">
        <header class="z-20 flex-none bg-brand-paper safe-area-top dark:bg-brand-ink">
          <div class="mx-auto flex min-h-14 max-w-3xl items-center gap-1 px-1">
            <.link
              :if={@back}
              navigate={@back}
              class={[
                "focus-ring min-h-11 min-w-11 items-center justify-center text-lead",
                if(@socket, do: "inline-flex md:hidden", else: "inline-flex")
              ]}
              aria-label={@back_label}
            >‹</.link>
            <%!-- Beside the left column the title starts on the conversation's edge. --%>
            <span :if={@back && @socket} class="hidden w-2 md:block"></span>
            <%!-- With no way back the mark holds the same column, so the title stays put. --%>
            <span :if={!@back} class="inline-flex min-h-11 min-w-11 items-center justify-center">
              <Brand.mark class="h-6 w-6" />
            </span>
            <div class="min-w-0 flex-1 py-1 pr-2">
              <p class="flex items-center gap-2">
                <span class="truncate text-body font-semibold">{@title}</span>
                {render_slot(@status)}
              </p>
              <%!-- Facts wrap on a narrow screen: the last of them matters as much as the first. --%>
              <p
                :if={@facts}
                class="data break-words text-meta text-neutral-500 dark:text-neutral-400"
              >
                {@facts}
              </p>
            </div>
            {render_slot(@action)}
          </div>
          {render_slot(@under)}
        </header>
        <div
          id="conversation"
          phx-hook={@follow && "Scroll"}
          class="min-h-0 flex-1 overflow-y-auto overscroll-contain"
        >
          <div class="mx-auto max-w-3xl px-3 py-4">
            <.flash_line flash={@flash} />
            {render_slot(@inner_block)}
          </div>
        </div>
        {render_slot(@foot)}
      </div>
      <aside
        :if={@side != []}
        class="hidden w-80 flex-none flex-col overflow-y-auto overscroll-contain bg-brand-paper-shade safe-area-top xl:flex dark:bg-brand-ink-raised"
      >
        {render_slot(@side)}
      </aside>
    </div>
    """
  end

  @doc "Agents under their group label; the ones without a group come first."
  def by_group(agents) do
    agents
    |> Enum.group_by(&(&1.group || ""))
    |> Enum.sort_by(fn {group, _} -> {group != "", String.downcase(group)} end)
  end

  attr :base, :string, required: true, doc: "the address of the agent's page"
  attr :going, :list, required: true

  @doc """
  The sub-agents and background commands going on inside an agent, each a
  link to its own page. Sits under a `focus` bar, on the bar's own columns.
  """
  def going(assigns) do
    ~H"""
    <div :if={@going != []} id="going" class="">
      <ul class="mx-auto max-w-3xl px-1">
        <li :for={task <- @going}>
          <.link
            navigate={"#{@base}/tasks/#{task.tool}"}
            class="focus-ring flex min-h-11 items-center gap-1 rounded-lg text-meta hover:bg-black/5 dark:hover:bg-white/10"
          >
            <span class="inline-flex min-w-11 flex-none justify-center text-brand-iris dark:text-brand-iris-bright">
              <Brand.mark class="h-4 w-4" animated />
            </span>
            <span class="flex-none font-semibold">{task_kind(task)}</span>
            <span class="min-w-0 flex-1 truncate pr-3 text-neutral-500 dark:text-neutral-400">
              {task.description}
            </span>
          </.link>
        </li>
      </ul>
    </div>
    """
  end

  @doc "What a task is, in a word or two."
  def task_kind(%{agent: false}), do: "Background command"
  def task_kind(%{type: type}) when is_binary(type), do: "Sub-agent (#{type})"
  def task_kind(_), do: "Sub-agent"

  @doc "How a task stands: the word and its tone."
  def task_words(%{status: "running"}), do: {"Running", :live}
  def task_words(%{status: "pending"}), do: {"Starting", :live}
  def task_words(%{status: "completed"}), do: {"Done", :good}
  def task_words(%{status: "failed"}), do: {"Failed", :bad}
  def task_words(%{status: status}) when status in ["killed", "stopped"], do: {"Stopped", :quiet}
  def task_words(_), do: {"Over", :quiet}

  attr :to, :string, required: true
  attr :on, :boolean, default: false
  slot :inner_block, required: true

  defp place(assigns) do
    ~H"""
    <.link
      navigate={@to}
      aria-current={@on && "page"}
      class={[
        "focus-ring inline-flex min-h-11 items-center px-3 text-body",
        if(@on,
          do: "font-semibold text-brand-iris dark:text-brand-iris-bright",
          else: "text-neutral-600 dark:text-neutral-300"
        )
      ]}
    >
      {render_slot(@inner_block)}
    </.link>
    """
  end

  attr :flash, :map, required: true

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

  attr :title, :string, required: true
  slot :action

  def page_title(assigns) do
    ~H"""
    <div class="mb-6 flex items-center gap-3 px-3">
      <h1 class="text-title font-semibold">{@title}</h1>
      <div class="ml-auto">{render_slot(@action)}</div>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :flush, :boolean, default: false, doc: "over a box, whose edge it shares"

  @doc "The small heading over a group of rows."
  def group_label(assigns) do
    ~H"""
    <h2 class={[
      "placard pb-1.5 text-neutral-500 dark:text-neutral-400",
      !@flush && "px-3"
    ]}>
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
      ~w(disabled name value form phx-click phx-value-id phx-value-to phx-value-mode phx-value-answer data-confirm)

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
      "focus-ring inline-flex min-h-11 items-center justify-center rounded-lg px-4 text-body font-medium disabled:opacity-50 md:min-h-9 md:px-3",
      kind == :primary && "bg-brand-iris text-white hover:bg-brand-iris-deep",
      kind == :plain &&
        "bg-black/5 hover:bg-black/10 dark:bg-white/10 dark:hover:bg-white/15",
      kind == :quiet &&
        "text-neutral-600 hover:bg-black/5 dark:text-neutral-300 dark:hover:bg-white/10",
      kind == :danger &&
        "bg-brand-rose/10 text-brand-rose hover:bg-brand-rose/15 dark:text-brand-rose-bright"
    ]
  end

  attr :label, :string, required: true
  attr :hint, :string, default: nil
  slot :inner_block, required: true

  @doc "A labelled form field; the control goes in the slot."
  def field(assigns) do
    ~H"""
    <label class="block">
      <span class="block pb-1 text-meta font-semibold uppercase tracking-wide text-neutral-500 dark:text-neutral-400">{@label}</span>
      {render_slot(@inner_block)}
      <span :if={@hint} class="block pt-1 text-meta text-neutral-500 dark:text-neutral-400">{@hint}</span>
    </label>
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
      <legend class={[
        "block pb-1 text-meta font-semibold uppercase tracking-wide text-neutral-500 dark:text-neutral-400",
        @quiet && "sr-only"
      ]}>
        {@label}
      </legend>
      <div class={box_class()}>
        <label
          :for={option <- @options}
          class="flex min-h-11 cursor-pointer items-center gap-3 px-3 py-1 text-body hover:bg-black/5 has-[:checked]:bg-brand-iris/10 md:min-h-9 dark:hover:bg-white/10"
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
            class="flex-none text-meta text-neutral-500 dark:text-neutral-400"
          >
            {elem(option, 2)}
          </span>
        </label>
      </div>
    </fieldset>
    """
  end

  @doc "A box of rows with a line between them: a list to pick from, a set of cards' frame."
  def box_class,
    do: "overflow-hidden rounded-lg bg-black/[.04] dark:bg-white/[.07]"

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

  @doc "The classes of a text input or select, so every one looks the same."
  def input_class,
    do:
      "focus-ring block min-h-11 w-full rounded-lg border-0 bg-black/5 px-3 text-body md:min-h-9 dark:bg-white/10"

  attr :window, :map, required: true

  @doc "One limit window of an account: how full, and when it starts again."
  def meter(assigns) do
    ~H"""
    <div>
      <p class="flex items-baseline gap-3 text-meta">
        <span class="min-w-0 flex-1 truncate">{window_name(@window.name)}</span>
        <span class="data whitespace-nowrap text-neutral-500 dark:text-neutral-400">
          {percent(@window.used)}%{if until(@window.resets_at),
            do: " · resets " <> until(@window.resets_at)}
        </span>
      </p>
      <div
        class="gauge mt-1.5 h-1.5 overflow-hidden bg-black/10 dark:bg-white/15"
        role="meter"
        aria-label={window_name(@window.name)}
        aria-valuemin="0"
        aria-valuemax="100"
        aria-valuenow={percent(@window.used)}
      >
        <div class={["h-full", bar(@window)]} style={"width: #{percent(@window.used)}%"}></div>
      </div>
    </div>
    """
  end

  defp bar(%{used: used} = window) do
    cond do
      window[:status] == "rejected" or used >= 1 -> "bg-brand-rose dark:bg-brand-rose-bright"
      used >= Loopyard.Fleet.low() -> "bg-brand-amber dark:bg-brand-amber-bright"
      true -> "bg-brand-moss dark:bg-brand-moss-bright"
    end
  end

  @doc "A share as a whole percent, 0 to 100."
  def percent(used), do: used |> Kernel.*(100) |> round() |> min(100) |> max(0)

  attr :to, :string, required: true
  attr :label, :string, required: true

  @doc "The last tile of a grid: the way to add one more of what the grid holds."
  def add_tile(assigns) do
    ~H"""
    <li class="min-w-0">
      <.link
        navigate={@to}
        class="focus-ring flex h-full min-h-row items-center justify-center gap-2 rounded-lg border border-dashed border-black/20 p-4 text-body font-medium text-neutral-600 hover:bg-black/5 dark:border-white/25 dark:text-neutral-300 dark:hover:bg-white/10"
      >
        <span aria-hidden="true">+</span> {@label}
      </.link>
    </li>
    """
  end

  @doc "A grid of tiles: one column on a phone, more as the screen widens."
  def tiles_class, do: "grid gap-3 sm:grid-cols-2 2xl:grid-cols-3 wide:grid-cols-4"

  @doc "One tile of that grid."
  def tile_class,
    do: "flex min-w-0 flex-col rounded-lg p-4 bg-black/[.04] dark:bg-white/[.07]"

  attr :state, :map, required: true, doc: "`Loopyard.SignIn.state/0`"

  @doc """
  The steps of a Claude sign-in under way: open the address, come back with
  the code. The page it is on handles `sign_in_code` and `sign_in_cancel`.
  """
  def sign_in_steps(assigns) do
    ~H"""
    <div id="sign-in" class="space-y-4">
      <p :if={@state.phase == :starting} class="text-body text-neutral-600 dark:text-neutral-300">
        Asking Claude for a sign-in address…
      </p>
      <div :if={@state.phase == :awaiting_code} class="space-y-4">
        <ol class="space-y-4 text-body">
          <li>
            <p class="pb-2">
              <span class="font-semibold">1.</span> Sign in with Claude. It opens in a new tab.
            </p>
            <a href={@state.url} target="_blank" rel="noopener" class={button_class(:primary)}>
              Open Claude sign-in ↗
            </a>
          </li>
          <li>
            <p class="pb-2">
              <span class="font-semibold">2.</span>
              Claude shows a code at the end. Paste it here. If it ends on a page that will not open instead, paste that page's address.
            </p>
            <form id="sign-in-code" phx-submit="sign_in_code" class="flex gap-2">
              <input
                type="text"
                name="code"
                class={[input_class(), "font-mono"]}
                aria-label="Code"
                autocomplete="off"
                autocapitalize="off"
                spellcheck="false"
              />
              <.button type="submit" kind={:primary}>Finish</.button>
            </form>
          </li>
        </ol>
      </div>
      <p :if={@state.phase == :exchanging} class="text-body text-neutral-600 dark:text-neutral-300">
        Checking the code with Claude…
      </p>
      <p
        :if={@state.phase == :failed}
        role="alert"
        class="text-body text-brand-rose dark:text-brand-rose-bright"
      >
        {@state.error}
      </p>
      <.button
        :if={@state.phase in [:starting, :awaiting_code, :exchanging]}
        kind={:quiet}
        phx-click="sign_in_cancel"
      >
        Cancel
      </.button>
    </div>
    """
  end

  attr :row, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :editing, :any, default: nil
  attr :at, :string, default: "page"
  slot :inner_block, required: true

  @doc """
  One thing that is set: what it is called and what it is now. Pressing it
  (`edit`, with the row) opens the way to change it, in place.
  """
  def setting(assigns) do
    ~H"""
    <div>
      <button
        type="button"
        phx-click="edit"
        phx-value-row={@row}
        aria-expanded={to_string(@editing == @row)}
        id={"setting-#{@row}-#{@at}"}
        class="focus-ring flex min-h-11 w-full items-center gap-3 px-3 py-1 text-left text-body hover:bg-black/5 dark:hover:bg-white/10"
      >
        <span class="flex-none text-neutral-500 dark:text-neutral-400">{@label}</span>
        <span class="min-w-0 flex-1 truncate text-right font-medium">{@value}</span>
        <span aria-hidden="true" class="flex-none text-neutral-400">
          {if @editing == @row, do: "⌄", else: "›"}
        </span>
      </button>
      <div :if={@editing == @row} class="px-3 pb-3 pt-1">
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  attr :to, :string, required: true
  attr :name, :string, required: true
  attr :status, :map, required: true
  attr :fields, :list, default: [], doc: "what to say under the name, most telling first"

  @doc """
  An agent as a strip, the way a controller's board holds a flight: its name,
  what it is doing, and its particulars in one line. The edge is its state's
  colour, so a board of strips is read at a glance.
  """
  def strip(assigns) do
    {_label, tone} = status_words(assigns.status)
    assigns = assign(assigns, tone: tone)

    ~H"""
    <.link
      navigate={@to}
      class="focus-ring flex h-full min-w-0 items-stretch overflow-hidden rounded-lg bg-black/[.04] hover:bg-black/[.07] dark:bg-white/[.07] dark:hover:bg-white/10"
    >
      <span class={["w-1 flex-none", lamp_class(@tone)]} aria-hidden="true"></span>
      <span class="flex min-w-0 flex-1 flex-col gap-1 px-4 py-3">
        <%!-- The name keeps at least half the strip: a state too long to sit
        beside it goes to a line of its own. --%>
        <span class="flex flex-wrap items-center gap-x-3">
          <span class="min-w-0 grow basis-1/2 truncate text-lead font-semibold">{@name}</span>
          <.status status={@status} />
        </span>
        <span class="data truncate text-meta text-neutral-500 dark:text-neutral-400">
          {@fields |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join("  ·  ")}
        </span>
      </span>
    </.link>
    """
  end

  @doc "A state's colour as a lamp: a filled mark, not words."
  def lamp_class(:live), do: "bg-brand-iris dark:bg-brand-iris-bright"
  def lamp_class(:ask), do: "bg-brand-flame dark:bg-brand-flame-bright"
  def lamp_class(:good), do: "bg-brand-moss dark:bg-brand-moss-bright"
  def lamp_class(:warn), do: "bg-brand-amber dark:bg-brand-amber-bright"
  def lamp_class(:bad), do: "bg-brand-rose dark:bg-brand-rose-bright"
  def lamp_class(_), do: "bg-neutral-300 dark:bg-neutral-600"

  # --- an agent's status ---

  attr :status, :map, required: true
  attr :account, :any, default: nil
  attr :lamp, :boolean, default: false, doc: "the mark alone; the word is its name"

  @doc "What an agent is doing, in a word or two."
  def status(assigns) do
    {label, tone} = status_words(assigns.status, assigns.account)
    assigns = assign(assigns, label: label, tone: tone)
    ~H|<.state label={@label} tone={@tone} lamp={@lamp} />|
  end

  attr :label, :string, required: true
  attr :tone, :atom, required: true
  attr :lamp, :boolean, default: false

  @doc "A state in a word, with its mark and colour."
  def state(assigns) do
    ~H"""
    <span
      title={@lamp && @label}
      class={[
        "placard inline-flex items-center gap-1.5 whitespace-nowrap",
        tone_class(@tone)
      ]}
    >
      <Brand.mark :if={@tone == :live} class="h-4 w-4" animated />
      <span :if={@tone != :live} class="h-2 w-2 rounded-full bg-current" aria-hidden="true"></span>
      <span class={@lamp && "sr-only"}>{@label}</span>
    </span>
    """
  end

  def status_words(status, account \\ nil)
  def status_words(%{online: false}, _), do: {"Machine offline", :bad}
  def status_words(%{moving: to}, _) when is_binary(to), do: {"Moving account", :warn}
  def status_words(%{waiting: true}, _), do: {"Needs you", :ask}
  def status_words(%{phase: :working}, _), do: {"Working", :live}
  def status_words(%{phase: :starting}, _), do: {"Starting", :live}
  def status_words(%{phase: :stopping}, _), do: {"Stopping", :warn}

  def status_words(%{phase: :ready, background: n}, _) when n > 0,
    do: {"In the background", :live}

  def status_words(%{phase: :ready}, _), do: {"Ready", :good}
  def status_words(%{queued: n}, _) when n > 0, do: {"Waiting to start", :warn}
  def status_words(_, _), do: {"Idle", :quiet}

  @doc "The colour a state is said in."
  def tone_class(:live), do: "text-brand-iris dark:text-brand-iris-bright"
  def tone_class(:ask), do: "text-brand-flame dark:text-brand-flame-bright"
  def tone_class(:good), do: "text-brand-moss dark:text-brand-moss-bright"
  def tone_class(:warn), do: "text-brand-amber dark:text-brand-amber-bright"
  def tone_class(:bad), do: "text-brand-rose dark:text-brand-rose-bright"
  def tone_class(_), do: "text-neutral-500 dark:text-neutral-400"

  # --- wording ---

  @doc "An account's fullest limit window, as `74% of the week`, or nil."
  def usage(nil), do: nil

  def usage(account) do
    case Loopyard.Accounts.windows(account) do
      [%{name: name, used: used} | _] -> "#{round(used * 100)}% of #{window_name(name)}"
      [] -> nil
    end
  end

  def window_name("seven_day"), do: "the week"
  def window_name("five_hour"), do: "5 hours"
  def window_name("seven_day_opus"), do: "the week (Opus)"
  def window_name("seven_day_sonnet"), do: "the week (Sonnet)"
  def window_name(other), do: String.replace(other, "_", " ")

  @doc "When a limit window resets, as `in 3 h` or `in 2 d`."
  def until(unix_seconds) when is_integer(unix_seconds) do
    case unix_seconds - System.system_time(:second) do
      s when s <= 0 -> "now"
      s when s < 3_600 -> "in #{div(s, 60) + 1} min"
      s when s < 172_800 -> "in #{div(s, 3_600) + 1} h"
      s -> "in #{div(s, 86_400)} d"
    end
  end

  def until(_), do: nil

  @doc "How long ago a time in milliseconds was."
  def ago(nil), do: nil

  def ago(ms) do
    case div(Loopyard.now() - ms, 1000) do
      s when s < 60 -> "just now"
      s when s < 3_600 -> "#{div(s, 60)} min ago"
      s when s < 86_400 -> "#{div(s, 3_600)} h ago"
      s -> "#{div(s, 86_400)} d ago"
    end
  end

  @doc "A folder, short enough for a row: the last two parts."
  def short_folder(nil), do: ""
  def short_folder(folder), do: folder |> Path.split() |> Enum.take(-2) |> Path.join()

  @doc "How full the context is, as `12% context`, or nil."
  def context(%{context: used, window: window})
      when is_integer(used) and is_integer(window) and window > 0,
      do: "#{round(used / window * 100)}% context"

  def context(_), do: nil

  @doc "A length of time in seconds, as `40 s`, `12 min`, `3 h` or `2 d`."
  def lasting(seconds) when is_integer(seconds) do
    case max(seconds, 0) do
      s when s < 60 -> "#{s} s"
      s when s < 3_600 -> "#{div(s, 60)} min"
      s when s < 172_800 -> "#{div(s, 3_600)} h"
      s -> "#{div(s, 86_400)} d"
    end
  end

  @doc "Dollars, as `$0.33`. Anything real under a cent is said so, not rounded to nothing."
  def money(usd) when is_number(usd) do
    cond do
      usd <= 0 -> "$0.00"
      usd < 0.005 -> "under $0.01"
      usd < 100 -> "$" <> :erlang.float_to_binary(usd / 1, decimals: 2)
      true -> "$#{round(usd)}"
    end
  end

  @doc "A large count, as `840`, `12k` or `1.2M`."
  def count(n) when is_integer(n) do
    cond do
      n < 1_000 -> "#{n}"
      n < 999_500 -> "#{round(n / 1_000)}k"
      true -> "#{Float.round(n / 1_000_000, 1)}M"
    end
  end

  @doc "Memory given in kilobytes, as `412 MB` or `1.4 GB`, or nil."
  def memory(kb) when is_integer(kb) and kb >= 1_048_576,
    do: "#{Float.round(kb / 1_048_576, 1)} GB"

  def memory(kb) when is_integer(kb) and kb > 0, do: "#{div(kb, 1024)} MB"
  def memory(_), do: nil

  @doc """
  A machine's latest report in a line: `4 running · 1.4 GB · load 3 on 10
  cores`. A load figure means nothing without the cores it is spread over.
  """
  def vitals(%{"procs" => procs} = vitals, facts) do
    load =
      case {vitals["load"], facts["cores"]} do
        {[one | _], cores} when is_number(one) and is_integer(cores) ->
          "load #{round(one)} on #{cores} cores"

        {[one | _], _} when is_number(one) ->
          "load #{round(one)}"

        _ ->
          nil
      end

    [
      "#{Enum.count(procs, &(&1["exited"] == false))} running",
      memory(Enum.sum(for %{"rss_kb" => kb} <- procs, is_integer(kb), do: kb)),
      load
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  def vitals(_vitals, _facts), do: nil
end
