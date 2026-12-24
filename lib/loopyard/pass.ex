defmodule Loopyard.Pass do
  @moduledoc """
  One pass over the machines, bringing each up to date, one machine at a
  time. Pure: `Loopyard.Updates` keeps one, feeds it what happens and
  carries out what it answers.

  The machines go in a fixed `order` (this server's own first, then by
  when each joined). The pass takes the first one that is linked and not
  yet moved (`next/3`) through three steps: `:draining` (its working
  agents reach a stopping place), `:switching` (it takes what waits for
  it, and shows it works: `proved/2`) and `:picking_up` (its agents carry
  on). Then the next.

    * A machine already up to date counts as moved without being touched.
    * A machine that is not linked when its turn comes is passed over
      (`:away`) and catches up when it links (`attached/2`), also after
      the pass is done. One that cannot be moved now without cutting
      something (`pass_over/3`: `:waiting` on a person's answer, `:busy`
      for a pass that began by itself) is passed over too, and is left to
      a later pass.
    * A machine that goes back, or does not show the new software works,
      stops the pass (`failing/3`, then `picked_up/2` once its agents
      carry on where they were): machines already moved stay, the rest
      are never drained, and the pass says where it stopped and why.

  Kept as plain data (`dump/1`, `load/1`), so a server started again goes
  on where it was.
  """

  defstruct order: [],
            moved: [],
            # The machine whose turn it is, its step, and since when (unix
            # seconds).
            at: nil,
            step: nil,
            since: nil,
            # Why the machine at `at` is being let go as a failure, while
            # its agents are picked up.
            failing: nil,
            # Machines passed over: id => "away", "waiting", "busy" or "work".
            passed: %{},
            # Machines it failed on: id => why.
            back: %{},
            state: :going,
            stopped: nil,
            started: nil,
            # `:hand` (a person pressed it: working agents are drained),
            # `:itself` (never mid-turn) or `:roll` (this server's runner
            # code after a deploy: nobody is drained, a machine takes it
            # only when nothing would be cut).
            by: :hand

  @type t :: %__MODULE__{}

  @doc "A pass over `order`. Options: `by` (`:hand`, `:itself`, `:roll`), `now` (unix seconds)."
  def new(order, opts \\ []) do
    %__MODULE__{
      order: order,
      by: Keyword.get(opts, :by, :hand),
      started: Keyword.get(opts, :now, now())
    }
  end

  @doc """
  The machine to take now, if any: `{pass, {:drain, id}}`, `{pass, :done}`
  when every machine it can reach is moved, or `{pass, nil}` (one is being
  moved, or the pass is not going on). `status` says of a machine
  `:behind` (linked, with something to take), `:current` (linked and up
  to date) or `:away` (not linked).
  """
  def next(pass, status, now \\ now())

  def next(%__MODULE__{state: :going, at: nil} = pass, status, now) do
    waiting =
      Enum.reject(
        pass.order,
        &(&1 in pass.moved or Map.has_key?(pass.back, &1) or
            pass.passed[&1] in ["waiting", "busy", "work"])
      )

    {pass, turn} =
      Enum.reduce_while(waiting, {pass, nil}, fn id, {pass, nil} ->
        case status.(id) do
          :behind ->
            {:halt, {%{pass | passed: Map.delete(pass.passed, id)}, id}}

          :current ->
            {:cont,
             {%{pass | moved: pass.moved ++ [id], passed: Map.delete(pass.passed, id)}, nil}}

          :away ->
            {:cont, {%{pass | passed: Map.put(pass.passed, id, "away")}, nil}}
        end
      end)

    case turn do
      nil -> {%{pass | state: :done}, :done}
      id -> {%{pass | at: id, step: :draining, since: now, failing: nil}, {:drain, id}}
    end
  end

  def next(pass, _status, _now), do: {pass, nil}

  @doc "The machine being moved is drained: it switches now."
  def switching(%__MODULE__{at: id, step: :draining} = pass, id, now \\ now()),
    do: %{pass | step: :switching, since: now}

  @doc "The machine being moved has shown the new software works: its agents are picked up."
  def proved(%__MODULE__{at: id, step: :switching} = pass, id, now \\ now()),
    do: %{pass | step: :picking_up, since: now, failing: nil}

  @doc """
  The machine being moved went back, or did not show the new software
  works, for `why`: its agents are picked up where they are, and then the
  pass stops (`picked_up/2`).
  """
  def failing(%__MODULE__{at: id} = pass, id, why, now \\ now()),
    do: %{pass | step: :picking_up, since: now, failing: why}

  @doc "The agents of the machine being moved carry on: it is moved, or the pass stops there."
  def picked_up(%__MODULE__{at: id, step: :picking_up, failing: nil} = pass, id),
    do: %{pass | moved: pass.moved ++ [id], at: nil, step: nil, since: nil}

  def picked_up(%__MODULE__{at: id, step: :picking_up, failing: why} = pass, id) do
    %{
      pass
      | back: Map.put(pass.back, id, why),
        at: nil,
        step: nil,
        since: nil,
        failing: nil,
        state: :stopped,
        stopped: %{machine: id, why: why}
    }
  end

  def picked_up(pass, _id), do: pass

  @doc """
  The machine being moved is let go untouched, for `why` (`"waiting"`: a
  person's answer would be cut; `"busy"`: an agent is mid-turn and nobody
  pressed; `"work"`: the same of work an agent has in the background; `"away"`: its link dropped before anything was asked of it).
  """
  def pass_over(%__MODULE__{at: id} = pass, id, why)
      when why in ["waiting", "busy", "away", "work"],
      do: %{pass | passed: Map.put(pass.passed, id, why), at: nil, step: nil, since: nil}

  def pass_over(pass, _id, _why), do: pass

  @doc """
  Machine `id` linked: one passed over as away takes its turn, and a pass
  that was done goes on for it. A stopped pass stays stopped.
  """
  def attached(%__MODULE__{state: state} = pass, id) when state in [:going, :done] do
    if pass.passed[id] == "away",
      do: %{pass | passed: Map.delete(pass.passed, id), state: :going},
      else: pass
  end

  def attached(pass, _id), do: pass

  @doc "Machines that are no more are left out."
  def only(%__MODULE__{} = pass, ids) do
    keep = &(&1 in ids)

    pass = %{
      pass
      | order: Enum.filter(pass.order, keep),
        moved: Enum.filter(pass.moved, keep),
        passed: Map.filter(pass.passed, fn {id, _} -> keep.(id) end),
        back: Map.filter(pass.back, fn {id, _} -> keep.(id) end)
    }

    if pass.at && not keep.(pass.at),
      do: %{pass | at: nil, step: nil, since: nil, failing: nil},
      else: pass
  end

  @doc "Whether the pass is taking a machine through its steps, or has more to take."
  def going?(%__MODULE__{state: :going}), do: true
  def going?(_), do: false

  @doc "As kept on disk: plain data."
  def dump(%__MODULE__{} = pass) do
    %{
      "order" => pass.order,
      "moved" => pass.moved,
      "at" => pass.at,
      "step" => pass.step && Atom.to_string(pass.step),
      "since" => pass.since,
      "failing" => pass.failing,
      "passed" => pass.passed,
      "back" => pass.back,
      "state" => Atom.to_string(pass.state),
      "stopped" =>
        pass.stopped && %{"machine" => pass.stopped.machine, "why" => pass.stopped.why},
      "started" => pass.started,
      "by" => Atom.to_string(pass.by)
    }
  end

  @doc "A pass from what `dump/1` kept, or nil."
  def load(%{"order" => order} = m) when is_list(order) do
    at = if is_binary(m["at"]), do: m["at"]
    step = step(m["step"])

    %__MODULE__{
      order: list(order),
      moved: list(m["moved"]),
      at: at && step && at,
      step: at && step,
      since: m["since"],
      failing: if(is_binary(m["failing"]), do: m["failing"]),
      passed: map(m["passed"]),
      back: map(m["back"]),
      state: state(m["state"]),
      stopped:
        case m["stopped"] do
          %{"machine" => id, "why" => why} -> %{machine: id, why: why}
          _ -> nil
        end,
      started: m["started"],
      by:
        case m["by"] do
          "itself" -> :itself
          "roll" -> :roll
          _ -> :hand
        end
    }
  end

  def load(_), do: nil

  defp map(%{} = m), do: m
  defp map(_), do: %{}
  defp list(l) when is_list(l), do: Enum.filter(l, &is_binary/1)
  defp list(_), do: []
  defp step("draining"), do: :draining
  defp step("switching"), do: :switching
  defp step("picking_up"), do: :picking_up
  defp step(_), do: nil
  defp state("done"), do: :done
  defp state("stopped"), do: :stopped
  defp state(_), do: :going

  defp now, do: System.os_time(:second)
end
