defmodule Loopyard.Vitals do
  @moduledoc """
  What each machine and each agent takes in CPU and memory, now and over the
  last half hour, from the runners' vitals reports. Kept in memory only: a
  restart starts the history again.

  Read with `machine/1`, `machines/0` and `agent/1`. Shapes, all plain data,
  numbers nil when a runner did not say them (one built before they existed):

  A machine:

      %{
        id: "local",
        at: 1_765_000_000_000,          # when its last report arrived, ms
        cpus: 10,                       # logical CPUs
        load: 2.4,                      # one-minute load average
        cpu: 145.0,                     # every process, % of one core
        mem_total_kb: ..., mem_used_kb: ..., mem_available_kb: ...,
        disk_total_kb: ..., disk_free_kb: ...,   # the disk agents work on
        headroom: %{cpus: 8.6, mem_kb: ...},   # what a new agent could have
        agents: ["agent id", ...],      # agents in its last report
        history: [%{at: ms, cpu: 145.0, load: 2.4, mem_used_kb: ..., disk_used_kb: ...}, ...]
                                        # oldest first
      }

  An agent (its Claude Code process and everything under it):

      %{
        id: "agent id", machine: "local", proc: "agent id.3",
        at: ms,                         # its last sample
        now: true,                      # in its machine's last report
        cpu: 12.0, rss_kb: 491_520, procs: 4,
        history: [%{at: ms, cpu: 12.0, rss_kb: 491_520}, ...]     # oldest first
      }

  Headroom is what is left for one more agent: CPUs not busy (from `cpu`, or
  the load when the runner does not measure CPU) and available memory. A
  scheduler would compare it with agents' histories.

  A change is said on the "vitals" topic as `{:vitals, machine_id}`, once
  per report.
  """
  use GenServer

  @topic "vitals"
  @table :loopyard_vitals
  @keep_ms :timer.minutes(30)

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  def subscribe, do: Loopyard.subscribe(@topic)

  @doc "Take a runner's report from machine `id`, as it arrived (at `now`, in ms)."
  def record(id, report, now \\ Loopyard.now()) when is_map(report),
    do: GenServer.cast(__MODULE__, {:record, id, report, now})

  @doc "Forget a machine and its agents' samples there."
  def forget(id), do: GenServer.cast(__MODULE__, {:forget, id})

  @doc "A machine's figures and history, or nil when no report has come."
  def machine(id), do: lookup({:machine, id})

  @doc """
  How full a machine's disk is, 0.0 to 1.0, from its figures (`machine/1`),
  or nil when its runner did not say. A full disk stops agents, builds and
  the server's own writes, so it is shown wherever CPU and memory are.
  """
  def disk_used(%{disk_total_kb: total, disk_free_kb: free})
      when is_number(total) and total > 0 and is_number(free),
      do: min(max((total - free) / total, 0.0), 1.0)

  def disk_used(_vitals), do: nil

  @low_disk_kb 50 * 1_048_576
  @full_disk_kb 20 * 1_048_576

  @doc """
  Whether a machine's disk is running out: `:bad` under 20 GB free, `:warn`
  under 50 GB, otherwise nil. Judged by what is free, not by share: a few
  percent of a large disk is still plenty (94% of 1.8 TB leaves 110 GB), and
  a few gigabytes are not, however large the disk.
  """
  def disk_tone(%{disk_total_kb: total, disk_free_kb: free})
      when is_number(total) and total > 0 and is_number(free) do
    cond do
      free < @full_disk_kb -> :bad
      free < @low_disk_kb -> :warn
      true -> nil
    end
  end

  def disk_tone(_vitals), do: nil

  @doc "Every machine that has reported."
  def machines do
    for {{:machine, _id}, machine} <- :ets.tab2list(@table), do: machine
  rescue
    ArgumentError -> []
  end

  @doc "An agent's figures and history, or nil when it has none in the last half hour."
  def agent(id), do: lookup({:agent, id})

  defp lookup(key) do
    case :ets.lookup(@table, key) do
      [{_, value}] -> value
      [] -> nil
    end
  rescue
    ArgumentError -> nil
  end

  # --- server ---

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :set, :protected, read_concurrency: true])
    {:ok, nil}
  end

  @impl true
  def handle_cast({:record, id, report, now}, state) do
    put(id, report, now)
    Loopyard.broadcast(@topic, {:vitals, id})
    {:noreply, state}
  end

  def handle_cast({:forget, id}, state) do
    :ets.delete(@table, {:machine, id})
    :ets.match_delete(@table, {{:agent, :_}, %{machine: id}})
    Loopyard.broadcast(@topic, {:vitals, id})
    {:noreply, state}
  end

  defp put(id, report, now) do
    since = now - @keep_ms
    machine = machine(id)
    agents = samples(report, id, now, since)

    for {agent_id, sample} <- agents do
      previous = agent(agent_id)
      :ets.insert(@table, {{:agent, agent_id}, sample})

      if is_boolean(sample.tools_connected) and
           not match?(
             %{machine: ^id, proc: proc, tools_connected: connected}
             when proc == sample.proc and connected == sample.tools_connected,
             previous
           ) do
        Loopyard.Agents.tools_status(id, sample.proc, sample.tools_connected)
      end
    end

    # An agent no longer in its machine's report keeps its history for the
    # half hour, and is no longer `now`.
    for {{:agent, agent_id}, agent} <- :ets.match_object(@table, {{:agent, :_}, %{machine: id}}),
        not Map.has_key?(agents, agent_id) do
      case Enum.filter(agent.history, &(&1.at >= since)) do
        [] ->
          :ets.delete(@table, {:agent, agent_id})

        history ->
          :ets.insert(@table, {{:agent, agent_id}, %{agent | now: false, history: history}})
      end
    end

    :ets.insert(
      @table,
      {{:machine, id}, machine_figures(id, report, now, since, machine, agents)}
    )

    :ok
  end

  defp machine_figures(id, report, now, since, before, agents) do
    cpus = int(report["cpus"])
    cpu = cpu_sample(report["cpu"], cpus)
    total = int(report["mem_total_kb"])
    used = int(report["mem_used_kb"])

    available =
      int(report["mem_available_kb"]) || if(total && used, do: max(total - used, 0))

    load =
      case report["load"] do
        [one | _] when is_number(one) -> one / 1
        _ -> nil
      end

    disk_total = int(report["disk_total_kb"])
    disk_free = int(report["disk_free_kb"])
    disk_used = if disk_total && disk_free, do: max(disk_total - disk_free, 0)

    point = %{at: now, cpu: cpu, load: load, mem_used_kb: used, disk_used_kb: disk_used}

    %{
      id: id,
      at: now,
      cpus: cpus,
      load: load,
      cpu: cpu,
      mem_total_kb: total,
      mem_used_kb: used,
      mem_available_kb: available,
      disk_total_kb: disk_total,
      disk_free_kb: disk_free,
      headroom: %{
        cpus:
          cond do
            cpus && cpu -> Float.round(max(cpus - cpu / 100, 0.0), 1)
            cpus && load -> Float.round(max(cpus - load, 0.0), 1)
            true -> nil
          end,
        mem_kb: available
      },
      agents: Map.keys(agents),
      history: trim(((before && before.history) || []) ++ [point], since)
    }
  end

  # The agents in a report, by agent id: a process's id is the agent's id and
  # its incarnation (`Loopyard.Agents.proc_id/1`). A process that has exited
  # takes nothing.
  defp samples(report, machine_id, now, since) do
    for %{"id" => proc} = row <- List.wrap(report["procs"]),
        is_binary(proc),
        row["exited"] == false,
        agent_id <- [agent_id(proc)],
        into: %{} do
      cpu = cpu_sample(row["tree_cpu"], report["cpus"])
      rss = int(row["tree_rss_kb"]) || int(row["rss_kb"])

      history =
        case agent(agent_id) do
          # Moved to another machine: what it took there says nothing here.
          %{machine: ^machine_id, history: history} -> history
          _ -> []
        end

      {agent_id,
       %{
         id: agent_id,
         machine: machine_id,
         proc: proc,
         tools_connected: row["tools_connected"],
         at: now,
         now: true,
         cpu: cpu,
         rss_kb: rss,
         procs: int(row["tree_procs"]),
         history: trim(history ++ [%{at: now, cpu: cpu, rss_kb: rss}], since)
       }}
    end
  end

  defp agent_id(proc) do
    case String.split(proc, ".") do
      [id, _incarnation] -> id
      _ -> proc
    end
  end

  defp trim(history, since), do: Enum.drop_while(history, &(&1.at < since))

  defp int(n) when is_integer(n), do: n
  defp int(_), do: nil
  # Older runners can report a lifetime total after a missed process
  # sample. Leave a gap in the graph and use load for headroom.
  defp cpu_sample(n, cpus) when is_number(n) and n >= 0 do
    if not is_integer(cpus) or cpus <= 0 or n <= 100 * cpus, do: n / 1
  end

  defp cpu_sample(_, _), do: nil
end
