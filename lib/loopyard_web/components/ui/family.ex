defmodule LoopyardWeb.UI.Family do
  @moduledoc """
  The graph of an agent's sub-agents: a family tree laid over time. The
  agent is the line along the top; each sub-agent hangs from whoever started
  it, at the moment it did, and its bar is when it worked. Bars one above
  another worked at the same time, which is what sub-agents are for.

  Colour is for what is going now and what failed; the finished ones are
  grey. The newest edge breathes only while the sub-agent it stands for is
  at work. Every state is also said in words at the end of its line.
  """
  use Phoenix.Component

  import LoopyardWeb.UI.Look, only: [lamp_class: 1, tone_class: 1, quiet_class: 0, hover_class: 0]
  import LoopyardWeb.UI.Words

  attr :batch, :map, required: true, doc: "one of `Loopyard.Inference.SubAgents.batches/2`"
  attr :now, :integer, required: true
  attr :id, :string, required: true
  attr :base, :string, required: true, doc: "the agent's address: a row leads to its task page"

  def family(assigns) do
    ~H"""
    <div id={@id} class="isolate" data-family>
      <p class={["flex items-baseline gap-mid pb-near text-meta", quiet_class()]}>
        <span class="min-w-0 flex-1 truncate">
          <span class="font-semibold text-neutral-900 dark:text-neutral-100">
            {String.capitalize(ago(@batch.from))}
          </span>
          · {how_many(@batch)}
        </span>
        <span class="flex-none tabular-nums">
          {if @batch.going > 0, do: "Now", else: lasting(seconds(@batch.from, @batch.to))}
        </span>
      </p>
      <div class="h-0.5 rounded-full bg-neutral-300 dark:bg-neutral-600"></div>
      <ol>
        <li
          :for={{row, i} <- Enum.with_index(@batch.rows)}
          class="relative h-20"
          data-depth={row.depth}
        >
          <.row
            row={row}
            above={i - (row.under || -1)}
            top={is_nil(row.under)}
            from={@batch.from}
            span={max(@batch.to - @batch.from, 1)}
            now={@now}
            base={@base}
            id={@id}
          />
        </li>
      </ol>
    </div>
    """
  end

  defp how_many(%{count: count, most: most}) do
    [
      if(count == 1, do: "1 sub-agent", else: "#{count} sub-agents"),
      most > 1 && "#{most} at once"
    ]
    |> Enum.filter(& &1)
    |> Enum.join(", ")
  end

  defp row(assigns) do
    last = List.last(assigns.row.runs)
    start = share(hd(assigns.row.runs).at - assigns.from, assigns.span)
    assigns = assign(assigns, last: last, start: start)

    ~H"""
    <%!-- Down from the one that started it, behind the words it passes. --%>
    <span
      aria-hidden="true"
      class="absolute bottom-3 w-px bg-neutral-300 dark:bg-neutral-600"
      style={"left: #{@start}%; height: calc(#{@above} * 5rem - #{if @top, do: "0.75rem", else: "0.25rem"})"}
    ></span>
    <.link
      href={"#{@base}/tasks/#{@last.tool}"}
      target="_blank"
      data-shell="window"
      title={full(@row, @now)}
      class={["focus-ring absolute inset-0 z-10 block rounded-lg", hover_class()]}
    >
      <%!-- Its words start where its bar does, as far as leaves them room. --%>
      <span
        class="absolute right-0 top-3 flex items-start gap-mid pl-near"
        style={"left: min(#{@start}%, 40%)"}
      >
        <span class="min-w-0 flex-1">
          <span class={["block w-fit max-w-full truncate text-body", mask()]}>{@last.name}</span>
          <span class={["block w-fit max-w-full truncate text-meta", quiet_class(), mask()]}>
            {under_words(@row)}
          </span>
        </span>
        <.how_long run={@last} id={"#{@id}-#{@last.tool}-for"} class={["pt-px text-meta", mask()]} />
      </span>
      <span
        :for={run <- @row.runs}
        aria-hidden="true"
        data-run={run.status}
        class={[
          "absolute bottom-2 h-2 min-w-2 rounded-full",
          lamp_class(tone(run)),
          run.going && "activity-now"
        ]}
        style={"left: min(#{share(run.at - @from, @span)}%, 100% - 0.5rem); width: #{share((run.ended || @now) - run.at, @span)}%"}
      ></span>
    </.link>
    """
  end

  attr :run, :map, required: true
  attr :id, :string, required: true
  attr :class, :any, default: nil

  @doc "How a run stands, in a word or a time: ticking while it works, how long it took once done."
  def how_long(assigns) do
    ~H"""
    <span class={["flex-none tabular-nums", tone_class(exceptional(@run)), @class]}>
      <span :if={@run.going} id={@id} phx-hook="Elapsed" data-since={@run.at}>{lasting(
        seconds(@run.at, Loopyard.now())
      )}</span>
      <%= if !@run.going do %>
        {ended_words(@run)}
      <% end %>
    </span>
    """
  end

  defp ended_words(%{status: "completed"} = run), do: lasting(seconds(run.at, run.ended))

  defp ended_words(run),
    do: "#{elem(task_words(run), 0)} · #{lasting(seconds(run.at, run.ended))}"

  # Done is the ordinary end of one, so it is grey and not green.
  defp tone(run), do: exceptional(run)

  defp exceptional(run) do
    case task_words(run) do
      {_, tone} when tone in [:live, :bad] -> tone
      _ -> :quiet
    end
  end

  # What it is at, while it works; what it took, after.
  defp under_words(%{runs: runs}) do
    last = List.last(runs)
    [last.doing | figures(runs)] |> Enum.filter(& &1) |> Enum.join(" · ")
  end

  defp figures(runs) do
    last = List.last(runs)

    [
      if(length(runs) > 1, do: "sent on #{times(length(runs) - 1)}"),
      if(!last.doing, do: last.type),
      last.tools && if(last.tools == 1, do: "1 tool call", else: "#{last.tools} tool calls"),
      last.tokens && "#{count(last.tokens)} tokens"
    ]
  end

  defp times(1), do: "once"
  defp times(2), do: "twice"
  defp times(n), do: "#{n} times"

  defp full(%{runs: runs} = row, now) do
    last = List.last(runs)
    {word, _} = task_words(last)

    [last.name, "#{word}, #{lasting(seconds(last.at, last.ended || now))}", under_words(row)]
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n")
  end

  # The page's own ground behind words, so a line passing under them is not
  # struck through them.
  defp mask, do: "bg-white dark:bg-brand-ink"

  defp share(part, span), do: Float.round(min(max(part / span, 0.0), 1.0) * 100, 2)
  defp seconds(from, to), do: div(to - from, 1000)
end
