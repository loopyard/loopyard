defmodule LoopyardRunner.Usage do
  @moduledoc """
  What each process tree takes of the machine, measured between two looks.

  A look is the whole process table at one moment: by pid, its parent, its
  resident memory and the CPU time it has used so far. One `ps` on macOS
  (`pid,ppid,rss,time,stat`, about 60 ms for 2,000 processes); on Linux the
  same read straight from `/proc/<pid>/stat`, since `ps` there gives CPU time
  in whole seconds only. Zombies are left out.

  CPU is the CPU time used between two looks over the wall time between them,
  in percent of one core (a tree busy on two cores is 200), as `top` says it.
  `ps`'s own `%cpu` is not used: on Linux it is the average since the process
  started, which says nothing about now. A process that started between the
  looks counts all its time; one that ended between them takes what it used
  since the earlier look with it (it is no longer there to ask), so a burst
  of short commands reads a little low.

  Everything here is pure but `look/0`, so it can be tested on text.
  """

  @typedoc "A process: `{parent, rss in kB, CPU seconds used so far}`."
  @type row :: {integer(), non_neg_integer(), float()}
  @type table :: %{integer() => row()}

  @doc "The process table now, with when it was read (monotonic ms). Never raises."
  @spec look() :: {integer(), table()}
  def look do
    table =
      if File.exists?("/proc/self/stat"), do: proc_table(), else: ps_table()

    {System.monotonic_time(:millisecond), table}
  rescue
    _ -> {System.monotonic_time(:millisecond), %{}}
  end

  # --- reading ---

  defp ps_table do
    task =
      Task.async(fn ->
        System.cmd("ps", ["-axo", "pid=,ppid=,rss=,time=,stat="],
          stderr_to_stdout: true,
          env: [{"LC_ALL", "C"}]
        )
      end)

    case Task.yield(task, 5_000) || Task.shutdown(task, :brutal_kill) do
      {:ok, {out, 0}} -> parse_ps(out)
      _ -> %{}
    end
  end

  @doc "A table from `ps -axo pid=,ppid=,rss=,time=,stat=`."
  @spec parse_ps(String.t()) :: table()
  def parse_ps(text) do
    for line <- String.split(text, "\n", trim: true),
        [pid, ppid, rss, time, stat | _] <- [String.split(line, " ", trim: true)],
        not String.starts_with?(stat, "Z"),
        {pid, ""} <- [Integer.parse(pid)],
        {ppid, ""} <- [Integer.parse(ppid)],
        {rss, ""} <- [Integer.parse(rss)],
        secs when is_float(secs) <- [cpu_time(time)],
        into: %{},
        do: {pid, {ppid, rss, secs}}
  end

  @doc """
  CPU time as `ps` writes it, in seconds: `0:01.23` and `125:03.40` on macOS
  (minutes may pass 60), `01:02:03` and `2-01:02:03` on Linux. Nil when it is
  not a time.
  """
  @spec cpu_time(String.t()) :: float() | nil
  def cpu_time(text) do
    {days, clock} =
      case String.split(text, "-", parts: 2) do
        [d, clock] -> {Integer.parse(d), clock}
        [clock] -> {{0, ""}, clock}
      end

    with {days, ""} <- days,
         parts when parts != [] <- String.split(clock, ":"),
         numbers when is_list(numbers) <- numbers(parts) do
      days * 86_400.0 + Enum.reduce(numbers, 0.0, fn n, acc -> acc * 60 + n end)
    else
      _ -> nil
    end
  end

  defp numbers(parts) do
    Enum.reduce_while(parts, [], fn part, acc ->
      case Float.parse(part) do
        {n, ""} -> {:cont, acc ++ [n]}
        _ -> {:halt, nil}
      end
    end)
  end

  defp proc_table do
    {tick, page_kb} = linux_units()

    for entry <- File.ls!("/proc"),
        {pid, ""} <- [Integer.parse(entry)],
        {:ok, text} <- [File.read("/proc/#{pid}/stat")],
        {^pid, row} <- [parse_stat(text, tick, page_kb)],
        into: %{},
        do: {pid, row}
  end

  @doc """
  One `/proc/<pid>/stat` as `{pid, row}`, given clock ticks per second and
  the page size in kB; nil for a zombie or what cannot be read. The command
  name, in parentheses, may itself hold spaces and parentheses, so fields
  are counted from the last `)`.
  """
  @spec parse_stat(String.t(), pos_integer(), pos_integer()) :: {integer(), row()} | nil
  def parse_stat(text, tick, page_kb) do
    with [pid | _] <- String.split(text, " ", parts: 2),
         {pid, ""} <- Integer.parse(pid),
         [_, rest] <- :binary.split(text, ")", [:global]) |> last_two(),
         # From the state on: state ppid pgrp session tty tpgid flags minflt
         # cminflt majflt cmajflt utime stime cutime cstime priority nice
         # threads itrealvalue starttime vsize rss
         [state, ppid | _] = fields <- String.split(rest, " ", trim: true),
         true <- state != "Z" and length(fields) >= 22,
         {ppid, ""} <- Integer.parse(ppid),
         {utime, ""} <- Integer.parse(Enum.at(fields, 11)),
         {stime, ""} <- Integer.parse(Enum.at(fields, 12)),
         {rss, ""} <- Integer.parse(Enum.at(fields, 21)) do
      {pid, {ppid, rss * page_kb, (utime + stime) / tick}}
    else
      _ -> nil
    end
  end

  defp last_two(parts) when length(parts) >= 2,
    do: [Enum.join(Enum.drop(parts, -1), ")"), List.last(parts)]

  defp last_two(_parts), do: nil

  # Clock ticks per second and the page size, asked once.
  defp linux_units do
    case :persistent_term.get({__MODULE__, :units}, nil) do
      nil ->
        units = {getconf("CLK_TCK", 100), max(div(getconf("PAGESIZE", 4096), 1024), 1)}
        :persistent_term.put({__MODULE__, :units}, units)
        units

      units ->
        units
    end
  end

  defp getconf(name, default) do
    case System.cmd("getconf", [name], stderr_to_stdout: true) do
      {out, 0} ->
        case Integer.parse(String.trim(out)) do
          {n, ""} when n > 0 -> n
          _ -> default
        end

      _ ->
        default
    end
  rescue
    _ -> default
  end

  # --- measuring ---

  @doc """
  What the tree under each of `roots` takes in `now`, against the look
  before it (`nil` when there is none): by root pid, `rss_kb` (the root
  alone), `tree_rss_kb` and `tree_procs` (the root and every descendant), and
  `tree_cpu` (percent of one core between the looks; nil without an earlier
  look). Memory shared between processes counts in each, so a sum can run
  high. A root not running now is left out.
  """
  @spec trees([integer()], {integer(), table()}, {integer(), table()} | nil) :: map()
  def trees(roots, {_at, table} = now, before) do
    children = Enum.group_by(table, fn {_pid, {ppid, _, _}} -> ppid end, &elem(&1, 0))

    for root <- roots, is_integer(root), root > 1, Map.has_key?(table, root), into: %{} do
      tree = [root | descendants([root], children, [])]
      rss = tree |> Enum.map(fn pid -> elem(table[pid], 1) end) |> Enum.sum()

      {root,
       %{
         "rss_kb" => elem(table[root], 1),
         "tree_rss_kb" => rss,
         "tree_procs" => length(tree),
         "tree_cpu" => cpu(tree, now, before)
       }}
    end
  end

  @doc "Every process on the machine together, in percent of one core; nil without an earlier look."
  @spec machine_cpu({integer(), table()}, {integer(), table()} | nil) :: float() | nil
  def machine_cpu({_at, table} = now, before), do: cpu(Map.keys(table), now, before)

  defp cpu(_pids, _now, nil), do: nil

  # A timed-out ps returns an empty table. It cannot establish a baseline.
  # The next sample would charge every process's lifetime to one interval.
  defp cpu(pids, {at, table}, {was_at, was})
       when at > was_at and map_size(table) > 0 and map_size(was) > 0 do
    used =
      Enum.reduce(pids, 0.0, fn pid, sum ->
        {_ppid, _rss, secs} = table[pid]

        case was do
          # A pid used again by a new process has less time than the old one had.
          %{^pid => {_, _, before}} when before <= secs -> sum + secs - before
          _ -> sum + secs
        end
      end)

    Float.round(used * 100_000 / (at - was_at), 1)
  end

  defp cpu(_pids, _now, _before), do: nil

  defp descendants([], _children, acc), do: acc

  defp descendants([pid | rest], children, acc) do
    kids = Map.get(children, pid, [])
    descendants(kids ++ rest, children, kids ++ acc)
  end
end
