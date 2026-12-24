defmodule Loopyard.Updates.Machine do
  @moduledoc """
  The three steps a machine is taken through to be brought up to date
  (`Loopyard.Updates`, one machine at a time), and how it stands. Each
  step is small and uses what was already there:

    * **Drain** (`drain/2`, `drained?/1`): every agent there is held still
      (`Loopyard.Agents.pause/2`): working ones leave a note and stop,
      ones waiting on a person are left as they are. When only a coding
      agent's version changes (the runner stays), agents already on it
      are left alone.
    * **Switch** (`switch/2`, `proof/1`): the machine is told to take what
      waits for it now: this server's program on its own machine
      (`Loopyard.LocalRunner`), its bundle over the kernel link
      (`Loopyard.KernelLink`) or its program over the machine link
      (`Loopyard.Machines.offer_build/2`), and the coding agent versions
      named for every machine (`Loopyard.Harnesses`). Proven once its
      runner is attached on what this server offers and each named coding
      agent version is there and runs. Its own safety (keepers, the
      watchdog, going back) is as it was: one that went back fails the
      proof.
    * **Pick up** (`pick_up/1`, `picked_up?/1`): each agent held carries
      on (`Loopyard.Agents.pick_up/1`).

  `look/1` says how a machine stands, for the pass and the Machines page.
  """

  alias Loopyard.{Accounts, Agents, AgentVersions, Harnesses, Installs, Kernels, Machines}

  @doc "Every machine, in the order a pass takes them: this server's own, then as they joined."
  def order do
    Machines.list()
    |> Enum.map(& &1.machine)
    |> Enum.sort_by(&{not &1.local, &1.created_at || 0, &1.id})
    |> Enum.map(& &1.id)
  end

  @doc """
  What this server offers a machine's runner now, as one word: its bundle
  and its program. A deploy that changes either is another offer, which
  each machine takes only in its turn (`Loopyard.Updates.may_take?/1`).
  """
  def offer_key do
    bundle = with(%{hash: hash} <- Loopyard.Bundle.current(), do: hash, else: (_ -> "-"))
    "#{bundle}/#{Loopyard.LocalRunner.build() || "-"}"
  end

  @doc "What machine `id` is called."
  def name(id), do: with(%{name: name} <- Machines.get(id), do: name, else: (_ -> "A machine"))

  @doc """
  How machine `id` stands: `%{attached:, software:, agents:, behind:,
  back:}`, or nil when there is no such machine.

    * `software`: nil when it runs what this server offers, else `%{to:,
      back:}`: what waits for it, and why it went back from it (or nil).
    * `agents`: for each coding agent it is behind on, `%{title:, to:,
      failed:}`: the version every machine runs is not there (`failed`:
      why it could not be fetched or does not run, or nil), or an agent
      there still runs an older one.
    * `behind`: what it is behind on, in words, for a line.
    * `back`: why it went back, when it did.
  """
  def look(id) do
    with %{} = m <- machine(id) do
      software = software(m)
      agents = if m.attached, do: coding_agents(m), else: []

      %{
        attached: m.attached,
        software: software,
        agents: agents,
        behind: List.wrap(software && software.to) ++ Enum.map(agents, &"#{&1.title} #{&1.to}"),
        back: software && software.back
      }
    end
  end

  defp machine(id), do: Enum.find(Machines.list(), &(&1.machine.id == id))

  # What this server offers the machine's runner, when it runs another.
  defp software(%{machine: %{local: true}} = m) do
    if m.attached and Loopyard.LocalRunner.outdated?(m.facts),
      do: %{to: "Loopyard #{Loopyard.LocalRunner.build()}", back: nil}
  end

  defp software(%{machine: %{id: id}} = m) do
    cond do
      Machines.kernel_here?(id) -> bundle(Kernels.get(id), Loopyard.Bundle.current())
      m.attached -> program(m.facts)
      true -> nil
    end
  end

  defp bundle(%{running: running, step: step}, %{hash: hash, name: name})
       when running != hash do
    back =
      case step do
        {:rolled_back, ^hash, _to, why} -> "It went back from #{name}: #{why}"
        {:refused, ^hash, _why, reason} -> "It did not take #{name}: #{reason}"
        _ -> nil
      end

    %{to: "software #{name}", back: back}
  end

  defp bundle(_kernel, _bundle), do: nil

  defp program(%{"build" => had, "program" => program} = facts)
       when is_binary(had) and is_binary(program) do
    with true <- Machines.program_differs?(facts),
         %{build: build} when build != had <- Loopyard.Builds.offer(program) do
      back =
        case facts["update"] do
          %{"state" => "failed"} = u ->
            "Loopyard #{build} did not start there" <>
              if(is_binary(u["reason"]), do: ": " <> u["reason"], else: "")

          _ ->
            nil
        end

      %{to: "Loopyard #{build}", back: back}
    else
      _ -> nil
    end
  end

  defp program(_facts), do: nil

  # The coding agents the machine is behind on: the version every machine
  # runs is not there, or an agent there still runs an older one.
  defp coding_agents(m) do
    running = running(m.machine.id)

    for provider <- Installs.providers(),
        kind = provider.kind,
        to = AgentVersions.fleet(kind),
        is_binary(to),
        entry = coding_agent(m, kind, provider.cli, to, running),
        do: entry
  end

  defp coding_agent(m, kind, title, to, running) do
    case Harnesses.standing(m, kind) do
      {:fetching, _have} ->
        %{title: title, to: to, failed: nil}

      {:failed, reason} ->
        %{title: title, to: to, failed: reason || "It could not be fetched."}

      :on ->
        cond do
          runs(m.facts, kind, to) == false ->
            %{title: title, to: to, failed: "It is there, but does not run."}

          Enum.any?(running, fn {k, v} -> k == kind and older?(v, to) end) ->
            %{title: title, to: to, failed: nil}

          true ->
            nil
        end

      _ ->
        nil
    end
  end

  defp runs(facts, kind, v), do: Harnesses.runs(facts, kind, v)

  # The coding agent and version of each agent running there that is not
  # waiting on a person: `{kind, version}`.
  defp running(id) do
    for agent <- agents(id),
        status = Agents.status(agent),
        status.phase in [:ready, :working],
        not status.waiting,
        is_binary(status[:version]),
        do: {AgentVersions.kind(Accounts.get(agent.account_id)), status.version}
  end

  defp older?(a, b), do: LoopyardRunner.Tools.compare(a, b) == :lt

  defp agents(id), do: Enum.filter(Agents.list(), &(&1.machine_id == id))

  # --- drain ---

  @doc """
  Hold every agent on machine `id` still. `mode` is `:hand` or `:quiet`
  (never mid-turn). `:ok`, or `{:pass_over, why}`: `"busy"` (`:quiet`,
  and an agent is mid-turn) or `"waiting"` (the switch would cut what an
  agent waits on a person for: an approval its runner holds, or a
  process no keeper holds).
  """
  # A deploy's runner code, rolled out by itself: nobody is held. The
  # machine is taken only when its switch would cut nothing (every
  # process there is held by a keeper, and no agent waits on an answer its
  # runner holds), and is otherwise left for when that is so.
  def drain(id, :roll), do: if(ready?(id), do: :ok, else: {:pass_over, "waiting"})

  def drain(id, mode) do
    agents = agents(id)
    statuses = Enum.map(agents, &{&1, Agents.status(&1)})

    cond do
      mode == :quiet and
          Enum.any?(statuses, fn {_, s} -> s.phase == :working and not s.waiting end) ->
        {:pass_over, "busy"}

      cuts?(id) and Enum.any?(statuses, fn {a, s} -> s.waiting and cut?(id, a, s) end) ->
        {:pass_over, "waiting"}

      true ->
        # Its runner stays as it is: an agent already on the version every
        # machine runs has nothing to stop for.
        moving = if cuts?(id), do: statuses, else: Enum.reject(statuses, &on_named?/1)
        results = Enum.map(moving, fn {agent, _} -> Agents.pause(agent.id, mode) end)
        if :busy in results, do: {:pass_over, "busy"}, else: :ok
    end
  end

  # Whether the machine's runner stops for this update.
  defp cuts?(id), do: match?(%{software: %{}}, look(id))

  # The agent's process runs the version named for every machine.
  defp on_named?({agent, status}) do
    version = status[:version]

    is_binary(version) and
      version == AgentVersions.fleet(AgentVersions.kind(Accounts.get(agent.account_id)))
  end

  # An approval the runner holds for the agent is cut when the runner
  # stops; so is a process no keeper holds.
  defp cut?(id, agent, status),
    do: (status[:proposals] || 0) > 0 or not kept?(id, Agents.proc_id(agent))

  defp kept?(id, proc) do
    case machine(id) do
      %{vitals: %{"procs" => rows}} when is_list(rows) ->
        Enum.any?(rows, &(is_map(&1) and &1["id"] == proc and &1["kept"] == true))

      _ ->
        false
    end
  end

  @doc """
  Whether machine `id` can take new runner code now with nothing cut: it
  has said what it runs (its vitals), every process there is held by a
  keeper, and no agent waits on an answer its runner holds.
  """
  def ready?(id) do
    case machine(id) do
      %{attached: true, vitals: %{"procs" => rows}} when is_list(rows) ->
        Enum.all?(rows, &(is_map(&1) and (&1["kept"] == true or &1["exited"] == true))) and
          not Enum.any?(agents(id), &((Agents.status(&1)[:proposals] || 0) > 0))

      _ ->
        false
    end
  end

  @doc """
  The agents on machine `id` whose process is running now, and when:
  what `rolled/2` looks for again after the switch.
  """
  def live(id) do
    %{
      at: System.os_time(:millisecond),
      agents:
        for(
          agent <- agents(id),
          Agents.status(agent).phase in [:ready, :working],
          do: agent.id
        )
    }
  end

  @doc """
  Whether machine `id` has shown the runner code it took in its turn
  works: `:proven` once its runner is attached on what this server offers
  and every agent that was running there (`live/1`) has been picked up by
  the new runner, `{:failed, why}` when it went back or a process was lost
  in the switch, else `:waiting`.
  """
  def rolled(id, live) do
    case look(id) do
      nil ->
        {:failed, "The machine is gone."}

      %{back: back} when is_binary(back) ->
        {:failed, back}

      %{attached: false} ->
        :waiting

      %{software: %{}} ->
        :waiting

      _ ->
        cond do
          Enum.any?(agents(id), &(Agents.status(&1).online == false)) ->
            :waiting

          (lost = lost(live)) != [] ->
            names = lost |> Enum.map(& &1.name) |> Enum.join(", ")

            {:failed,
             "Its new runner did not take back #{if length(lost) == 1, do: "an agent's process", else: "#{length(lost)} agents' processes"} (#{names})."}

          true ->
            :proven
        end
    end
  end

  # The agents whose process the runner no longer had after the switch
  # (their record says so, since the switch began).
  defp lost(%{at: at, agents: ids}) do
    for id <- ids,
        %{} = agent <- [Agents.get(id)],
        Agents.status(agent).phase == :idle,
        Loopyard.Agents.Log.read(id)
        |> Enum.take(-30)
        |> Enum.any?(&(&1["k"] == "note" and &1["e"] == "gone" and (&1["t"] || 0) >= at)),
        do: agent
  end

  defp lost(_), do: []

  @doc """
  Whether machine `id`, given its turn, says it waits for its agents
  before it switches (a process started there since it was looked at).
  """
  def waits?(id) do
    case machine(id) do
      %{machine: %{local: true}, facts: %{"update" => %{"state" => "waiting"}}} -> true
      %{facts: %{"update" => %{"state" => "waiting"}}} -> true
      _ -> match?(%{step: {:waiting, _}}, Kernels.get(id))
    end
  end

  @doc "How many agents on machine `id` are still coming to a stopping place."
  def draining(id),
    do: Enum.count(agents(id), &(Agents.status(&1)[:update] == :draining))

  @doc """
  How many agents on machine `id` are being let finish what they are at
  before anything is asked of them: what Stop now (`hurry/1`) skips.
  """
  def finishing(id), do: Enum.count(agents(id), &(Agents.status(&1)[:finishing] == true))

  @doc "Stop now: the agents on machine `id` being let finish are interrupted and asked for their notes."
  def hurry(id) do
    for agent <- agents(id), Agents.status(agent)[:finishing] == true, do: Agents.hurry(agent.id)
    :ok
  end

  @doc "Whether every agent on machine `id` is held."
  def drained?(id), do: draining(id) == 0

  @doc "Whether no agent on machine `id` is mid-turn (one waiting on a person is not)."
  def quiet?(id) do
    Enum.all?(agents(id), fn agent ->
      status = Agents.status(agent)
      status.phase not in [:working, :starting, :stopping] or status.waiting
    end)
  end

  # --- switch ---

  @doc """
  Tell machine `id` to take what waits for it now. `by` `:hand` also
  offers again what it went back from, or a coding agent version that
  could not be fetched or did not run (Try again): `:retried` then, since
  what it says of having failed is from before, until it has tried. Else
  `:ok`.
  """
  # Its turn in the roll: offered what waits for it, to take when nothing
  # would be cut. Nothing is forced and nothing is tried again.
  def switch(id, :roll) do
    with %{software: %{}} <- look(id), do: Machines.offer_build(id, :idle)
    :ok
  end

  def switch(id, by) do
    case look(id) do
      %{attached: attached, software: software, agents: agents} ->
        result = if software, do: take(id, software, by), else: :ok
        # Named again, its runner fetches and asks afresh what failed.
        if attached, do: Harnesses.attached(id)
        if by == :hand and Enum.any?(agents, & &1.failed), do: :retried, else: result

      nil ->
        :ok
    end
  end

  defp take(id, software, by) do
    local? = match?(%{local: true}, Machines.get(id))
    retry? = is_binary(software.back) and by == :hand and not local?
    if retry?, do: Machines.offer_build(id, :retry)
    Machines.offer_build(id, :now)
    if retry?, do: :retried, else: :ok
  end

  @doc """
  Whether machine `id` has shown what it took works: `:proven` (its runner
  is attached on what this server offers, and each named coding agent
  version is there and runs), `{:failed, why}` (it went back, or a
  version could not be fetched or does not run) or `:waiting`.
  """
  def proof(id) do
    case look(id) do
      nil ->
        {:failed, "The machine is gone."}

      %{back: back} when is_binary(back) ->
        {:failed, back}

      %{attached: false} ->
        :waiting

      %{software: %{}} ->
        :waiting

      %{agents: agents} ->
        case Enum.find(agents, & &1.failed) do
          %{title: title, to: to, failed: why} ->
            {:failed, "#{title} #{to} is not ready: #{why}"}

          nil ->
            # Agents still on an older version are moved by the pick up.
            if fetching?(id), do: :waiting, else: :proven
        end
    end
  end

  # A named version is still being fetched there, or is there and its
  # runner has not yet said whether it runs.
  defp fetching?(id) do
    m = machine(id)

    Enum.any?(AgentVersions.kinds(), fn kind ->
      case Harnesses.standing(m, kind) do
        {:fetching, _} -> true
        :on -> runs(m.facts, kind, AgentVersions.fleet(kind)) == :unsaid
        _ -> false
      end
    end)
  end

  # --- pick up ---

  @doc "Let every agent held on machine `id` carry on."
  def pick_up(id) do
    for agent <- agents(id),
        agent.paused != nil or Agents.status(agent)[:update] != nil,
        do: Agents.pick_up(agent.id)

    :ok
  end

  @doc "Whether no agent on machine `id` is held, or coming back, any more."
  def picked_up?(id), do: Enum.all?(agents(id), &(Agents.status(&1)[:update] == nil))

  @doc "Let every held agent carry on, but those on machine `except` (nil for none)."
  def release(except) do
    for %{paused: %{}} = agent <- Agents.list(),
        agent.machine_id != except,
        do: Agents.pick_up(agent.id)

    :ok
  end
end
