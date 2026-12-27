defmodule LoopyardWeb.UpdateHistory do
  @moduledoc """
  The last updates of a machine, on its page: when each was, who or what
  began it, how it came out, how long each step took, and each agent it
  stopped and why (`Loopyard.Updates.History`).
  """
  use Phoenix.Component

  import LoopyardWeb.UI, only: [section: 1]
  import LoopyardWeb.UI.Listing
  import LoopyardWeb.UI.Look, only: [tone_class: 1]

  alias Loopyard.Updates.History
  alias LoopyardWeb.UI.Words

  attr :passes, :list, required: true, doc: "`Loopyard.Updates.history/3`'s"

  @doc "The list, or nothing while there has been no update."
  def updates(assigns) do
    assigns = assign(assigns, rows: Enum.map(assigns.passes, &row/1))

    ~H"""
    <.section :if={@rows != []} id="machine-updates" label="Updates">
      <.listing lead="When" cols={["Drain", "Switch", "Pick up"]}>
        <.listing_row :for={r <- @rows} id={"update-" <> r.key} wrap>
          <:title>{r.at}</:title>
          <:sub><span class={r.tone && tone_class(r.tone)}>{r.outcome}</span></:sub>
          <:aside>
            <span :for={line <- r.agents} class="block" data-update-agent>{line}</span>
          </:aside>
          <:cell :for={{label, took} <- r.steps} label={label} blank={!took}>
            <span class="tabular-nums">{took}</span>
          </:cell>
        </.listing_row>
      </.listing>
    </.section>
    """
  end

  @doc "One pass as it reads on the page of the machine whose steps it holds."
  def row(pass, now \\ System.os_time(:second)) do
    steps = Enum.reverse(pass["steps"])
    find = fn step -> Enum.find(steps, &(&1["step"] == step)) end
    switch = find.("switch")
    failed? = Enum.any?(steps, &(&1["result"] == "failed"))
    drained = find.("drain")
    agents = (drained && drained["agents"]) || []
    stopped = Enum.filter(agents, & &1["stopped"])

    outcome =
      cond do
        failed? ->
          "Did not take it: #{pass["why"] || "it did not show it works"}"

        skip = find.("skip") ->
          "Passed over: " <> History.skipped(skip["result"])

        switch && switch["until"] ->
          "Took #{switch["to"] || "what waited for it"}"

        switch ->
          "Taking #{switch["to"] || "what waits for it"}"

        true ->
          "Going on"
      end

    nobody =
      if drained && stopped == [] && !find.("skip"),
        do: ["No agent was stopped." <> ran_on(length(agents))],
        else: []

    %{
      key: "#{pass["at"]}",
      at: at_words(pass["at"], now) <> ", " <> History.began(pass),
      outcome: String.trim_trailing(outcome, ".") <> ".",
      tone: if(failed?, do: :warn),
      agents:
        nobody ++
          Enum.map(stopped, fn a ->
            "#{a["name"]} stopped for #{a["why"]}: #{History.how(a["how"])}."
          end),
      steps:
        for {label, step} <- [{"Drain", "drain"}, {"Switch", "switch"}, {"Pick up", "pick_up"}] do
          {label, took(find.(step), now)}
        end
    }
  end

  defp ran_on(0), do: ""
  defp ran_on(1), do: " The 1 running went on."
  defp ran_on(n), do: " The #{n} running went on."

  defp took(nil, _now), do: nil
  defp took(step, now), do: Words.lasting((step["until"] || now) - step["at"])

  defp at_words(at, now) do
    {date, {h, m, _}} = :calendar.system_time_to_local_time(at, :second)
    {today, _} = :calendar.system_time_to_local_time(now, :second)
    date = Date.from_erl!(date)

    day =
      case Date.diff(Date.from_erl!(today), date) do
        0 -> "Today"
        1 -> "Yesterday"
        _ -> Calendar.strftime(date, "%b %-d")
      end

    "#{day} at #{rem(h + 11, 12) + 1}:#{String.pad_leading("#{m}", 2, "0")} #{if h < 12, do: "AM", else: "PM"}"
  end
end
