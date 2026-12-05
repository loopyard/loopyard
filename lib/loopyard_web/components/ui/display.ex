defmodule LoopyardWeb.UI.Display do
  @moduledoc """
  How things are shown on a page: tiles and strips in a grid, a box of rows,
  label and value facts, a block of code, a lit figure, a limit's gauge. Each
  owns its surface, its words' tones and its spacing inside; the page says
  only what goes in it.
  """
  use Phoenix.Component
  use LoopyardWeb, :verified_routes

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
  attr :tone, :atom, default: nil, doc: "its state, for callers that word it"
  slot :state, doc: "beside the title"
  slot :line, doc: "a quiet line under the title; each its own"
  slot :inner_block, doc: "under the lines: a meter, a longer note"
  slot :foot, doc: "at the bottom: links of their own, such as chips"

  @doc """
  One tile of a grid: a thing's name and state, what is said about it, and a
  link to its page. The name is the link and the whole tile with it, so what
  is in the foot can link somewhere else.
  """
  def tile(assigns) do
    ~H"""
    <li
      class={["relative flex min-w-0 flex-col overflow-hidden rounded-lg p-4", surface_link_class()]}
      id={@id}
    >
      <.heading name={@title} to={@to}>{render_slot(@state)}</.heading>
      <p
        :for={line <- @line}
        class={["flex min-w-0 items-center gap-2 pt-1 text-meta", quiet_class()]}
      >
        {render_slot(line)}
      </p>
      <div :if={@inner_block != []} class="space-y-3 pt-3">{render_slot(@inner_block)}</div>
      <%!-- Positioned, so it sits over the name's link, which covers the tile. --%>
      <div :if={@foot != []} class="relative mt-auto flex flex-wrap gap-1.5 pt-4">
        {render_slot(@foot)}
      </div>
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
  what it is doing, and its particulars in one line.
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

  attr :to, :string,
    default: nil,
    doc: "the name is a link that covers the positioned box it is in"

  slot :inner_block, doc: "its state"

  @doc """
  A thing's name with its state beside it. The name keeps at least half the
  width: a state too long to sit beside it goes to a line of its own.
  """
  def heading(assigns) do
    ~H"""
    <span class="flex flex-wrap items-center gap-x-3">
      <.link
        :if={@to}
        navigate={@to}
        class="focus-ring min-w-0 grow basis-1/2 truncate text-lead font-semibold after:absolute after:inset-0"
      >
        {@name}
      </.link>
      <span :if={!@to} class="min-w-0 grow basis-1/2 truncate text-lead font-semibold">{@name}</span>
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

  attr :id, :string, default: nil
  slot :inner_block, required: true

  @doc "A row of annunciators: two across on a phone, four on a wide screen."
  def figures(assigns) do
    ~H"""
    <div id={@id} class="grid grid-cols-2 gap-3 lg:grid-cols-4">{render_slot(@inner_block)}</div>
    """
  end

  attr :used, :any, required: true, doc: "how full, 0 to 1; nil leaves the track empty"
  attr :tone, :atom, default: nil, doc: "the fill's state; none, the ink of a plain amount"
  attr :label, :string, required: true, doc: "what it measures, for a reader"
  attr :class, :any, default: nil, doc: "where it sits: margin only"

  @doc "A gauge: a bar marked in tenths, filled as far as a thing is full."
  def gauge(assigns) do
    ~H"""
    <div
      class={["gauge h-1.5 overflow-hidden bg-black/10 dark:bg-white/15", @class]}
      role="meter"
      aria-label={@label}
      aria-valuemin="0"
      aria-valuemax="100"
      aria-valuenow={@used && percent(@used)}
    >
      <div :if={@used} class={["h-full", fill_class(@tone)]} style={"width: #{percent(@used)}%"}>
      </div>
    </div>
    """
  end

  defp fill_class(nil), do: "bg-neutral-500 dark:bg-neutral-400"
  defp fill_class(tone), do: lamp_class(tone)

  attr :label, :string, required: true
  attr :value, :string, default: nil, doc: "the figure, at the end of the line"
  attr :used, :any, default: nil, doc: "how full, 0 to 1, for a gauge under the line"
  attr :tone, :atom, default: nil, doc: "the gauge's state"
  slot :inner_block, doc: "another bar in place of the gauge"

  @doc "A reading: what is measured and its figure on a line, and its gauge under it."
  def reading(assigns) do
    ~H"""
    <div>
      <p class="flex items-baseline gap-3 text-meta">
        <span class="min-w-0 flex-1 truncate">{@label}</span>
        <span :if={@value} class={["data whitespace-nowrap", quiet_class()]}>{@value}</span>
      </p>
      <.gauge :if={@used} used={@used} tone={@tone} label={@label} class="mt-1.5" />
      <div :if={@inner_block != []} class="mt-1.5">{render_slot(@inner_block)}</div>
    </div>
    """
  end

  attr :window, :map, required: true

  @doc "One limit window of an account: how full, and when it starts again."
  def meter(assigns) do
    ~H"""
    <.reading
      label={window_name(@window.name)}
      value={"#{percent(@window.used)}%" <> if(until(@window.resets_at), do: " · resets " <> until(@window.resets_at), else: "")}
      used={@window.used}
      tone={window_tone(@window)}
    />
    """
  end

  defp window_tone(%{used: used} = window) do
    cond do
      window[:status] == "rejected" or used >= 1 -> :bad
      used >= Loopyard.Fleet.low() -> :warn
      true -> :good
    end
  end

  attr :items, :list, required: true, doc: "`{label, value}`, up to three"

  @doc "Figures side by side, each under its placard."
  def readouts(assigns) do
    ~H"""
    <dl class="grid grid-cols-3 gap-x-3">
      <div :for={{label, value} <- @items} class="min-w-0">
        <dt class={["placard break-words", quiet_class()]}>{label}</dt>
        <dd class="data truncate text-body">{value}</dd>
      </div>
    </dl>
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
      title={@label}
      class={[
        "focus-ring inline-flex min-h-11 min-w-0 max-w-full items-center gap-2 rounded px-2.5 text-meta md:min-h-8",
        inset_class(),
        "hover:bg-black/10 dark:hover:bg-white/15"
      ]}
    >
      <span class={["h-2 w-2 flex-none rounded-full", lamp_class(@tone)]} aria-hidden="true"></span>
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
        class="flex h-3 gap-0.5 overflow-hidden rounded-sm bg-black/10 dark:bg-white/15"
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
          class={["h-full", fill_class(nil)]}
          style={"width: #{share(@other, @whole)}%"}
          title={"Everything else · #{memory(@other)}"}
        >
        </div>
      </div>
      <.rows :if={@legend and (@shown != [] or @other > 0)} class="mt-3">
        <.row :for={part <- @shown} navigate={part.to}>
          <:icon><.swatch class={lamp_class(part.tone)} /></:icon>
          <span class="font-medium">{part.label}</span>
          <span :if={part[:note] not in [nil, ""]} class={quiet_class()}>&nbsp; {part.note}</span>
          <:trail><span class="data">{memory(part.kb)}</span></:trail>
        </.row>
        <.row :if={@other > 0}>
          <:icon><.swatch class={fill_class(nil)} /></:icon>
          <span class={soft_class()}>Everything else on the machine</span>
          <:trail><span class="data">{memory(@other)}</span></:trail>
        </.row>
        <.row :if={@free && @free > 0}>
          <:icon><.swatch class="bg-black/10 dark:bg-white/15" /></:icon>
          <span class={soft_class()}>Free</span>
          <:trail><span class="data">{memory(@free)}</span></:trail>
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
  Agents as a board: a card each on a phone, two across on a tablet, and on a
  wide screen one line each on columns that line up from line to line. Each
  says the agent's name and folder, its state, how full its context is, what
  its process takes beside the largest on the board, what it spent in 24
  hours, and its account and machine. The name opens the agent, and the
  whole line with it; the process opens the process's page, the account and
  the machine their own.
  """
  def board(assigns) do
    biggest =
      assigns.rows
      |> Enum.map(&(Loopyard.Fleet.footprint(&1.proc) || 0))
      |> Enum.max(fn -> 0 end)

    assigns = assign(assigns, biggest: biggest)

    ~H"""
    <div>
      <div
        class={["placard hidden grid-cols-12 gap-x-4 px-4 pb-1.5 2xl:grid", quiet_class()]}
        aria-hidden="true"
      >
        <span class="col-span-3">Agent</span>
        <span class="col-span-2">State</span>
        <span class="col-span-2 text-right">Context</span>
        <span class="col-span-2 text-right">Process</span>
        <span class="col-span-2">{if @accounts != [], do: "Account · machine", else: "Machine"}</span>
        <span class="text-right">Spent 24 h</span>
      </div>
      <ul class="grid gap-2 lg:grid-cols-2 2xl:grid-cols-1 2xl:gap-px">
        <.board_row
          :for={row <- @rows}
          id={@prefix <> row.agent.id}
          row={row}
          at={@at}
          biggest={@biggest}
          account={Enum.find(@accounts, &(&1.account.id == row.agent.account_id))}
          accounts?={@accounts != []}
          machine={Enum.find(@machines, &(&1.machine.id == row.agent.machine_id))}
        />
      </ul>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :row, :map, required: true
  attr :at, :integer, required: true
  attr :biggest, :integer, required: true
  attr :account, :map, default: nil
  attr :accounts?, :boolean, required: true
  attr :machine, :map, default: nil

  defp board_row(assigns) do
    row = assigns.row
    {word, tone} = status_words(row.status)
    {pword, ptone} = process_state(Map.put(row, :fleet_at, assigns.at))
    kb = Loopyard.Fleet.footprint(row.proc)
    used = context_used(row.meter)

    assigns =
      assign(assigns,
        word: word,
        tone: tone,
        pword: pword,
        ptone: ptone,
        kb: kb,
        share: kb && assigns.biggest > 0 && kb / assigns.biggest,
        used: used,
        about:
          [ago(row.status.at), row.going > 0 && "#{row.going} inside"]
          |> Enum.filter(& &1)
          |> Enum.join(" · "),
        size: [child_processes(row.proc || %{}), cpu(row.proc || %{})] |> Enum.filter(& &1)
      )

    ~H"""
    <li
      id={@id}
      class={[
        "relative grid min-w-0 grid-cols-2 content-start gap-x-4 gap-y-3 overflow-hidden rounded-lg px-4 py-3",
        "2xl:grid-cols-12 2xl:items-center 2xl:rounded-none 2xl:first:rounded-t-lg 2xl:last:rounded-b-lg",
        surface_link_class()
      ]}
    >
      <div class="col-span-2 min-w-0 2xl:col-span-3">
        <%!-- Covers the line, so the whole of it opens the agent; the links
        after it are positioned and sit over it. --%>
        <.link
          navigate={~p"/agents/#{@row.agent.id}"}
          class="focus-ring block truncate text-lead font-semibold after:absolute after:inset-0"
        >
          {@row.agent.name}
        </.link>
        <p class={["data truncate text-meta", quiet_class()]}>{short_folder(@row.agent.folder)}</p>
      </div>
      <div class="min-w-0 2xl:col-span-2">
        <p class={["placard flex min-w-0 items-center gap-1.5", tone_class(@tone)]}>
          <Brand.mark :if={@tone == :live} class="h-4 w-4 flex-none" animated />
          <span
            :if={@tone != :live}
            class="h-2 w-2 flex-none rounded-full bg-current"
            aria-hidden="true"
          ></span>
          <span class="min-w-0 break-words">{@word}</span>
        </p>
        <p :if={@about != ""} class={["truncate text-meta", quiet_class()]}>{@about}</p>
      </div>
      <div class="min-w-0 2xl:order-last">
        <.board_figure label="Spent" value={money(@row.spent.day)} />
        <p class={["truncate text-right text-meta", quiet_class()]}>
          <span class="2xl:hidden">in 24 h ·</span> {count(@row.spent.tokens)} tokens
        </p>
      </div>
      <div class="min-w-0 2xl:col-span-2">
        <.board_figure label="Context" value={@used && "#{percent(@used)}%"} />
        <.gauge used={@used} tone={@used && busy_tone(@used)} label="Context" class="mt-1.5" />
        <p class={["truncate pt-1 text-meta", quiet_class()]}>{model_name(@row.model)}</p>
      </div>
      <.link
        navigate={~p"/agents/#{@row.agent.id}/process"}
        class="focus-ring relative block min-w-0 rounded hover:underline 2xl:col-span-2"
      >
        <.board_figure label="Process" value={memory(@kb)} />
        <.gauge used={@share} label="Memory, beside the largest here" class="mt-1.5" />
        <p class="break-words pt-1 text-meta">
          <span class={tone_class(@ptone)}>{@pword}</span><span
            :for={bit <- @size}
            class={quiet_class()}
          > · {bit}</span>
        </p>
      </.link>
      <div class="col-span-2 flex min-w-0 flex-wrap gap-x-4 2xl:col-span-2 2xl:block">
        <.link
          :if={@account}
          navigate={~p"/accounts/#{@account.account.id}"}
          class="focus-ring relative flex min-h-11 min-w-0 items-center gap-2 text-body hover:underline md:min-h-0"
        >
          <span
            :if={@account.state in [:out, :low]}
            class={[
              "h-2 w-2 flex-none rounded-full",
              lamp_class(elem(account_state(@account.state), 1))
            ]}
            title={elem(account_state(@account.state), 0)}
          ></span>
          <span class="truncate">{@account.account.name}</span>
        </.link>
        <p
          :if={@accounts? and !@account}
          class={["flex min-h-11 items-center text-body md:min-h-0", quiet_class()]}
        >
          No account
        </p>
        <.link
          :if={@machine}
          navigate={~p"/machines/#{@machine.machine.id}"}
          class={[
            "focus-ring relative flex min-h-11 min-w-0 items-center text-meta hover:underline md:min-h-0",
            quiet_class()
          ]}
        >
          <span class="truncate">{@machine.machine.name}</span>
        </.link>
      </div>
    </li>
    """
  end

  attr :label, :string, required: true
  attr :value, :string, default: nil

  # A figure in a board's line: its placard where the line is a card, the
  # column's heading where it is a row; the figure at the end.
  defp board_figure(assigns) do
    ~H"""
    <p class="flex min-w-0 flex-wrap items-baseline justify-between gap-x-2">
      <span class={["placard 2xl:sr-only", quiet_class()]}>{@label}</span>
      <span class="data ml-auto text-body font-medium">{@value || "–"}</span>
    </p>
    """
  end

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
    <.tile id={@id} to={~p"/accounts/#{@row.account.id}"} title={@row.account.name} tone={@tone}>
      <:state><.state label={@word} tone={@tone} /></:state>
      <:line>
        {[@row.account.login, agents(@row.agents)] |> Enum.filter(& &1) |> Enum.join(" · ")}
      </:line>
      <.note :if={@row.windows == []} small quiet>
        No usage reported yet. It shows after an agent's first turn on this account.
      </.note>
      <.meter :for={window <- @row.windows} window={window} />
      <.readouts items={[
        {"Spent 24 h", money(@row.spent.day)},
        {"Spent 7 days", money(@row.spent.week)},
        {"Working", if(@row.agents == 0, do: "None", else: "#{@row.working} of #{@row.agents}")}
      ]} />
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
      tone={if @m.attached, do: :good, else: :bad}
    >
      <:state><.attached m={@m} /></:state>
      <:line>
        {[
          @m.machine.local && "This machine",
          @m.attached && machine_kind(@m.facts),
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
        <span class="min-w-0 truncate">
          Folders agents may use: <span class="font-mono">{Enum.join(@folders, ", ")}</span>
        </span>
      </:line>
      <:line :if={!@folders and @m.attached}>{machine_folders_unknown()}</:line>
      <.load_reading :if={@m.attached and @use.load} use={@use} />
      <.memory_reading :if={@m.attached and @m.vitals} use={@use} legend={false} />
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
          @m.outdated -> "Needs updating"
          true -> "Offline"
        end
      }
      tone={if @m.attached, do: :good, else: :bad}
    />
    """
  end

  attr :use, :map, required: true, doc: "`Loopyard.Fleet.machine/2`"

  @doc "A machine's load against its cores, as a reading."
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
      tone={@use.cores && busy_tone(@use.load / @use.cores)}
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
end
