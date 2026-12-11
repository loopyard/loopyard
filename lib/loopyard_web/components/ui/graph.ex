defmodule LoopyardWeb.UI.Graph do
  @moduledoc """
  The small graphs, one set for the whole app: a fill (how much of a thing
  is used, one rounded bar) and a spark (readings over time, bars side by
  side a hair apart, filling whatever width they are given). Both come in
  the brand's ink and are drawn one of two ways:

    * `look={:calm}`, where a person is at work (an agent's page): grey,
      and in colour only under a pointer resting on the graph or on the row
      it is in (`graph-host`). A graph whose `tone` is exceptional (`:warn`,
      `:bad`) is in its colour always: that is what colour is for.
    * `look={:vivid}`, where a person looks over many things at once (the
      rail, the accounts): in colour, and nothing changes under a pointer.
    * `look={:still}`, a spark of what has stopped: grey, so colour is left
      to what is going now.

  The heights and fills are the server's; nothing here moves on its own.
  """
  use Phoenix.Component

  import LoopyardWeb.UI.Look, only: [lamp_class: 1]

  @exceptional [:warn, :bad]

  attr :used, :any, required: true, doc: "how full, 0 to 1; nil leaves the track empty"
  attr :tone, :atom, default: nil, doc: "only when exceptional: `:warn` or `:bad`"
  attr :look, :atom, default: :calm, values: [:calm, :vivid]
  attr :label, :string, required: true, doc: "what it measures, for a reader"
  attr :class, :any, default: nil, doc: "where it sits and how wide: never its look"
  attr :rest, :global

  @doc "How much of a thing is used: one rounded bar on its track."
  def fill(assigns) do
    assigns = assign(assigns, percent: assigns.used && round(min(max(assigns.used, 0), 1) * 100))

    ~H"""
    <span
      class={[
        "block h-1.5 overflow-hidden rounded-full bg-black/10 dark:bg-white/15",
        calm(@look, @tone),
        @class
      ]}
      role="meter"
      aria-label={@label}
      aria-valuemin="0"
      aria-valuemax="100"
      aria-valuenow={@percent}
      {@rest}
    >
      <span
        :if={@percent && @percent > 0}
        class={["block h-full min-w-1.5 rounded-full", ink(@tone, @look)]}
        style={"width: #{@percent}%"}
      ></span>
    </span>
    """
  end

  attr :bars, :list,
    required: true,
    doc: "heights 0 to 1, oldest first; or `%{h: 0 to 1, title: words}` to name each"

  attr :tone, :atom, default: nil, doc: "only when exceptional: `:warn` or `:bad`"
  attr :look, :atom, default: :calm, values: [:calm, :vivid, :still]

  attr :live, :boolean,
    default: false,
    doc: "the newest bar breathes, never too low to see: it is still going"

  attr :label, :string, default: nil, doc: "what it shows, for a reader; none: it is decoration"
  attr :class, :any, default: "h-4 w-full", doc: "its size: never its look"
  attr :rest, :global

  @doc """
  Readings over time, newest at the left: a bar each, side by side a hair apart, as many as are
  given across whatever width there is, each rising from the baseline as
  far as its reading. A bar with nothing is a stub in the track's shade.
  """
  def spark(assigns) do
    # Given oldest first, drawn newest first: a spark stands beside words,
    # and what is happening now reads first, beside them, the past trailing
    # off to the right.
    bars =
      assigns.bars
      |> Enum.map(fn b -> if is_map(b), do: b, else: %{h: b, title: nil} end)
      |> Enum.reverse()

    assigns = assign(assigns, bars: bars, count: length(bars))

    ~H"""
    <span
      class={["flex items-end gap-px", calm(@look, @tone), @class]}
      role={@label && "img"}
      aria-label={@label}
      aria-hidden={!@label && "true"}
      {@rest}
    >
      <span
        :for={{bar, i} <- Enum.with_index(@bars)}
        title={bar.title}
        class={[
          "min-w-0 flex-1 rounded-[1px]",
          if((bar.h || 0) > 0 or (@live and i == 0),
            do: ink(@tone, @look),
            else: "bg-black/10 dark:bg-white/15"
          ),
          (@live and i == 0) && "activity-now"
        ]}
        style={"height: max(#{if @live and i == 0, do: "30%", else: "2px"}, #{Float.round(min(max((bar.h || 0) * 1.0, 0.0), 1.0) * 100, 1)}%)"}
      ></span>
    </span>
    """
  end

  # The brand's ink, or the exception's colour.
  defp ink(tone, _look) when tone in @exceptional, do: lamp_class(tone)
  defp ink(_tone, :still), do: "bg-neutral-400 dark:bg-neutral-500"
  defp ink(_tone, _look), do: lamp_class(:live)

  # Calm is grey until a pointer rests on it (app.css `.graph-calm`); an
  # exception is never greyed.
  defp calm(:calm, tone) when tone not in @exceptional, do: "graph-calm"
  defp calm(_look, _tone), do: nil
end
