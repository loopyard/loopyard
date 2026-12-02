defmodule LoopyardRunner.Vitals do
  @moduledoc """
  A short health report to the mothership every few seconds: each process's
  pid, memory, line count and when it last printed, plus the machine's load.
  Numbers only; the mothership decides what any of it means.
  """
  use GenServer

  alias LoopyardRunner.{Link, OS, Procs}

  @every 5_000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "The report as it would be sent now."
  def report do
    rows = Procs.vitals()
    memory = rss(Enum.map(rows, & &1["os_pid"]))

    Map.merge(OS.load(), %{
      "at" => System.system_time(:second),
      "procs" => Enum.map(rows, &Map.put(&1, "rss_kb", Map.get(memory, &1["os_pid"])))
    })
  end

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

  defp rss([]), do: %{}

  defp rss(pids) do
    args = ["-o", "pid=,rss=", "-p", Enum.map_join(pids, ",", &Integer.to_string/1)]

    case System.cmd("ps", args, stderr_to_stdout: true) do
      {out, _} ->
        for line <- String.split(out, "\n", trim: true),
            [pid, kb] <- [String.split(line, " ", trim: true)],
            {pid, ""} <- [Integer.parse(pid)],
            {kb, ""} <- [Integer.parse(kb)],
            into: %{},
            do: {pid, kb}
    end
  rescue
    _ -> %{}
  end
end
