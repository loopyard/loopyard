defmodule LoopyardWeb.MoveParts do
  @moduledoc """
  The parts a move to another machine is shown with (`Loopyard.Moves`):
  its steps as they happen, and the lines of checks made before it. The
  agent's page and the page a move is set up on draw the same ones.

  Nothing here moves by itself: a step is live because the machines said
  so, and its figures are theirs (`Loopyard.Agents.Server`'s `move`).
  """
  use Phoenix.Component
  import LoopyardWeb.UI.Look
  import LoopyardWeb.UI.Display, only: [line_icon: 1]

  alias Loopyard.Moves
  alias Loopyard.Moves.Sources

  attr :move, :map, required: true, doc: "as `Loopyard.Agents.view/1` gives it (`move`)"
  attr :id, :string, default: "move-steps"
  attr :sources, :list, default: [], doc: "what the agent left (`Loopyard.Moves.Sources`)"

  @doc """
  The steps of a move, numbered, one line each: done ones ticked, those
  happening now with their figures, a failed one saying so. Several go on
  at once, so the time is that of the whole move. What can still be done
  about it is under them.
  """
  def move_steps(assigns) do
    ~H"""
    <section
      id={@id}
      data-move={outcome(@move)}
      aria-label={"Moving to " <> @move.to_name}
      class="rounded-xl bg-white p-mid dark:bg-brand-ink-raised"
    >
      <h2 class="text-body font-semibold">{heading(@move)}</h2>
      <p class={["text-meta", quiet_class()]}>
        {@move.from_name}, <span class="literal">{@move.from_path}</span>
        to {@move.to_name}, <span class="literal">{@move.to_path}</span>
      </p>
      <p :if={@move[:took]} data-took class={["text-meta tabular-nums", quiet_class()]}>
        Took {span(@move[:took])}
      </p>
      <%!-- What it is at now, and how far all of it is. --%>
      <div :if={@move[:line]} class="pt-mid">
        <p id="move-line" data-stage={@move[:stage]} role="status" class="text-body">
          {@move[:line]}
        </p>
        <%!-- Beside what is read out, which a count each second is not. --%>
        <p :if={@move[:until]} id="move-until" class={["text-meta", quiet_class()]}>
          At most
          <span
            id="move-countdown"
            phx-hook="Countdown"
            data-until={@move[:until]}
            class="tabular-nums"
          >{clock(@move[:until] - Loopyard.now())}</span>
          more, then {@move[:then]}.
        </p>
        <.how_far :if={@move[:all]} all={@move[:all]} rate={@move[:rate]} left_ms={@move[:left_ms]} />
      </div>
      <ol class="space-y-near pt-mid">
        <li
          :for={step <- @move.steps}
          data-step={step.id}
          data-state={step.state}
          aria-current={step.state == :live && "step"}
          class="grid grid-cols-[1.75rem_minmax(0,1fr)] items-baseline gap-x-near"
        >
          <span class={[
            "flex size-7 items-center justify-center self-start rounded-full text-meta font-semibold",
            step.state == :done && [lamp_class(:good), "text-white"],
            step.state == :live && "bg-neutral-900 text-white dark:bg-white dark:text-neutral-900",
            step.state == :failed && [lamp_class(:bad), "text-white"],
            step.state in [:todo, :skipped, :stopped] &&
              ["ring-1 ring-black/15 dark:ring-white/20", faint_class()]
          ]}>
            <.line_icon :if={step.state == :done} name={:check} class="size-3.5" weight="3" />
            <span :if={step.state != :done}>{step.n}</span>
          </span>
          <span class={["min-w-0", step.state in [:todo, :skipped, :stopped] && quiet_class()]}>
            <span class={["block text-body", step.state in [:live, :failed] && "font-semibold"]}>
              {step.label}
            </span>
            <span
              :if={step.detail}
              class={["block text-meta tabular-nums", quiet_class()]}
            >
              {step.detail}
            </span>
          </span>
        </li>
      </ol>
      <p
        :if={@move.outcome == :going and @move[:began]}
        class={["pt-mid text-meta tabular-nums", quiet_class()]}
      >
        Moving for
        <span id="move-elapsed" phx-hook="Elapsed" data-since={@move[:began]}>{clock(
          Loopyard.now() - @move[:began]
        )}</span>
      </p>
      <p
        :if={match?({:failed, _}, @move.outcome)}
        role="status"
        class="pt-mid text-body"
      >
        {elem(@move.outcome, 1)}
      </p>
      <%!-- What is kept where it came from, and until when. --%>
      <ul :if={@move.outcome == :done and @sources != []} class="space-y-mid pt-mid">
        <.source :for={source <- @sources} source={source} at="move" />
      </ul>
      <%!-- The one thing to press and the one that undoes are far apart. --%>
      <div :if={@move.outcome == :going} class="flex items-center justify-between gap-major pt-mid">
        <button
          :if={@move.cancel}
          type="button"
          id="move-cancel"
          phx-click="move_cancel"
          class={[
            "focus-ring inline-flex min-h-11 items-center rounded-full text-body",
            quiet_class()
          ]}
        >
          Cancel the move
        </button>
        <span :if={!@move.cancel}></span>
        <LoopyardWeb.UI.button :if={@move.hurry} id="move-hurry" phx-click="move_hurry">
          Stop now
        </LoopyardWeb.UI.button>
      </div>
      <div :if={@move.outcome != :going} class="flex justify-end pt-near">
        <button
          type="button"
          id="move-seen"
          phx-click="move_seen"
          class={[
            "focus-ring inline-flex min-h-11 items-center rounded-full text-body",
            quiet_class()
          ]}
        >
          Put away
        </button>
      </div>
    </section>
    """
  end

  attr :all, :map, required: true, doc: "`bytes` of `of`, `files` of `of_files`"
  attr :rate, :integer, default: 0
  attr :left_ms, :integer, default: nil

  @doc "How far all of a move is: a bar, and the same in figures, with how fast it goes now."
  def how_far(assigns) do
    share = min(assigns.all["bytes"] / max(assigns.all["of"], 1), 1)
    assigns = assign(assigns, pct: Float.round(share * 100.0, 1))

    ~H"""
    <div class="pt-near">
      <span
        role="progressbar"
        aria-label="How much of it is there"
        aria-valuenow={round(@pct)}
        aria-valuemin="0"
        aria-valuemax="100"
        class="block h-1.5 w-full overflow-hidden rounded-full bg-black/10 dark:bg-white/15"
      >
        <span class={["block h-full rounded-full", lamp_class(:good)]} style={"width: #{@pct}%"}></span>
      </span>
      <p data-how-far class={["pt-minor text-meta tabular-nums", quiet_class()]}>
        {how_far_words(@all, @rate, @left_ms)}
      </p>
    </div>
    """
  end

  @doc "How far a move is, in words: `40 MB of 200 MB, 12 of 300 files, 8 MB a second, about 20 s left`."
  def how_far_words(all, rate, left_ms) do
    [
      "#{Moves.size(all["bytes"])} of #{Moves.size(all["of"])}",
      "#{all["files"]} of #{all["of_files"]} files",
      if(is_integer(rate) and rate > 0, do: "#{Moves.size(rate)} a second"),
      if(is_integer(left_ms), do: "about #{span(max(left_ms, 1_000))} left")
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(", ")
  end

  attr :source, :map, required: true, doc: "an entry of `Loopyard.Moves.Sources.list/0`"
  attr :at, :string, required: true, doc: "where on the page, for its ids"
  attr :named, :boolean, default: false, doc: "say whose it was"

  @doc """
  A folder a move left behind: what becomes of it, and what can be done
  about that. Takes the events `source_keep`, `source_remove` and
  `source_forget`.
  """
  def source(assigns) do
    ~H"""
    <li id={"source-" <> @at <> "-" <> @source["id"]} data-source={@source["stage"]}>
      <p :if={@named} class="truncate text-body font-semibold">{@source["name"]}</p>
      <p class="break-words text-body">{Sources.line(@source)}</p>
      <p class={["literal break-all text-meta", quiet_class()]}>{@source["path"]}</p>
      <div class="flex flex-wrap items-center gap-x-major">
        <button
          :if={Sources.keepable?(@source)}
          type="button"
          phx-click="source_keep"
          phx-value-source={@source["id"]}
          class={source_action()}
        >
          Keep it
        </button>
        <button
          :if={Sources.removable?(@source)}
          type="button"
          phx-click="source_remove"
          phx-value-source={@source["id"]}
          class={source_action()}
        >
          Remove it now
        </button>
        <.link
          :if={Sources.movable?(@source)}
          navigate={"/agents/#{@source["agent"]}/move?to=#{@source["machine"]}"}
          data-shell="sheet"
          class={source_action()}
        >
          Move it back
        </.link>
        <button
          :if={Sources.forgettable?(@source)}
          type="button"
          phx-click="source_forget"
          phx-value-source={@source["id"]}
          class={source_action()}
        >
          Forget it
        </button>
      </div>
    </li>
    """
  end

  defp source_action,
    do: [
      "focus-ring inline-flex min-h-11 items-center rounded-full text-body underline underline-offset-4",
      hover_class()
    ]

  defp outcome(%{outcome: :going}), do: "going"
  defp outcome(%{outcome: :done}), do: "done"
  defp outcome(_move), do: "failed"

  defp heading(%{waiting: waiting} = move) when is_binary(waiting),
    do: "Waiting to move to #{move.to_name}"

  defp heading(%{cancelling: true} = move), do: "Not moving to #{move.to_name}"

  defp heading(%{outcome: :going} = move), do: "Moving to #{move.to_name}"
  defp heading(%{outcome: :done} = move), do: "Continued on #{move.to_name}"
  defp heading(move), do: "Not moved to #{move.to_name}"

  # As the hook that counts it on writes it: "12s", "4:05", "1:02:09".
  defp clock(ms) do
    s = max(div(ms, 1000), 0)
    pad = &String.pad_leading(to_string(&1), 2, "0")
    {h, m, s} = {div(s, 3600), rem(div(s, 60), 60), rem(s, 60)}

    cond do
      h > 0 -> "#{h}:#{pad.(m)}:#{pad.(s)}"
      m > 0 -> "#{m}:#{pad.(s)}"
      true -> "#{s}s"
    end
  end

  @doc "A stretch of time in words: `4 s`, `2 min 5 s`."
  def span(ms) when ms < 1_000, do: "under 1 s"
  def span(ms) when ms < 60_000, do: "#{div(ms, 1000)} s"

  def span(ms) do
    case rem(div(ms, 1000), 60) do
      0 -> "#{div(ms, 60_000)} min"
      s -> "#{div(ms, 60_000)} min #{s} s"
    end
  end

  attr :checks, :list, required: true, doc: "`Loopyard.Moves.plan/3`'s `\"checks\"`"
  attr :id, :string, default: "move-checks"

  @doc "What was looked at before a move, a line each: a tick, a plain problem, or just said."
  def move_checks(assigns) do
    ~H"""
    <ul id={@id} class="space-y-near">
      <li
        :for={check <- @checks}
        data-check={to_string(check["ok"])}
        class="grid grid-cols-[1.25rem_minmax(0,1fr)] items-baseline gap-x-near text-body"
      >
        <span class={[
          "flex size-5 items-center justify-center self-start rounded-full",
          check["ok"] == true && [lamp_class(:good), "text-white"],
          check["ok"] == false && [lamp_class(:bad), "text-white"]
        ]}>
          <.line_icon :if={check["ok"] == true} name={:check} class="size-3" weight="3" />
          <.line_icon :if={check["ok"] == false} name={:cross} class="size-2.5" weight="3.4" />
          <span :if={check["ok"] == nil} class={faint_class()} aria-hidden="true">·</span>
        </span>
        <span class={[
          "min-w-0 break-words",
          check["ok"] == false && "font-semibold",
          check["ok"] == nil && quiet_class()
        ]}>
          <span :if={check["ok"] == false} class="sr-only">Problem: </span>{check["text"]}
        </span>
      </li>
    </ul>
    """
  end
end
