defmodule LoopyardWeb.UpdateLine do
  @moduledoc """
  Where each machine stands on being up to date, in one calm line, and one
  line for the pass over all of them (`Loopyard.Updates`).

  A machine's line is one of: Up to date; Behind (what, and for how long);
  Letting 2 agents finish their turns; Draining 2 agents; Switching; Picking
  up; Went back from (what, and why). While its
  software itself is on the move, or would not take, the line is the
  software's own (`LoopyardWeb.SoftwareLine`), which says more. There is
  at most one thing to press: Update (Try again after it went back), the
  one way a machine is brought up to date by hand, or Stop now while its
  agents' turns are let finish first.

  Calm: grey at rest, the warn tone only when a machine went back or the
  pass stopped.
  """
  use Phoenix.Component
  import LoopyardWeb.UI.Look, only: [tone_class: 1, quiet_class: 0]
  import LoopyardWeb.UI, only: [button: 1]

  alias Loopyard.Pass
  alias LoopyardWeb.UI.Words

  @doc """
  What to say of a machine: `%{line, tone, action, confirm, detail}`, or
  nil. `machine` is its entry in `Loopyard.Updates.view/0` (or nil),
  `pass` the pass (or nil), `software` `SoftwareLine.words/7`'s (or nil),
  `m` its row of `Loopyard.Machines.list/0`.
  """
  def words(machine, pass, software, m, now \\ System.os_time(:second)) do
    id = m.machine.id
    look = machine && machine.look
    going? = pass != nil and Pass.going?(pass)
    behind = (look && look.attached && look.behind) || []
    # Why the pass stopped here, while the machine is still behind on it.
    back =
      (pass && pass.state == :stopped && behind != [] && pass.back[id]) || (look && look.back)

    detail = software && software[:detail]

    words =
      cond do
        going? and pass.at == id ->
          say(step_words(pass.step, machine, software))

        back && software && software.tone == :warn ->
          %{say(software.line, :warn) | action: {"update", "Try again"}}

        back ->
          %{say(back_words(back), :warn) | action: {"update", "Try again"}}

        behind != [] and
            (software == nil or software[:rest] == true or match?({"now", _}, software.action)) ->
          %{
            say(behind_words(behind, machine, passed(pass, id), now))
            | action: {"update", "Update"},
              confirm: "Update #{m.machine.name}? " <> stops_words(machine[:plan], now)
          }

        # At rest on what it runs, linked, with nothing to take: the one
        # wording for that state, whether a kernel runs its software or
        # not. Which software is the quiet line under it.
        software && software[:running] == true && look != nil && look.attached ->
          say("Up to date")

        software ->
          %{software | action: software.action && {"update", elem(software.action, 1)}}
          |> Map.take([:line, :tone, :action, :confirm])

        going? and passed(pass, id) == "away" ->
          say("Off, and catches up when it links")

        look && look.attached ->
          say("Up to date")

        true ->
          nil
      end

    action =
      cond do
        # While its agents are let finish their turns: the wait can be skipped.
        going? and pass.at == id and stop_now?(pass, machine) -> {"stop_now", "Stop now"}
        going? -> nil
        true -> words && words.action
      end

    words &&
      words
      |> Map.put(:action, action)
      |> Map.put(:confirm, if(match?({"update", _}, action), do: words.confirm))
      |> Map.put(:detail, detail)
  end

  @doc """
  Whether Stop now has something to skip on the machine the pass is at:
  agents there are still being let finish what they are at.
  """
  def stop_now?(%Pass{state: :going, step: :draining}, %{finishing: n}) when is_integer(n),
    do: n > 0

  def stop_now?(_pass, _machine), do: false

  @doc "The same for the whole pass, as `Loopyard.Updates.view/0` gives it."
  def stop_now?(%{pass: %Pass{at: id} = pass, machines: standing}) when is_binary(id),
    do: stop_now?(pass, standing[id])

  def stop_now?(_view), do: false

  # Why it is not up to date, as a line: "Went back from 2.0.9: it did not
  # start", "Claude Code 2.1.4 is not ready: It is there, but does
  # not run".
  defp back_words("It " <> <<first::utf8, rest::binary>>),
    do: back_words(String.upcase(<<first::utf8>>) <> rest)

  defp back_words(why), do: String.trim_trailing(why, ".")

  defp passed(nil, _id), do: nil
  defp passed(pass, id), do: pass.passed[id]

  # Nothing is cut yet: their turns are given time to finish by themselves.
  defp step_words(:draining, %{draining: n, finishing: n}, _software) when n == 1,
    do: "Letting 1 agent finish its turn"

  defp step_words(:draining, %{draining: n, finishing: n}, _software) when n > 1,
    do: "Letting #{n} agents finish their turns"

  defp step_words(:draining, %{draining: 1}, _software), do: "Draining 1 agent"
  defp step_words(:draining, %{draining: n}, _software) when n > 1, do: "Draining #{n} agents"
  defp step_words(:draining, _machine, _software), do: "Draining its agents"

  # Its software on the move says more than "Switching".
  defp step_words(:switching, _machine, %{line: line, tone: nil, action: nil} = software) do
    if software[:rest], do: "Switching", else: line
  end

  defp step_words(:switching, _machine, _software), do: "Switching"
  defp step_words(:picking_up, _machine, _software), do: "Picking up"

  defp behind_words(behind, machine, passed, now) do
    line = "Behind: " <> Enum.join(behind, ", ") <> for_words(machine.since, now)
    waits = waits_words(machine[:waits], now)

    cond do
      waits -> line <> ". " <> waits
      passed == "waiting" -> line <> ". An agent there waits for an answer first"
      passed == "busy" -> line <> ". Its agents are mid-turn"
      true -> line
    end
  end

  @doc """
  What a machine that is behind waits on, as a sentence with no full stop
  (`Loopyard.Updates.view/1`'s `waits`), or nil.
  """
  def waits_words(waits, now \\ System.os_time(:second))
  def waits_words({:after, name}, _now), do: "Waiting for its turn after #{name}"
  def waits_words({:stopped, name}, _now), do: "Waiting, since the update stopped at #{name}"
  def waits_words({:cut, 1}, _now), do: "1 agent would be cut off"
  def waits_words({:cut, n}, _now), do: "#{n} agents would be cut off"
  def waits_words({:answer, name}, _now), do: "#{name} waits for an answer first"
  def waits_words({:move, name}, _now), do: "Waiting for the move of #{name}"
  def waits_words(:unheard, _now), do: "Waiting to hear what it runs"
  def waits_words(:fetching, _now), do: "Waiting for it to be fetched"
  def waits_words({:turn, [name]}, _now), do: "Waiting for #{name} to finish its turn"

  def waits_words({:turn, names}, _now),
    do: "Waiting for #{length(names)} agents to finish their turns"

  def waits_words({:work, name, work}, now),
    do: "Waiting for #{work_kind(work)} of #{name}" <> ran(work.at, now, ", running for ")

  def waits_words(_, _now), do: nil

  defp work_kind(%{agent: true}), do: "a sub-agent"
  defp work_kind(_), do: "a background command"

  defp ran(at, now, before) when is_integer(at),
    do: before <> LoopyardWeb.UI.Words.lasting(now - div(at, 1000))

  defp ran(_at, _now, _before), do: ""

  @doc """
  Whom an update stops, from `Loopyard.Updates.Machine.plan/1`: each by
  name, with what goes with it and for how long that has run, and how many
  run on. Said before it is confirmed, and on the machine's page.
  """
  def stops_words(plan, now \\ System.os_time(:second))
  def stops_words(nil, _now), do: "No agent there is stopped."

  def stops_words(%{stops: [], stays: stays}, _now) do
    case length(stays) do
      0 -> "No agent is running there."
      1 -> "No agent is stopped: the 1 running there goes on."
      n -> "No agent is stopped: the #{n} running there go on."
    end
  end

  def stops_words(%{stops: stops, stays: stays} = plan, now) do
    # It linked a moment ago: a machine says what it runs every ten seconds.
    unsure =
      if Loopyard.Updates.Machine.known?(plan),
        do: "",
        else: "It has not said yet which of its agents go on through this. If none do: "

    first =
      case stops do
        [one] ->
          "It stops #{stop_words(one, now)}. It carries on after."

        many ->
          "It stops #{length(many)} agents, which carry on after: #{Enum.map_join(many, "; ", &stop_words(&1, now))}."
      end

    case length(stays) do
      0 -> unsure <> first
      1 -> unsure <> first <> " 1 other goes on."
      n -> unsure <> first <> " #{n} others go on."
    end
  end

  # At most three things of each by name: what matters is that they go.
  defp stop_words(%{name: name, work: []}, _now), do: name

  defp stop_words(%{name: name, work: work}, now) do
    {named, more} = Enum.split(work, 3)

    list =
      Enum.map(named, fn w ->
        "#{if w.agent, do: "sub-agent", else: "command"} “#{String.slice(w.name, 0, 60)}”" <>
          ran(w.at, now, ", running for ")
      end)

    list = if more == [], do: list, else: list ++ ["#{length(more)} more"]
    "#{name}, with its " <> Enum.join(list, " and ")
  end

  @doc "What Update all machines asks before it begins: whom it stops on each machine that is behind."
  def update_all_words(%{machines: standing}, machines, now \\ System.os_time(:second)) do
    each =
      for m <- machines,
          %{look: %{attached: true, behind: [_ | _]}} = entry <- [standing[m.machine.id]],
          do: "#{m.machine.name}: #{stops_words(entry[:plan], now)}"

    Enum.join(["Update all machines, one at a time?" | each], "\n\n")
  end

  @doc """
  The machines behind for a day or longer, each `%{id:, line:}`: what Home
  says to an owner until they are up to date.
  """
  def long(%{machines: standing}, machines, now \\ System.os_time(:second)) do
    for m <- machines,
        %{since: at, look: %{behind: [_ | _] = behind}} = entry when is_integer(at) <-
          [standing[m.machine.id]],
        now - at >= Loopyard.Updates.day_s() do
      waits = waits_words(entry[:waits], now)

      %{
        id: m.machine.id,
        line:
          "#{m.machine.name} is behind on #{Enum.join(behind, ", ")}#{for_words(at, now)}" <>
            if(waits, do: ". #{waits}", else: "")
      }
    end
  end

  attr :machines, :list, required: true, doc: "`long/3`'s"

  @doc "Home's line for each machine that has been behind for a day: a link to its page."
  def home(assigns) do
    ~H"""
    <ul :if={@machines != []} id="home-behind" class="space-y-minor px-mid">
      <li :for={m <- @machines}>
        <.link
          id={"home-behind-" <> m.id}
          navigate={"/machines/" <> m.id}
          data-shell="push"
          class={["focus-ring tap-target text-body hover:underline", tone_class(:warn)]}
        >
          {m.line} <span aria-hidden="true">›</span>
        </.link>
      </li>
    </ul>
    """
  end

  defp for_words(since, now) when is_integer(since) do
    case now - since do
      s when s < 120 -> ""
      s when s < 7_200 -> ", for #{div(s, 60)} minutes"
      s when s < 172_800 -> ", for #{div(s, 3_600)} hours"
      s -> ", for #{div(s, 86_400)} days"
    end
  end

  defp for_words(_since, _now), do: ""

  defp say(line, tone \\ nil), do: %{line: line, tone: tone, action: nil, confirm: nil}

  @doc """
  The pass in one line: `%{line, tone}`, or nil when there never was one
  and nothing is behind. `machines` as `Loopyard.Machines.list/0` gives
  them; `view` is `Loopyard.Updates.view/0`'s.
  """
  def pass_words(%{pass: pass, machines: standing}, machines) do
    names = Map.new(machines, &{&1.machine.id, &1.machine.name})
    name = &(names[&1] || "a machine")
    total = length(machines)

    behind =
      Enum.count(machines, fn m ->
        match?(%{look: %{attached: true, behind: [_ | _]}}, standing[m.machine.id])
      end)

    cond do
      pass && Pass.going?(pass) && pass.at ->
        say("Updating #{name.(pass.at)}, #{length(pass.moved)} of #{length(pass.order)} done")

      # While that machine is still here and still behind: one removed
      # since, or brought up to date another way, is nobody's news.
      pass && pass.state == :stopped && still_behind?(pass.stopped.machine, machines, standing) ->
        %{machine: id, why: why} = pass.stopped
        rest = length(pass.order) - length(pass.moved) - 1

        say(
          "Stopped at #{name.(id)}: #{String.trim_trailing(why, ".")}. " <>
            "#{length(pass.moved)} of #{length(pass.order)} up to date" <> rest_words(rest),
          :warn
        )

      behind == 1 ->
        say("1 of #{total} machines is behind")

      behind > 1 ->
        say("#{behind} of #{total} machines are behind")

      total == 1 ->
        say("This machine is up to date")

      true ->
        say("All #{total} machines are up to date")
    end
  end

  defp still_behind?(id, machines, standing) do
    Enum.any?(machines, &(&1.machine.id == id)) and
      match?(%{look: %{behind: [_ | _]}}, standing[id])
  end

  defp rest_words(0), do: ""
  defp rest_words(_), do: "; the rest were not touched"

  @doc "Whether Update all machines has something to do: one is behind, and no pass is going."
  def update_all?(%{pass: pass, machines: standing}) do
    not (pass != nil and Pass.going?(pass)) and
      Enum.any?(standing, fn {_, s} -> match?(%{look: %{attached: true, behind: [_ | _]}}, s) end)
  end

  attr :words, :map, required: true, doc: "`words/5`'s"

  @doc "The line alone, inline, for a row in the list of machines."
  def line(assigns) do
    ~H"""
    <span data-update-line class={@words.tone && tone_class(@words.tone)}>{@words.line}</span>
    """
  end

  attr :id, :string, required: true, doc: "the machine's id"
  attr :words, :map, required: true, doc: "`words/5`'s"
  attr :owner?, :boolean, required: true
  attr :history, :list, default: [], doc: "`SoftwareLine.history/3`'s: what happened lately"

  attr :stops, :string,
    default: nil,
    doc: "whom Update stops (`stops_words/2`), while it is offered"

  @doc "The line, its detail, its one action and what happened lately, for a machine's own page."
  def block(assigns) do
    ~H"""
    <div id="machine-update" class="max-w-2xl space-y-near px-mid pb-mid">
      <p id="machine-update-line" class={["text-body", tone_class(@words.tone)]}>{@words.line}</p>
      <p :if={@words.detail} id="machine-software" class={["text-meta", quiet_class()]}>
        {@words.detail}
      </p>
      <p
        :if={@stops && @owner? && match?({"update", _}, @words.action)}
        id="machine-update-stops"
        class={["text-meta", quiet_class()]}
      >
        {@stops}
      </p>
      <.button
        :if={@owner? and @words.action}
        id="machine-update-action"
        phx-click={elem(@words.action, 0)}
        phx-value-id={@id}
        data-confirm={@words.confirm}
      >
        {elem(@words.action, 1)}
      </.button>
      <ul :if={@history != []} id="machine-update-history" class={["text-meta", quiet_class()]}>
        <li :for={{words, at} <- @history}>{words}, {Words.ago(at)}</li>
      </ul>
    </div>
    """
  end
end
