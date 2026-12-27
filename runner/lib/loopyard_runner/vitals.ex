defmodule LoopyardRunner.Vitals do
  @moduledoc """
  A short health report to the mothership every ten seconds.

  About the machine: its load, logical CPUs (`cpus`) and each one's use
  since the last report (`per_cpu`, percent), memory
  (`mem_total_kb`, `mem_used_kb`, `mem_available_kb`) and the runner's own
  memory. About each process: its pid, line count and when it last printed,
  and what its whole process tree takes (`tree_rss_kb`, `tree_cpu`,
  `tree_procs`, `rss_kb` for the root alone).

  The process table is read only while there are processes
  (`LoopyardRunner.Usage`), and CPU is measured between two reads: the first
  report after the processes appear has no CPU figures yet. With it comes
  `cpu`, every process on the machine together. Both are percent of one
  core.

  Numbers only; the mothership decides what any of it means. A mothership
  reads every key as optional: a runner built before one was added does not
  send it.
  """
  use GenServer

  alias LoopyardRunner.{Link, OS, Procs, Usage}

  @every 10_000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc """
  The report, and the look at the process table to measure the next one
  against (nil when there are no processes and none was taken).
  """
  def report(before \\ nil) do
    rows = Procs.vitals()

    {usage, cpu, look} =
      case Enum.filter(rows, &(&1["exited"] == false)) do
        [] ->
          {%{}, nil, nil}

        _running ->
          look = Usage.look()
          roots = Enum.map(rows, & &1["os_pid"])
          {Usage.trees(roots, look, before), Usage.machine_cpu(look, before), look}
      end

    report =
      OS.load()
      |> Map.merge(OS.per_cpu())
      |> Map.merge(OS.memory())
      |> Map.merge(OS.disk())
      |> Map.merge(%{
        "at" => System.system_time(:second),
        "every" => div(@every, 1000),
        "procs" => Enum.map(rows, &Map.merge(&1, usage_of(usage, &1["os_pid"]))),
        # This end's side of its links, for the machine page's Wire section.
        "link" => LoopyardRunner.WireMeter.report(link_peer()),
        # What the boot layer under it does or waits for, and how the link
        # its software comes over stands, for the machine page's update line.
        "software" => LoopyardRunner.UnderKernel.standing(),
        # What it offers now (`LoopyardRunner.Abilities`): Screen Sharing
        # turned on or off at this Mac shows without a restart.
        "services" => LoopyardRunner.Abilities.offered()
      })

    {if(cpu, do: Map.put(report, "cpu", cpu), else: report), look}
  end

  # The machine link's connection now, or nil (no link, or not up).
  defp link_peer do
    case GenServer.whereis(Link) do
      nil -> nil
      link -> GenServer.call(link, :peer, 1_000) || nil
    end
  catch
    :exit, _ -> nil
  end

  # A process `ps` no longer lists still says it has no memory figure.
  defp usage_of(usage, pid), do: Map.get(usage, pid, %{"rss_kb" => nil})

  @impl true
  def init(nil) do
    Process.send_after(self(), :tick, @every)
    {:ok, nil}
  end

  @impl true
  def handle_info(:tick, before) do
    Process.send_after(self(), :tick, @every)
    {report, look} = report(before)
    Link.push({:vitals, report})
    {:noreply, look}
  end
end
