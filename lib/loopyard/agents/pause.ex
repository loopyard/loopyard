defmodule Loopyard.Agents.Pause do
  @moduledoc """
  One agent held still while its machine is brought up to date
  (`Loopyard.Updates`), and started again after. Pure: `Loopyard.Agents.Server`
  keeps one in `pause`, says what happened to it here, and carries out the
  effects it answers.

  **Draining** (`begin/2`). Nothing new starts, and what is going is let
  finish before anything is cut. What is asked depends on what the agent
  is at:

    * working: its turn is given a while to finish by itself
      (`:finishing`, `ms(:finish)`), sub-agents and all. A turn that ends
      in that time is never interrupted: the agent is stopped between
      turns, with nothing said to it. Only when the time runs out, or a
      person presses Stop now (`hurry/2`), is it interrupted, asked for a
      note of where it is (`:interrupting`, `:noting`) and stopped;
    * between turns with a background command or sub-agent still going
      (also when a turn that was let finish left one): those are given a
      while to finish (`:winding`, `ms(:wind)`), then the agent is asked
      for the same note, which says to wind them down, and stopped;
    * between turns with nothing going: its process is stopped;
    * waiting on the person (a question, an approval): left exactly as it
      is (`how: :left`), its process running on. One that comes to wait on
      the person while its turn is let finish is left the same way when
      the time runs out;
    * no process: nothing to stop (`how: :idle`).

  Each wait is bounded (`ms/1`): an agent that has not settled is stopped
  as it is, and its record says so (`how: :cut`). Once `:held`, no turn
  starts: what the person writes is kept and delivered after the update.

  **Picking up** (`pick_up/1`). A process that was stopped is started
  again resuming its session (`:starting`), and once up, an agent that had
  work going is told the update is done and to carry on (`started/1`).

  A held agent is kept with its record (`dump/1`, `load/1`,
  `Loopyard.Agent`'s `paused`), so a server started again mid-update still
  picks it up.

  Effects, in order: `:interrupt`, `:say_note`, `:stop`, `{:timer, ms}`
  (a `timeout/2` for this stage), `:recheck` (`recheck/2` in a moment),
  `{:note, text}`, `:keep` (write it with the agent), `:start`,
  `:start_if_waiting`, `:flush`, `{:say_continue, how, interrupted,
  background, resume}`.

  `why` is what it stops for, as it reads after "Stopped for": said in its
  conversation. `resume` is the sub-agents stopped with it that were not
  done (`%{"id", "name"}`), for a coding agent that can have them go on.
  """

  @machine "an update of its machine"

  @doc """
  How long a stage may take, in ms: `:finish` (a running turn finishing
  by itself), `:wind` (sub-agents and background commands finishing once
  no turn runs), `:interrupt`, `:drain` (writing the note), `:stop`.
  """
  def ms(:finish), do: Application.get_env(:loopyard, :update_finish_ms, 180_000)
  def ms(:wind), do: Application.get_env(:loopyard, :update_wind_ms, 60_000)
  def ms(:interrupt), do: Application.get_env(:loopyard, :update_interrupt_ms, 20_000)
  def ms(:drain), do: Application.get_env(:loopyard, :update_drain_ms, 180_000)
  def ms(:stop), do: Application.get_env(:loopyard, :update_stop_ms, 20_000)

  @doc "The longest a drain may take from its first step to the agent being held, in ms."
  def longest,
    do: ms(:finish) + ms(:wind) + ms(:interrupt) + ms(:drain) + ms(:stop)

  @doc """
  Begin a drain. `look` is the agent now: `%{proc?, phase, waiting?,
  going?, can_note?}` (`going?`: a sub-agent or background command runs;
  `can_note?`: it can be asked for a note). `mode` is `:hand` or `:quiet`
  (never mid-turn: `:busy` when a turn is running). `why`: what for.
  """
  def begin(look, mode, why \\ nil) do
    base = %{
      why: why || @machine,
      resume: [],
      stage: nil,
      how: nil,
      continue: false,
      interrupted: [],
      background: [],
      # Whether it can be asked for a note (as `begin/2` found it).
      can_note: look.can_note?,
      # Picked up before it was held: started again as soon as it has ended.
      release: false,
      ref: nil
    }

    cond do
      look.waiting? ->
        {%{base | stage: :held, how: :left}, [:keep]}

      not look.proc? ->
        {%{base | stage: :held, how: :idle}, [:keep]}

      look.phase == :working and mode == :quiet ->
        :busy

      # A turn that cannot go on (its account is out, its machine not
      # linked) has nothing to finish, and nobody to write a note.
      look.phase == :working and not look.can_note? ->
        stop(%{base | how: :cut, continue: true})

      # The turn is let finish by itself first.
      look.phase == :working ->
        {%{base | stage: :finishing, continue: true}, [{:timer, ms(:finish)}]}

      look.phase == :ready and look.going? and look.can_note? ->
        wind(%{base | continue: true})

      true ->
        stop(%{base | how: :between})
    end
  end

  @doc """
  A turn of the agent ended. `going?`: a sub-agent or background command
  still runs.
  """
  def turn_closed(pause, going? \\ false)
  # It finished by itself, in time: nothing was cut and nothing is carried
  # on. What it left going gets its own while.
  def turn_closed(%{stage: :finishing} = pause, true), do: wind(pause)

  def turn_closed(%{stage: :finishing} = pause, false),
    do: stop(%{pause | how: :between, continue: false})

  def turn_closed(%{stage: :interrupting} = pause, _going?), do: note(pause)
  def turn_closed(%{stage: :noting} = pause, _going?), do: stop(%{pause | how: :noted})
  def turn_closed(pause, _going?), do: {pause, []}

  @doc "Looked at again a moment later: whether work is still `going?`."
  def recheck(%{stage: :winding} = pause, true), do: {pause, [:recheck]}
  # What was going finished by itself: nothing to carry on.
  def recheck(%{stage: :winding} = pause, false),
    do: stop(%{pause | how: :between, continue: false})

  def recheck(pause, _going?), do: {pause, []}

  defp wind(pause), do: {%{pause | stage: :winding}, [{:timer, ms(:wind)}, :recheck]}

  defp interrupt(pause),
    do: {%{pause | stage: :interrupting}, [:interrupt, {:timer, ms(:interrupt)}]}

  defp note(pause), do: {%{pause | stage: :noting}, [:say_note, {:timer, ms(:drain)}]}

  @doc """
  The stage's time ran out. `leave?`: the agent waits on the person now,
  for something a stop of its machine's runner would not cut.
  """
  def timeout(pause, leave? \\ false)

  def timeout(%{stage: stage} = pause, _leave?) when stage in [:interrupting, :noting],
    do: stop(%{pause | how: :cut})

  # Its turn came to wait on the person meanwhile: left as it is, as one
  # found waiting is.
  def timeout(%{stage: :finishing} = pause, true),
    do: {%{pause | stage: :held, how: :left, continue: false}, [:keep]}

  # The turn did not finish in its time: what is still going is cut by the
  # interrupt, and named after.
  def timeout(%{stage: :finishing} = pause, false), do: interrupt(pause)

  # What goes on in the background did not finish: the note says to wind
  # it down.
  def timeout(%{stage: :winding, can_note: true} = pause, _leave?), do: note(pause)
  def timeout(%{stage: :winding} = pause, _leave?), do: stop(%{pause | how: :cut})
  def timeout(pause, _leave?), do: {pause, []}

  @doc """
  A person pressed Stop now: the wait for a turn, or for what goes on in
  the background, is skipped, as if its time had run out.
  """
  def hurry(pause, leave? \\ false)

  def hurry(%{stage: stage} = pause, leave?) when stage in [:finishing, :winding],
    do: timeout(pause, leave?)

  def hurry(pause, _leave?), do: {pause, []}

  @doc "Whether the agent is being let finish: Stop now has something to skip."
  def waiting?(%{stage: stage}), do: stage in [:finishing, :winding]
  def waiting?(nil), do: false

  @doc "What was running as the stop was asked for, by name: said in the record and after."
  def running(pause, interrupted, background),
    do: %{pause | interrupted: interrupted, background: background}

  @doc "The sub-agents that go with its process, by id and name: kept to have them go on after."
  def resumes(pause, tasks), do: %{pause | resume: tasks}

  @doc """
  The process is gone (stopped as asked, or ended by itself meanwhile):
  the agent is held.
  """
  def ended(%{stage: stage} = pause)
      when stage in [:finishing, :interrupting, :noting, :winding, :stopping] do
    pause = %{
      pause
      | stage: :held,
        how: pause.how || :cut,
        continue: pause.continue or pause.background != []
    }

    if pause.release,
      do: {%{pause | stage: :starting}, [{:note, stopped_words(pause)}, :keep, :start]},
      else: {pause, [{:note, stopped_words(pause)}, :keep]}
  end

  # The process started for the pick up ended before it was up (its
  # version does not run there, say): nothing more to wait for, as when it
  # could not be started.
  def ended(%{stage: :starting} = pause), do: not_started(pause)
  def ended(pause), do: {pause, []}

  @doc "The update is over (or given up on): the agent carries on."
  def pick_up(%{stage: :held, how: :left}), do: {nil, [:keep, :flush]}
  def pick_up(%{stage: :held, how: :idle}), do: {nil, [:keep, :start_if_waiting]}
  def pick_up(%{stage: :held} = pause), do: {%{pause | stage: :starting}, [:keep, :start]}
  # Still being let finish (the update was given up on meanwhile): nothing
  # was asked of it yet, so it simply goes on, and gets what was written.
  def pick_up(%{stage: stage}) when stage in [:finishing, :winding], do: {nil, [:keep, :flush]}
  # Not held yet (the update was given up on mid-drain): it finishes
  # settling, and is started again as soon as its process has ended.
  def pick_up(%{stage: stage} = pause)
      when stage in [:interrupting, :noting, :stopping],
      do: {%{pause | release: true}, []}

  def pick_up(pause), do: {pause, []}

  @doc "The process started for the pick up is up: it is told to carry on, if it had work going."
  def started(%{stage: :starting, continue: true} = pause),
    do: {nil, [:keep, continue(pause)]}

  def started(%{stage: :starting}), do: {nil, [:keep]}
  def started(pause), do: {pause, []}

  @doc """
  The process could not be started for the pick up (its machine is not
  linked): nothing more to wait for. What it was to be told waits with
  the person's messages for its next start.
  """
  def not_started(%{stage: :starting, continue: true} = pause),
    do: {nil, [:keep, continue(pause)]}

  def not_started(%{stage: :starting}), do: {nil, [:keep]}
  def not_started(pause), do: {pause, []}

  defp continue(pause),
    do: {:say_continue, pause.how, pause.interrupted, pause.background, pause.resume}

  defp stop(pause), do: {%{pause | stage: :stopping}, [:stop, {:timer, ms(:stop)}]}

  @doc "Whether the agent's process is being brought to a stop, or its end is awaited."
  def settling?(%{stage: stage}),
    do: stage in [:finishing, :interrupting, :noting, :winding, :stopping]

  def settling?(nil), do: false

  @doc "Whether a turn may start: not while held, or on the way there."
  def holds?(nil), do: false
  def holds?(%{stage: :starting}), do: false
  def holds?(%{}), do: true

  @doc "What the screens are told: nil, `:draining`, `:held` or `:starting`."
  def word(nil), do: nil
  def word(%{stage: :held}), do: :held
  def word(%{stage: :starting}), do: :starting
  def word(%{}), do: :draining

  defp stopped_words(%{how: how, why: why} = pause) do
    first =
      case how do
        :noted ->
          "Stopped for #{why}. The agent left a note first."

        :cut ->
          "Stopped as it was for #{why}: it did not settle in time. No note."

        _ ->
          "Stopped between turns for #{why}."
      end

    interrupted =
      if pause.interrupted == [],
        do: "",
        else: " Running when it stopped: #{Enum.join(pause.interrupted, ", ")}."

    background =
      if pause.background == [],
        do: "",
        else: " Stopped in the background: #{Enum.join(pause.background, "; ")}."

    first <> interrupted <> background
  end

  @doc "As kept with the agent: plain data, and only once held."
  def dump(%{stage: stage} = pause) when stage in [:held, :starting] do
    %{
      "stage" => "held",
      "how" => Atom.to_string(pause.how),
      "continue" => pause.continue,
      "interrupted" => pause.interrupted,
      "background" => pause.background,
      "why" => pause.why,
      "resume" => pause.resume
    }
  end

  def dump(_), do: nil

  @doc "A pause from what `dump/1` kept, or nil."
  def load(%{"stage" => "held", "how" => how} = m)
      when how in ~w(left idle between noted cut) do
    %{
      stage: :held,
      how: String.to_existing_atom(how),
      continue: m["continue"] == true,
      interrupted: names(m["interrupted"]),
      background: names(m["background"]),
      why: if(is_binary(m["why"]), do: m["why"], else: @machine),
      resume: for(%{"id" => _, "name" => _} = t <- List.wrap(m["resume"]), do: t),
      can_note: true,
      release: false,
      ref: nil
    }
  end

  def load(_), do: nil

  defp names(l) when is_list(l), do: Enum.filter(l, &is_binary/1)
  defp names(_), do: []
end
