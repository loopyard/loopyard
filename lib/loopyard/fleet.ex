defmodule Loopyard.Fleet do
  @moduledoc """
  Everything that is running, in one look: each agent with the Claude process
  behind it, each account with its limits and what was spent on it, and each
  machine.

  Money here is what Claude Code says a turn would have cost at API prices. On
  a subscription nothing is billed per turn; it is the one measure of use that
  can be compared across models, agents and accounts. Codex says no price, so
  its accounts are `priced: false` and their turns are counted in tokens.
  """

  alias Loopyard.{Accounts, Agents, Machines}

  @hour 3_600_000
  @day 24 * @hour
  @week 7 * @day

  # A limit window this full is worth a look before it stops an agent.
  @low 0.8

  # A process that is meant to be working and has printed nothing for this
  # many seconds is worth a look too.
  @quiet 600

  @doc "How full a limit window is before an account counts as running low."
  def low, do: @low

  @doc """
  The fleet as it is now.

    * `agents` — `%{agent, status, model, meter, proc, health, spent}`, where
      `proc` is the runner's report on the process (nil when none is up),
      `health` is `:offline`, `:none`, `:unreported`, `:ok` or `{:quiet, seconds}`, and
      `spent` is `%{hour, day, tokens}`: dollars in the last hour and the last
      24 hours, and the tokens read and written in those 24 hours
    * `accounts` — `%{account, windows, state, agents, working, spent}`, where
      `state` is `:out`, `:low`, `:ok`, `:refused`, `:unread` (Codex, before an agent has said) or `:unknown`, and `spent` is
      `%{day, week}`
    * `machines` — as `Loopyard.Machines.list/0`
    * `spent` — `%{hour, day, week}` across everything
    * `trend` — what was spent across the last seven days, in six-hour
      stretches, oldest first: `[%{at, usd}]`, `at` where each stretch starts
      (account rows carry their own `trend` too)
    * `advice` — whether another account is needed: `:none`, `:first`,
      `{:all_out, resets_at}`, `:all_low` or `{:stranded, [row], row}` (agents
      sitting on accounts that are out, and an account with room)
  """
  def snapshot(now \\ Loopyard.now()) do
    machines = Machines.list()
    procs = procs(machines)
    looks = looks(Agents.list())
    # Accounts whose agent says no price for a turn (Codex).
    unpriced = for a <- Accounts.list(), not Accounts.priced?(a), into: MapSet.new(), do: a.id
    agents = Enum.map(looks, &agent(&1, procs, unpriced, now))
    turns = Enum.flat_map(looks, & &1.spent)
    accounts = Enum.map(Accounts.list(), &account(&1, agents, turns, now))

    %{
      at: now,
      agents: Enum.sort_by(agents, &{rank(&1), String.downcase(&1.agent.name)}),
      accounts: accounts,
      machines: machines,
      spent: %{
        hour: since(turns, now - @hour),
        day: since(turns, now - @day),
        week: since(turns, now - @week)
      },
      trend: trend(turns, now),
      advice: advice(accounts)
    }
  end

  # Each agent's own account of itself. Asked side by side: one that is slow
  # to answer does not hold up the rest, and is shown from what is on record.
  defp looks(agents) do
    agents
    |> Task.async_stream(&look/1, max_concurrency: 16, timeout: 5_000, on_timeout: :kill_task)
    |> Enum.zip(agents)
    |> Enum.map(fn
      {{:ok, %{} = look}, _agent} -> look
      {_slow, agent} -> blank(agent)
    end)
  end

  defp look(agent) do
    case Agents.summary(agent.id) do
      %{agent: _} = summary -> summary
      _ -> blank(agent)
    end
  end

  defp blank(agent),
    do: %{agent: agent, status: Agents.status(agent), meter: %{}, model_now: nil, spent: []}

  # The runners' reports on every process, by the name the process goes by.
  defp procs(machines) do
    for %{vitals: %{"procs" => rows}} <- machines, %{"id" => id} = row <- rows, into: %{} do
      {id, row}
    end
  end

  defp agent(look, procs, unpriced, now) do
    proc =
      case procs[Agents.proc_id(look.agent)] do
        %{"exited" => false} = row -> row
        _ -> nil
      end

    %{
      agent: look.agent,
      # Whether its turns have a price (see `account/4`).
      priced: not MapSet.member?(unpriced, look.agent.account_id),
      status: look.status,
      model: look.model_now || look.agent.model,
      meter: look.meter,
      # Sub-agents and background commands going on inside it.
      going: length(Map.get(look, :going, [])),
      proc: proc,
      health: health(look.status, proc, div(now, 1000)),
      spent: %{
        hour: since(look.spent, now - @hour),
        day: since(look.spent, now - @day),
        tokens: since(look.spent, now - @day, :tokens),
        tokens_day: since(look.spent, now - @day, :tokens)
      },
      # The last day hour by hour, oldest first: what its turns cost.
      hours: hourly(look.spent, now)
    }
  end

  @doc "Turns' spend over the last 24 hours, hour by hour, oldest first."
  def hourly(turns, now) do
    start = now - @day

    sums =
      turns
      |> Enum.filter(&(is_integer(&1.at) and &1.at >= start and &1.at <= now))
      |> Enum.group_by(&min(div(&1.at - start, @hour), 23), & &1.usd)

    for i <- 0..23, do: sums |> Map.get(i, []) |> Enum.sum()
  end

  defp health(%{online: false}, _proc, _now), do: :offline
  defp health(%{phase: :idle}, nil, _now), do: :none
  # A process is known to be up, and its runner has not reported on it yet.
  defp health(_status, nil, _now), do: :unreported

  defp health(%{phase: :working, waiting: false}, proc, now) do
    case now - (proc["last_output_at"] || proc["started_at"] || now) do
      quiet when quiet >= @quiet -> {:quiet, quiet}
      _ -> :ok
    end
  end

  defp health(_status, _proc, _now), do: :ok

  # What needs a person comes first, then what is working, then the rest.
  defp rank(%{status: %{online: false}}), do: 0
  defp rank(%{status: %{waiting: true}}), do: 0
  defp rank(%{health: {:quiet, _}}), do: 1
  defp rank(%{status: %{phase: phase}}) when phase in [:working, :starting, :stopping], do: 2
  defp rank(%{proc: %{}}), do: 3
  defp rank(_), do: 4

  defp account(account, agents, turns, now) do
    windows = Accounts.windows(account)
    mine = Enum.filter(agents, &(&1.agent.account_id == account.id))
    spent = Enum.filter(turns, &(&1.account == account.id))

    %{
      account: account,
      windows: windows,
      state:
        cond do
          Accounts.refused?(account) -> :refused
          Accounts.out?(account) -> :out
          Enum.any?(windows, &(&1.used >= @low)) -> :low
          # Codex's limits are heard only from its agents as they run.
          windows == [] and not Accounts.checkable?(account) -> :unread
          windows == [] -> :unknown
          true -> :ok
        end,
      agents: length(mine),
      working: Enum.count(mine, &(&1.status.phase in [:working, :starting])),
      # Whether what its turns cost is known: Claude says, Codex does not,
      # and its turns are counted by their tokens instead.
      priced: Accounts.priced?(account),
      spent: %{
        day: since(spent, now - @day),
        week: since(spent, now - @week),
        tokens_day: since(spent, now - @day, :tokens),
        tokens_week: since(spent, now - @week, :tokens)
      },
      trend: trend(spent, now)
    }
  end

  @doc """
  What a process takes in memory, in kB: its whole tree when its runner says
  so, otherwise the process alone (a runner built before trees were counted),
  or nil when there is no figure.
  """
  def footprint(%{"tree_rss_kb" => kb}) when is_integer(kb), do: kb
  def footprint(%{"rss_kb" => kb}) when is_integer(kb), do: kb
  def footprint(_proc), do: nil

  @doc """
  A machine's resources, from a snapshot and one of its machines:

    * `agents` — the snapshot's agent rows that live on it, those taking the
      most memory first
    * `up`, `processes` — Claude processes up, and every process under them
    * `agents_kb` — the memory those processes take
    * `load`, `cores` — the one-minute load average and the cores it is
      spread over
    * `total_kb`, `used_kb` — the machine's memory and how much is in use
    * `disk` — how full its disk is, 0 to 1
    * `disk_tone` — `:warn` or `:bad` when little is free (`Loopyard.Vitals.disk_tone/1`)
    * `runner_kb` — the runner's own memory

  Anything its runner did not report is nil: a runner built before a figure
  existed does not send it.
  """
  def machine(fleet, m) do
    vitals = m.vitals || %{}
    procs = for %{"exited" => false} = proc <- vitals["procs"] || [], do: proc

    agents =
      fleet.agents
      |> Enum.filter(&(&1.agent.machine_id == m.machine.id))
      |> Enum.sort_by(&(-(footprint(&1.proc) || 0)))

    %{
      agents: agents,
      up: length(procs),
      processes: Enum.sum(Enum.map(procs, &(&1["tree_procs"] || 1 + (&1["children"] || 0)))),
      agents_kb: Enum.sum(for proc <- procs, kb <- [footprint(proc)], is_integer(kb), do: kb),
      load:
        case vitals["load"] do
          [one | _] when is_number(one) -> one
          _ -> nil
        end,
      cores: m.facts["cores"],
      total_kb: vitals["mem_total_kb"],
      used_kb: vitals["mem_used_kb"],
      disk: Loopyard.Vitals.disk_used(disk_of(vitals)),
      disk_tone: Loopyard.Vitals.disk_tone(disk_of(vitals)),
      runner_kb: if(is_integer(vitals["runner_memory"]), do: div(vitals["runner_memory"], 1024))
    }
  end

  defp disk_of(vitals),
    do: %{disk_total_kb: vitals["disk_total_kb"], disk_free_kb: vitals["disk_free_kb"]}

  @doc """
  Whether another account is needed, from the accounts' rows: `:first` when
  there is none, `{:all_out, resets_at}` when every one is at its limit,
  `:all_low` when none has room to spare, `{:stranded, rows, to}` when agents
  sit on accounts that are out while `to` has room, otherwise `:none`.
  """
  def advice([]), do: :first

  def advice(accounts) do
    {out, usable} = Enum.split_with(accounts, &(&1.state == :out))
    roomy = Enum.reject(usable, &(&1.state == :low))
    stranded = Enum.filter(out, &(&1.agents > 0))

    cond do
      usable == [] -> {:all_out, out |> Enum.map(&resets/1) |> Enum.min()}
      roomy == [] -> :all_low
      stranded != [] -> {:stranded, stranded, hd(roomy)}
      true -> :none
    end
  end

  defp resets(%{account: %{limits: %{"resetsAt" => at}}}) when is_integer(at), do: at
  defp resets(_), do: nil

  @stretch 6 * @hour

  @doc "Turns' spend over the last week in six-hour stretches, oldest first: `[%{at, usd, tokens}]`."
  def trend(turns, now) do
    start = now - @week

    sums =
      turns
      |> Enum.filter(&(is_integer(&1.at) and &1.at >= start and &1.at <= now))
      |> Enum.group_by(
        &min(div(&1.at - start, @stretch), div(@week, @stretch) - 1),
        &{&1.usd, &1.tokens}
      )

    for i <- 0..(div(@week, @stretch) - 1) do
      stretch = Map.get(sums, i, [])

      %{
        at: start + i * @stretch,
        usd: stretch |> Enum.map(&elem(&1, 0)) |> Enum.sum(),
        tokens: stretch |> Enum.map(&elem(&1, 1)) |> Enum.sum()
      }
    end
  end

  # What the turns since `from` add up to.
  defp since(turns, from, what \\ :usd) do
    turns
    |> Enum.filter(&(is_integer(&1.at) and &1.at >= from))
    |> Enum.map(&Map.fetch!(&1, what))
    |> Enum.sum()
  end
end
