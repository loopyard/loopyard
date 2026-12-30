defmodule LoopyardWeb.UI.Look do
  @moduledoc """
  The few tones everything is drawn in, each said once. Tone separates, lines
  do not: a surface is a fill, a quiet word is a grey, and colour means state
  and nothing else (see docs/loopyard-v2.md, "The look is a panel of
  instruments").
  """
  use Phoenix.Component

  # --- fills ---

  @doc "The fill of anything that stands on the page: a tile, a box of rows, a tool row."
  def surface_class, do: "bg-black/[.04] dark:bg-white/[.07]"

  @doc """
  A card laid on the page: the page's own white lifted by a fine edge and a
  soft shadow, for what is read one after another in a conversation.
  """
  def card_class,
    do:
      "rounded-lg bg-white shadow-sm ring-1 ring-black/10 dark:bg-brand-ink-raised dark:shadow-none dark:ring-white/10"

  @doc "A surface that is pressed: the same fill, a little deeper under the pointer."
  def surface_link_class,
    do: "bg-black/[.04] hover:bg-black/[.07] dark:bg-white/[.07] dark:hover:bg-white/10"

  @doc "A box of rows: a surface with its corners, holding rows that reach its edges."
  def box_class, do: "overflow-hidden rounded-lg bg-black/[.04] dark:bg-white/[.07]"

  @doc "A card that asks a person for something: the ask tone as a wash, never a border."
  def ask_class, do: "rounded-xl bg-brand-flame/10 p-mid dark:bg-brand-flame-bright/10"

  @doc "The deeper fill of what is set into a surface or the page: an input, a code block, a plain button."
  def inset_class, do: "bg-black/5 dark:bg-white/10"

  @doc "What a row on a surface, or on the page, does under the pointer."
  def hover_class, do: "hover:bg-black/5 dark:hover:bg-white/10"

  @doc """
  A row in a list in either column, that leads somewhere or is chosen:
  the agents on the left, the models and efforts on the right. The one
  chosen (or open) is filled; the rest are filled only under the pointer.
  """
  def list_row_class(on, size \\ :row) do
    [
      "focus-ring flex items-center rounded-lg px-mid text-left text-body",
      # A row of two lines (an agent) is a fingertip tall; a row of one
      # word in a short list chosen from (a model, an effort) is a line
      # tall, or it read loose beside the agents (Brad, 2026-12-21).
      if(size == :line, do: "min-h-8 py-px", else: "min-h-11 py-minor"),
      if(on, do: "bg-black/10 dark:bg-white/15", else: hover_class())
    ]
  end

  @doc """
  A round button the size of a fingertip, one of a few kinds:

    * `:plain` — a sign alone, unfilled: attach, dictate
    * `:go` — the one thing to do now, filled in the interactive colour: Send
    * `:raised` — a white chip that sits above the page
    * `:stop` — a soft red while there is something to stop, bright under
      the pointer: press it and it all stops
    * `:idle` — the same button with nothing to stop: grey, still
    * `:ink` — a neutral button for returning to the latest
    * `:dark` — a dark chip over the conversation
  """
  def round_class(kind) do
    [
      "focus-ring inline-flex h-11 w-11 flex-none items-center justify-center rounded-full transition-colors",
      round_kind(kind)
    ]
  end

  defp round_kind(:plain), do: [quiet_class(), hover_class()]
  defp round_kind(:go), do: "bg-brand-iris text-white hover:bg-brand-iris-deep"

  defp round_kind(:raised),
    do:
      "bg-white shadow-sm ring-1 ring-black/10 hover:bg-neutral-50 dark:bg-white/10 dark:ring-white/15 dark:hover:bg-white/15"

  defp round_kind(:stop),
    do:
      "bg-brand-rose/15 text-brand-rose hover:bg-brand-rose hover:text-white dark:bg-brand-rose-bright/20 dark:text-brand-rose-bright dark:hover:bg-brand-rose-bright dark:hover:text-brand-ink"

  defp round_kind(:idle),
    do: "bg-neutral-200 text-white dark:bg-white/10 dark:text-brand-ink"

  defp round_kind(:ink), do: floating_action(:raised)

  defp round_kind(:dark),
    do:
      "bg-brand-slate text-white hover:bg-brand-slate/90 dark:bg-white/15 dark:hover:bg-white/25"

  @doc "Neutral actions over scrolling content, with a lighter fill inside the composer."
  def floating_action(depth) do
    [
      "bg-brand-ink text-brand-paper hover:bg-neutral-800 dark:text-neutral-100 dark:ring-1 dark:ring-inset dark:ring-white/10",
      case depth do
        :raised -> "dark:bg-neutral-700 dark:hover:bg-neutral-600"
        :base -> "dark:bg-neutral-800 dark:hover:bg-neutral-700"
      end
    ]
  end

  # --- words ---

  @doc "Quiet words: what is said about a thing, under or beside it."
  def quiet_class, do: "text-neutral-500 dark:text-neutral-400"

  @doc "Soft words: a sentence that explains, a step back from what it is about."
  def soft_class, do: "text-neutral-600 dark:text-neutral-300"

  @doc "The faintest mark: a chevron or a separator, there to be seen past."
  def faint_class, do: "text-neutral-400"

  @doc "The colour a state is said in."
  def tone_class(:live), do: "text-brand-iris dark:text-brand-iris-bright"
  def tone_class(:ask), do: "text-brand-flame dark:text-brand-flame-bright"
  def tone_class(:good), do: "text-brand-moss dark:text-brand-moss-bright"
  def tone_class(:warn), do: "text-brand-amber dark:text-brand-amber-bright"
  def tone_class(:bad), do: "text-brand-rose dark:text-brand-rose-bright"
  def tone_class(_), do: quiet_class()

  @doc """
  A tone only when it is the exception (a warning, trouble, a question):
  otherwise none, and the thing stays calm. Colour is for the exceptional.
  """
  def exceptional(tone) when tone in [:warn, :bad, :ask], do: tone
  def exceptional(_tone), do: nil

  @doc "A quota is a warning even when spent. Missing readings stay quiet."
  def quota_tone(used) when is_number(used) and used >= 0.9, do: :warn
  def quota_tone(_), do: nil

  def window_alarm(%{status: "rejected"}), do: :warn
  def window_alarm(%{used: used}), do: quota_tone(used)

  @doc "A state's colour as a lamp: a filled mark, not words."
  def lamp_class(:live), do: "bg-brand-iris dark:bg-brand-iris-bright"
  def lamp_class(:ask), do: "bg-brand-flame dark:bg-brand-flame-bright"
  def lamp_class(:good), do: "bg-brand-moss dark:bg-brand-moss-bright"
  def lamp_class(:warn), do: "bg-brand-amber dark:bg-brand-amber-bright"
  def lamp_class(:bad), do: "bg-brand-rose dark:bg-brand-rose-bright"
  def lamp_class(_), do: "bg-neutral-300 dark:bg-neutral-600"

  attr :tone, :atom, default: nil
  attr :label, :string, default: nil, doc: "the state in words, for a reader"

  @doc "A state as a lamp: a dot in its colour."
  def lamp(assigns) do
    ~H"""
    <span class={["h-2 w-2 flex-none rounded-full", lamp_class(@tone)]} aria-hidden="true"></span>
    <span :if={@label} class="sr-only">{@label}</span>
    """
  end

  attr :small, :boolean, default: false, doc: "the size of a label, for help beside a control"
  attr :quiet, :boolean, default: false, doc: "said about something rather than explaining it"
  attr :class, :any, default: nil, doc: "where it sits: padding only"
  attr :rest, :global
  slot :inner_block, required: true

  @doc "A sentence on the page that explains, or says there is nothing yet."
  def note(assigns) do
    ~H"""
    <p
      class={[
        if(@small, do: "text-meta", else: "text-body"),
        if(@quiet, do: quiet_class(), else: soft_class()),
        @class
      ]}
      {@rest}
    >
      {render_slot(@inner_block)}
    </p>
    """
  end

  attr :class, :any, default: nil, doc: "where it sits: padding only"
  attr :rest, :global
  slot :inner_block, required: true

  @doc "What went wrong, in a sentence, read out as it appears."
  def alert(assigns) do
    ~H"""
    <p role="alert" class={["text-body", tone_class(:bad), @class]} {@rest}>
      {render_slot(@inner_block)}
    </p>
    """
  end

  attr :rest, :global, include: ~w(navigate patch href target rel)
  slot :inner_block, required: true

  @doc "A link inside a sentence."
  def text_link(assigns) do
    ~H"""
    <.link class="text-brand-iris underline dark:text-brand-iris-bright" {@rest}>
      {render_slot(@inner_block)}
    </.link>
    """
  end

  attr :class, :any, default: nil
  attr :rest, :global, include: ~w(navigate)
  slot :inner_block, required: true

  @doc """
  A thing named in a line of words (a person, a machine, an agent) that has
  a page of its own: the line's own ink, underlined faintly, so the line
  still reads as a line; opened as a page pushed on, as every list's are.
  """
  def name_link(assigns) do
    ~H"""
    <.link
      data-shell="push"
      class={[
        "focus-ring rounded-sm underline decoration-current/30 underline-offset-2 hover:decoration-current",
        @class
      ]}
      {@rest}
    >{render_slot(@inner_block)}</.link>
    """
  end

  # --- states ---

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

  @doc "A state: its lamp and its word, in the label voice and the state's colour."
  def state(assigns) do
    ~H"""
    <span
      title={@lamp && @label}
      class={[
        "inline-flex min-w-0 items-center gap-minor text-meta",
        tone_class(@tone)
      ]}
    >
      <Brand.mark :if={@tone == :live} class="h-4 w-4" animated />
      <span :if={@tone != :live} class="h-2 w-2 rounded-full bg-current" aria-hidden="true"></span>
      <span class={@lamp && "sr-only"}>{@label}</span>
    </span>
    """
  end

  @doc "How an agent stands: the word and its tone."
  def status_words(status, account \\ nil)
  def status_words(%{online: false, settling: true}, _), do: {"Reconnecting", :quiet}
  def status_words(%{online: false}, _), do: {"Machine offline", :bad}
  def status_words(%{moving: to}, _) when is_binary(to), do: {"Moving account", :warn}
  def status_words(%{waiting: true}, _), do: {"Needs you", :ask}
  # Held still while its machine is brought up to date (`Loopyard.Updates`).
  def status_words(%{update: word}, _) when word in [:draining, :held, :starting],
    do: {"Updating", :quiet}

  # An error stopped it: its account's sign-in no longer works, or what it
  # was doing failed. Red is for these alone, and the agent's page has the
  # way on for each. One with something left going says that instead.
  def status_words(%{phase: phase} = status, account) when phase in [:idle, :ready] do
    going? = phase == :ready and (going_words(status) || (status[:background] || 0) > 0)
    word = if status[:signed_out], do: "Can't sign in", else: status[:trouble]
    if word && !going?, do: {word, :bad}, else: standing(status, account)
  end

  def status_words(status, account), do: standing(status, account)

  # A limit pauses work until reset. Keep its label alongside idle agents.
  defp standing(%{resumes_in: min} = status, _) when is_integer(min) do
    case status[:limited] do
      %{} = limit -> {limit_words(limit) <> " · goes on in " <> wait_left(min), :quiet}
      _ -> {"Goes on in " <> wait_left(min), :quiet}
    end
  end

  defp standing(%{limited: %{} = limit}, _), do: {limit_words(limit), :quiet}

  defp standing(%{phase: :working} = status, _),
    do: {join_going("Working", going_words(status)), :live}

  defp standing(%{phase: :starting, installing: cli}, _) when is_binary(cli),
    do: {"Installing " <> cli, :live}

  defp standing(%{phase: :starting}, _), do: {"Starting", :live}
  defp standing(%{phase: :stopping}, _), do: {"Stopping", :warn}

  # Left running after its turn: what, counted ("2 sub-agents · 5 commands").
  defp standing(%{phase: :ready} = status, account) do
    cond do
      going = going_words(status) -> {going, :live}
      (status[:background] || 0) > 0 -> {"In the background", :live}
      true -> blocked(status, account) || {"Ready", :good}
    end
  end

  defp standing(%{queued: n}, _) when n > 0, do: {"Waiting to start", :warn}
  defp standing(status, account), do: blocked(status, account) || {"Idle", :quiet}

  defp blocked(%{account_block: label}, _) when is_binary(label), do: {label, :quiet}
  defp blocked(_, account), do: account_block(account)

  def account_block(nil), do: nil

  def account_block(account) do
    if Loopyard.Accounts.out?(account) and not Loopyard.Accounts.credit?(account) do
      windows = Loopyard.Accounts.windows(account)

      cond do
        Enum.any?(windows, &(&1.name == "five_hour" and &1.used >= 1)) -> {"5-hour limit", :quiet}
        Enum.any?(windows, &(&1.name == "seven_day" and &1.used >= 1)) -> {"Weekly limit", :quiet}
        true -> {"Account limit", :quiet}
      end
    end
  end

  @doc """
  Which limit stopped an agent, from Claude's own words, short enough for
  a row: "5-hour limit". When it goes on is said in its conversation.
  """
  def limit_words(limit) do
    case Regex.run(~r/hit your ([\w -]{1,30}?) limit/i, limit[:text] || "") do
      [_, which] ->
        String.capitalize(String.first(which)) <> String.slice(which, 1..-1//1) <> " limit"

      _ ->
        "Plan limit reached"
    end
  end

  @doc "Sub-agents and background commands going now, counted; nil when none."
  def going_words(status) do
    [
      plural(status[:agents] || 0, "sub-agent"),
      plural(status[:commands] || 0, "command")
    ]
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      parts -> Enum.join(parts, " · ")
    end
  end

  defp plural(0, _word), do: nil
  defp plural(1, word), do: "1 " <> word
  defp plural(n, word), do: "#{n} #{word}s"

  defp join_going(word, nil), do: word
  defp join_going(word, going), do: word <> " · " <> going

  @doc "Time left on a wait, from whole minutes: \"2h 14m\", \"3d 6h\"."
  def wait_left(min) when min < 1, do: "under a minute"
  def wait_left(min) when min < 60, do: "#{min}m"
  def wait_left(min) when min < 1440, do: "#{div(min, 60)}h #{rem(min, 60)}m"
  def wait_left(min), do: "#{div(min, 1440)}d #{div(rem(min, 1440), 60)}h"
end
