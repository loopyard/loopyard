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

  attr :move, :map, required: true, doc: "as `Loopyard.Agents.view/1` gives it (`move`)"
  attr :id, :string, default: "move-steps"

  @doc """
  The steps of a move, numbered, one line each: done ones ticked with how
  long they took, the one happening now with its figures, a failed one
  saying so. What can still be done about it is under them.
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
      <p :if={@move[:waiting]} id="move-waiting" role="status" class="pt-mid text-body">
        {@move[:waiting]}
      </p>
      <ol class="space-y-near pt-mid">
        <li
          :for={step <- @move.steps}
          :if={step.state != :skipped or step.detail}
          data-step={step.id}
          data-state={step.state}
          aria-current={step.state == :live && "step"}
          class="grid grid-cols-[1.75rem_minmax(0,1fr)_auto] items-baseline gap-x-near"
        >
          <span class={[
            "flex size-7 items-center justify-center self-start rounded-full text-meta font-semibold",
            step.state == :done && [lamp_class(:good), "text-white"],
            step.state == :live && "bg-neutral-900 text-white dark:bg-white dark:text-neutral-900",
            step.state == :failed && [lamp_class(:bad), "text-white"],
            step.state in [:todo, :skipped] &&
              ["ring-1 ring-black/15 dark:ring-white/20", faint_class()]
          ]}>
            <.line_icon :if={step.state == :done} name={:check} class="size-3.5" weight="3" />
            <span :if={step.state != :done}>{step.n}</span>
          </span>
          <span class={["min-w-0", step.state in [:todo, :skipped] && quiet_class()]}>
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
          <span class={["text-meta tabular-nums", quiet_class()]}>{took(step)}</span>
        </li>
      </ol>
      <p
        :if={match?({:failed, _}, @move.outcome)}
        role="status"
        class="pt-mid text-body"
      >
        {elem(@move.outcome, 1)}
      </p>
      <p :if={@move[:cancelling]} class={["pt-mid text-meta", quiet_class()]}>
        Cancelling: what was sent is being taken away again.
      </p>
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

  defp outcome(%{outcome: :going}), do: "going"
  defp outcome(%{outcome: :done}), do: "done"
  defp outcome(_move), do: "failed"

  defp heading(%{waiting: waiting} = move) when is_binary(waiting),
    do: "Waiting to move to #{move.to_name}"

  defp heading(%{outcome: :going} = move), do: "Moving to #{move.to_name}"
  defp heading(%{outcome: :done} = move), do: "Continued on #{move.to_name}"
  defp heading(move), do: "Not moved to #{move.to_name}"

  defp took(%{state: :done, took: ms}) when is_integer(ms), do: span(ms)
  defp took(_step), do: nil

  @doc "A stretch of time in words: `4 s`, `2 min 5 s`."
  def span(ms) when ms < 1_000, do: "under 1 s"
  def span(ms) when ms < 60_000, do: "#{div(ms, 1000)} s"
  def span(ms), do: "#{div(ms, 60_000)} min #{rem(div(ms, 1000), 60)} s"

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
