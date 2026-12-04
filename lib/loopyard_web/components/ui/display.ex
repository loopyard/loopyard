defmodule LoopyardWeb.UI.Display do
  @moduledoc """
  How things are shown on a page: tiles and strips in a grid, a box of rows,
  label and value facts, a block of code, a lit figure, a limit's gauge. Each
  owns its surface, its words' tones and its spacing inside; the page says
  only what goes in it.
  """
  use Phoenix.Component

  import LoopyardWeb.UI.Look
  import LoopyardWeb.UI.Words

  # --- grids of tiles ---

  attr :rest, :global
  slot :inner_block, required: true

  @doc "A grid of tiles: one column on a phone, more as the screen widens."
  def tiles(assigns) do
    ~H"""
    <ul class="grid gap-3 sm:grid-cols-2 2xl:grid-cols-3 wide:grid-cols-4" {@rest}>
      {render_slot(@inner_block)}
    </ul>
    """
  end

  attr :id, :string, default: nil
  attr :to, :string, required: true
  attr :title, :string, required: true
  slot :state, doc: "beside the title"
  slot :line, doc: "a quiet line under the title; each its own"
  slot :inner_block, doc: "under the lines: a meter, a longer note"

  @doc "One tile of a grid: a thing's name and state, what is said about it, and a link to its page."
  def tile(assigns) do
    ~H"""
    <li class="min-w-0" id={@id}>
      <.link
        navigate={@to}
        class={["focus-ring flex h-full min-w-0 flex-col rounded-lg p-4", surface_link_class()]}
      >
        <.heading name={@title}>{render_slot(@state)}</.heading>
        <span
          :for={line <- @line}
          class={["flex min-w-0 items-center gap-2 pt-1 text-meta", quiet_class()]}
        >
          {render_slot(line)}
        </span>
        <span :if={@inner_block != []} class="block space-y-3 pt-3">
          {render_slot(@inner_block)}
        </span>
      </.link>
    </li>
    """
  end

  attr :id, :string, default: nil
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
    <li class="min-w-0" id={@id}>
      <.link
        navigate={@to}
        class={[
          "focus-ring flex h-full min-w-0 items-stretch overflow-hidden rounded-lg",
          surface_link_class()
        ]}
      >
        <span class={["w-1 flex-none", lamp_class(@tone)]} aria-hidden="true"></span>
        <span class="flex min-w-0 flex-1 flex-col gap-1 px-4 py-3">
          <.heading name={@name}><.status status={@status} /></.heading>
          <span class={["data truncate text-meta", quiet_class()]}>
            {@fields |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join("  ·  ")}
          </span>
        </span>
      </.link>
    </li>
    """
  end

  attr :to, :string, required: true
  attr :label, :string, required: true

  @doc "The last tile of a grid: the way to add one more of what the grid holds."
  def add_tile(assigns) do
    ~H"""
    <li class="min-w-0">
      <.link
        navigate={@to}
        class={[
          "focus-ring flex h-full min-h-row items-center justify-center gap-2 rounded-lg border border-dashed border-black/20 p-4 text-body font-medium dark:border-white/25",
          soft_class(),
          hover_class()
        ]}
      >
        <span aria-hidden="true">+</span> {@label}
      </.link>
    </li>
    """
  end

  attr :name, :string, required: true
  slot :inner_block, doc: "its state"

  @doc """
  A thing's name with its state beside it. The name keeps at least half the
  width: a state too long to sit beside it goes to a line of its own.
  """
  def heading(assigns) do
    ~H"""
    <span class="flex flex-wrap items-center gap-x-3">
      <span class="min-w-0 grow basis-1/2 truncate text-lead font-semibold">{@name}</span>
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

  attr :facts, :list, required: true, doc: "`{label, value}`; one with no value is left out"
  attr :rest, :global

  @doc "What a thing is, as labels and values in a box."
  def facts(assigns) do
    ~H"""
    <dl class={box_class()} {@rest}>
      <div
        :for={{label, value} <- @facts}
        :if={value not in [nil, ""]}
        class="flex gap-3 px-3 py-2 text-body"
      >
        <dt class={["w-24 flex-none", quiet_class()]}>{label}</dt>
        <dd class="min-w-0 flex-1">{value}</dd>
      </div>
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

  @doc "Code, a command or what one printed, in mono, wrapping rather than running off."
  def code(assigns) do
    ~H"""
    <pre
      class={[
        "whitespace-pre-wrap break-words font-mono text-meta",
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

  @doc "An annunciator: one figure under its placard, lit in its state's colour when it says something."
  def annunciator(assigns) do
    ~H"""
    <dl class={["flex min-w-0 overflow-hidden rounded-lg", surface_class()]}>
      <div class={["w-1 flex-none", @tone && lamp_class(@tone)]} aria-hidden="true"></div>
      <div class="min-w-0 flex-1 px-4 py-3">
        <dt class={["placard", quiet_class()]}>{@label}</dt>
        <dd class={["data text-hero font-semibold", @tone && tone_class(@tone)]}>
          {render_slot(@inner_block)}
        </dd>
        <dd :if={@note != []} class={["text-meta", quiet_class()]}>{render_slot(@note)}</dd>
        <dd :if={@foot != []} class="pt-3">{render_slot(@foot)}</dd>
      </div>
    </dl>
    """
  end

  attr :window, :map, required: true

  @doc "One limit window of an account: how full, and when it starts again."
  def meter(assigns) do
    ~H"""
    <div>
      <p class="flex items-baseline gap-3 text-meta">
        <span class="min-w-0 flex-1 truncate">{window_name(@window.name)}</span>
        <span class={["data whitespace-nowrap", quiet_class()]}>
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
      window[:status] == "rejected" or used >= 1 -> lamp_class(:bad)
      used >= Loopyard.Fleet.low() -> lamp_class(:warn)
      true -> lamp_class(:good)
    end
  end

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
end
