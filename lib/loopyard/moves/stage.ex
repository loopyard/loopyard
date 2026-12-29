defmodule Loopyard.Moves.Stage do
  @moduledoc """
  Every stage a move can be in, in one place: what a page says of it, what
  Cancel does then, how long it may last and what happens when that is over,
  what a server that starts again does with it, and which stages may follow.

  `Loopyard.Agents.Server` changes a move's stage in one function, which
  asks `may?/3` first. A move ends in one of two ways and no other
  (`ends/0`): `:arrived` (the agent is on the new machine, and its process
  came up there if one was to be started), or `:put_back` (nothing of it is
  on the new machine and the agent is where it was).

  There are two kinds. `:machine` is a move to another machine
  (`Loopyard.Moves`). `:account` is a change of account on the same machine:
  nothing is carried, so there is nothing to put back.
  """

  @ends [:arrived, :put_back]

  # `cancel`: `:drop` (nothing had begun), `:stay` (the agent goes on where
  # it is), `:wait` (its process is ending; it is started again after),
  # `:put_back` (at once: the carrying is stopped, and what is on the new
  # machine is taken away as soon as that machine hears), or nil.
  #
  # `over`, when the time is up: `:put_back`, `:stay`, `:cancel` (given up as
  # Cancel does it), or `:gone` (its process is taken to have ended, which
  # leads on). To another machine nothing is ever packed on that: the machine
  # itself has to say that the process ended, or the folder that is packed may
  # still be written to. `:hold`: it is, once its machine is there and still
  # does not say so; nothing is packed then, and the agent starts again.
  #
  # `restart`, when this server starts again: `:again` (the same stage from
  # its beginning), `:on` (it goes on from there), or `:put_back`.
  @machine [
    queued: %{
      line: "Other moves of %{from} or %{to} go first. This one begins by itself after them.",
      cancel: :drop,
      ms: 43_200_000,
      over: :put_back,
      late: "Other moves were still going after twelve hours.",
      restart: :again,
      next: [:looking, :put_back]
    },
    waiting: %{
      line: "%{from} is being updated. The move begins by itself when that is done.",
      cancel: :drop,
      ms: 3_600_000,
      over: :put_back,
      late: "%{from} was still being updated after an hour.",
      restart: :again,
      next: [:looking, :put_back]
    },
    looking: %{
      line: "Looking at both machines again before it begins.",
      cancel: :drop,
      ms: 600_000,
      over: :put_back,
      late: "The two machines could not be looked at again in time.",
      restart: :again,
      next: [:queued, :waiting, :finishing, :carrying, :put_back]
    },
    finishing: %{
      line: "The agent is coming to a stopping place on %{from}.",
      cancel: :stay,
      # Each wait of the drain has its own time; this is behind all of them.
      ms: :drain,
      over: :stay,
      late: "The agent did not come to a stopping place in time.",
      restart: :put_back,
      next: [:stopping, :carrying, :put_back]
    },
    stopping: %{
      line: "The agent is ending on %{from}.",
      cancel: :wait,
      ms: :wait,
      over: :cancel,
      late: "%{from} did not say that the agent had ended there, so nothing was sent.",
      restart: :on,
      next: [:carrying, :cancelling]
    },
    cancelling: %{
      line: "The agent starts again on %{from} as soon as it has ended.",
      cancel: nil,
      ms: 60_000,
      over: :hold,
      late: nil,
      restart: :on,
      next: [:put_back]
    },
    carrying: %{
      line: "Its folder is on its way to %{to}.",
      cancel: :put_back,
      # Without a word from the carrying, which gives up sooner by itself.
      ms: 300_000,
      over: :put_back,
      late: "Nothing was heard of the carrying for five minutes.",
      restart: :on,
      next: [:paused, :placing, :starting, :arrived, :put_back]
    },
    paused: %{
      line: "Waiting. It goes on from here by itself.",
      cancel: :put_back,
      ms: :wait,
      over: :put_back,
      late: "It was waited for as long as a move waits.",
      restart: :on,
      next: [:carrying, :placing, :starting, :arrived, :put_back]
    },
    placing: %{
      line: "All of it is on %{to}, checked. It is being put in place.",
      cancel: :put_back,
      ms: 300_000,
      over: :put_back,
      late: "%{to} did not say in time that all of it was put in place.",
      restart: :on,
      next: [:paused, :carrying, :starting, :arrived, :put_back]
    },
    starting: %{
      line: "All of it is in place. The agent is starting on %{to}.",
      cancel: :put_back,
      ms: 600_000,
      over: :put_back,
      late: "It did not start on %{to} within ten minutes.",
      restart: :on,
      next: [:arrived, :put_back]
    }
  ]

  @account [
    interrupting: %{
      line: "The agent is being interrupted.",
      cancel: nil,
      ms: 20_000,
      over: :stop,
      late: nil,
      restart: :put_back,
      next: [:draining, :stopping, :put_back]
    },
    draining: %{
      line: "The agent is noting where it is.",
      cancel: nil,
      ms: 180_000,
      over: :stop,
      late: nil,
      restart: :put_back,
      next: [:stopping, :put_back]
    },
    stopping: %{
      line: "The agent is ending.",
      cancel: nil,
      ms: 20_000,
      over: :gone,
      late: nil,
      restart: :put_back,
      next: [:starting, :arrived, :put_back]
    },
    starting: %{
      line: "The agent is starting on the other account.",
      cancel: nil,
      # Its machine may be away or fetching its coding agent.
      ms: 600_000,
      over: :arrived,
      late: nil,
      restart: :arrived,
      next: [:arrived, :put_back]
    }
  ]

  # Where a move may begin; `:stopping` to `:starting` as a
  # server that starts again goes on with one that was there.
  @begins %{
    machine: [
      :queued,
      :waiting,
      :finishing,
      :stopping,
      :cancelling,
      :carrying,
      :placing,
      :starting
    ],
    account: [:interrupting, :stopping]
  }

  def kinds, do: [:machine, :account]
  def ends, do: @ends
  def begins(kind), do: @begins[kind]
  def all(kind), do: Keyword.keys(table(kind))
  def spec(kind, stage), do: Keyword.fetch!(table(kind), stage)

  @doc "Whether a move may go from `from` (nil: not begun) to `to`."
  def may?(kind, nil, to), do: to in begins(kind)

  def may?(kind, from, to) do
    case Keyword.fetch(table(kind), from) do
      {:ok, spec} -> to in spec.next
      :error -> false
    end
  end

  @doc "What a page says of a stage of a move, as `plan` names its machines."
  def line(kind, stage, plan), do: named(spec(kind, stage).line, plan)

  @doc "Why a move whose stage took too long did not happen."
  def late(kind, stage, plan) do
    case spec(kind, stage).late do
      nil -> nil
      text -> named(text, plan)
    end
  end

  @doc "What Cancel does in a stage; nil when there is nothing left to cancel."
  def cancel(kind, stage), do: spec(kind, stage).cancel

  @doc "How long a stage may take, in ms. For the three that carry: without a word."
  def timeout(kind, stage) do
    case Application.get_env(:loopyard, :move_stage_ms, %{})[stage] || spec(kind, stage).ms do
      ms when is_integer(ms) -> ms
      :drain -> Loopyard.Agents.Pause.longest() + 30_000
      :wait -> Loopyard.Moves.wait_ms() + 60_000
    end
  end

  @doc "The stages in which its folder is being carried (`Loopyard.Moves.start/2`)."
  def carries?(stage), do: stage in [:carrying, :paused, :placing]

  defp table(:machine), do: @machine
  defp table(:account), do: @account

  defp named(text, plan) do
    text
    |> String.replace("%{from}", to_string(plan["from_name"]))
    |> String.replace("%{to}", to_string(plan["to_name"]))
  end
end
