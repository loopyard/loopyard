defmodule Loopyard.Updates.History do
  @moduledoc """
  What every pass over the machines did (`Loopyard.Updates`): who or what
  began it, and for each machine each step with when it began and ended and
  how it came out, and for each agent there whether it was stopped, and
  why. Plain data, newest pass first, kept on disk by the server that runs
  the passes. Bounded: the last #{50} passes, and #{200} steps of each.

  Every function answers `{history, lines}`: the history as it is now, and
  what to write in the server's log for it, one line a step.

  A pass is `%{"by", "who", "machines", "at", "until", "result", "why",
  "steps"}`; a step `%{"machine", "name", "step", "to", "at", "until",
  "result", "agents", "behind"}`, where `step` is `drain`, `switch`, `pick_up` or
  `skip` (passed over), and `agents` (of a drain) are `%{"id", "name",
  "stopped", "why", "how"}`. Times are unix seconds.
  """

  @passes 50
  @steps 200
  @agents 100

  @doc "A pass begins over `machines` (names). `by`: hand, itself or roll; `who`: the person, or nil."
  def begin(history, by, who, machines, now) do
    pass = %{
      "by" => to_string(by),
      "who" => who,
      "machines" => machines,
      "at" => now,
      "until" => nil,
      "result" => nil,
      "why" => nil,
      "steps" => []
    }

    {Enum.take([pass | settle(history, now)], @passes),
     ["a pass begins, #{began(pass)}: #{Enum.join(machines, ", ")}"]}
  end

  @doc "A pass that was over goes on: a machine it passed over as away has linked."
  def reopen([pass | rest]), do: [%{pass | "until" => nil, "result" => nil, "why" => nil} | rest]
  def reopen(history), do: history

  # A pass whose end was never said (its machines went): over all the same.
  defp settle([%{"until" => nil} = pass | rest], now), do: [%{pass | "until" => now} | rest]
  defp settle(history, _now), do: history

  @doc "Why a pass began, in words."
  def began(%{"by" => "hand", "who" => who}) when is_binary(who), do: "pressed by #{who}"
  def began(%{"by" => "hand"}), do: "by hand"
  def began(%{"by" => "roll"}), do: "after this server's software changed"
  def began(_), do: "by itself"

  @doc """
  Machine `id`'s `step` begins; the one before it there is over, `:done`.
  Said again of the step it is at (after this server started again), it
  goes on as it was.
  """
  def step(history, id, step, now, facts \\ %{})
  def step([], _id, _step, _now, _facts), do: {[], []}

  def step([pass | rest] = history, id, step, now, facts) do
    case pass["steps"] do
      [%{"machine" => ^id, "step" => ^step, "until" => nil} | _] ->
        {history, []}

      _ ->
        {[pass | rest], lines} = close([pass | rest], "done", now)

        new =
          Map.merge(
            %{
              "machine" => id,
              "name" => id,
              "step" => step,
              "to" => nil,
              "at" => now,
              "until" => nil,
              "result" => nil,
              "agents" => []
            },
            facts
          )

        new = Map.update!(new, "agents", &Enum.take(&1, @agents))
        {[%{pass | "steps" => Enum.take([new | pass["steps"]], @steps)} | rest], lines}
    end
  end

  @doc "What machine `id` was behind on as its drain in the pass going on began."
  def behind([%{"steps" => steps} | _], id) do
    Enum.find_value(steps, [], fn s ->
      s["machine"] == id && s["step"] == "drain" && (s["behind"] || [])
    end)
  end

  def behind(_history, _id), do: []

  @doc "The step going on is over with `result`: a line of the log, with all it did."
  def close(history, result, now, how \\ %{})

  def close([%{"steps" => [%{"until" => nil} = step | steps]} = pass | rest], result, now, how) do
    agents =
      Enum.map(step["agents"], fn agent ->
        if agent["stopped"], do: Map.put(agent, "how", how[agent["id"]]), else: agent
      end)

    step = %{step | "until" => now, "result" => result, "agents" => agents}
    {[%{pass | "steps" => [step | steps]} | rest], [line(step)]}
  end

  def close(history, _result, _now, _how), do: {history, []}

  @doc "Machine `id` is passed over, `why`: nothing was asked of it."
  def skip(history, id, why, now, facts) do
    {history, _} =
      case history do
        # What was begun there came to nothing.
        [%{"steps" => [%{"machine" => ^id, "until" => nil} | steps]} = pass | rest] ->
          {[%{pass | "steps" => steps} | rest], []}

        history ->
          {history, []}
      end

    {history, before} = step(history, id, "skip", now, facts)
    {history, lines} = close(history, why, now)
    {history, before ++ lines}
  end

  @doc "The pass is over: `done`, or `stopped` with why."
  def finish(history, result, why, now) do
    case close(history, if(result == "stopped", do: "failed", else: "done"), now) do
      {[%{"until" => nil} = pass | rest], lines} ->
        pass = %{pass | "until" => now, "result" => result, "why" => why}
        line = "the pass is over: #{result}" <> if(why, do: ". #{why}", else: "")
        {once([pass | rest]), lines ++ [line]}

      {history, lines} ->
        {history, lines}
    end
  end

  # A pass that only passed machines over, as the one before it did, is
  # said once: one that begins by itself may look many times.
  defp once([pass, before | rest] = history) do
    said = fn pass ->
      {pass["by"], pass["result"], Enum.map(pass["steps"], &{&1["machine"], &1["result"]})}
    end

    if Enum.all?(pass["steps"] ++ before["steps"], &(&1["step"] == "skip")) and
         said.(pass) == said.(before),
       do: [%{pass | "at" => before["at"]} | rest],
       else: history
  end

  defp once(history), do: history

  @doc "The passes that did or tried something on machine `id`, newest first, each with only its steps."
  def of(history, id, n) do
    history
    |> Enum.map(
      &Map.update!(&1, "steps", fn steps -> Enum.filter(steps, fn s -> s["machine"] == id end) end)
    )
    |> Enum.reject(&(&1["steps"] == []))
    |> Enum.take(n)
  end

  @doc "A step in one line, as the server's log has it."
  def line(%{"step" => "skip"} = s), do: "#{s["name"]}: passed over, #{skipped(s["result"])}"

  def line(%{"step" => step} = s) do
    "#{s["name"]}: #{does(step)}#{s["to"] && " to #{s["to"]}"}, #{s["result"]} in " <>
      "#{max(s["until"] - s["at"], 0)} s#{agents(step, s["agents"])}"
  end

  defp does("drain"), do: "drain"
  defp does("switch"), do: "switch"
  defp does("pick_up"), do: "pick up"
  defp does(other), do: other

  @doc "Why a machine was passed over, in words."
  def skipped("waiting"), do: "an answer there is waited for, or a process would be cut"
  def skipped("busy"), do: "an agent there is mid-turn"
  def skipped("work"), do: "an agent there has work going in the background"
  def skipped("away"), do: "it is not linked"
  def skipped(other), do: to_string(other)

  defp agents("drain", agents) do
    {stopped, stay} = Enum.split_with(agents, & &1["stopped"])

    said =
      Enum.map(stopped, fn a -> "#{a["name"]} for #{a["why"]} (#{how(a["how"])})" end)

    stops = if said == [], do: "nobody stopped", else: "stopped " <> Enum.join(said, "; ")

    runs =
      if stay == [],
        do: "",
        else: "; not stopped: " <> Enum.map_join(stay, "; ", &"#{&1["name"]} (#{&1["why"]})")

    ". " <> stops <> runs
  end

  defp agents(_step, _agents), do: ""

  @doc "How a stopped agent came to its stop, in words."
  def how("noted"), do: "it left a note"
  def how("cut"), do: "as it was, no note"
  def how("between"), do: "between turns"
  def how("left"), do: "left as it was, waiting for an answer"
  def how("idle"), do: "nothing was running"
  def how(_), do: "asked to stop"

  @doc "What was read from disk, or nothing."
  def load(list) when is_list(list) do
    for %{"by" => _, "at" => at, "steps" => steps} = pass <- list,
        is_integer(at) and is_list(steps),
        do:
          Map.merge(
            %{"who" => nil, "machines" => [], "until" => nil, "result" => nil, "why" => nil},
            pass
          )
  end

  def load(_), do: []
end
