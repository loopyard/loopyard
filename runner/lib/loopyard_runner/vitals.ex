defmodule LoopyardRunner.Vitals do
  @moduledoc """
  A short health report to the mothership every few seconds: each process's
  pid, memory, line count and when it last printed, what its whole process
  tree takes (`tree_rss_kb`, `tree_cpu`, `tree_procs`), plus the machine's
  load and memory (`mem_total_kb`, `mem_used_kb`). Numbers only; the
  mothership decides what any of it means. A mothership reads every key as
  optional: a runner built before one was added does not send it.
  """
  use GenServer

  alias LoopyardRunner.{Link, OS, Procs}

  @every 5_000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "The report as it would be sent now."
  def report do
    rows = Procs.vitals()
    usage = OS.usage(Enum.map(rows, & &1["os_pid"]))

    OS.load()
    |> Map.merge(OS.memory())
    |> Map.merge(%{
      "at" => System.system_time(:second),
      "procs" => Enum.map(rows, &Map.merge(&1, usage_of(usage, &1["os_pid"])))
    })
  end

  # A process `ps` no longer lists still says it has no memory figure.
  defp usage_of(usage, pid), do: Map.get(usage, pid, %{"rss_kb" => nil})

  @impl true
  def init(nil) do
    Process.send_after(self(), :tick, @every)
    {:ok, nil}
  end

  @impl true
  def handle_info(:tick, state) do
    Process.send_after(self(), :tick, @every)
    Link.push({:vitals, report()})
    {:noreply, state}
  end
end
