defmodule LoopyardRunner.Procs do
  @moduledoc "The set of processes this runner is running."

  alias LoopyardRunner.{Proc, Roots}

  @doc """
  Start a process, answering with the wire message to send back: `started`,
  `start_failed`, or `installing` while the coding agent it runs is
  installed first (`LoopyardRunner.Proc`). Asking again
  for an id that is already running answers `started` again and starts nothing.

  A folder outside the runner's roots is refused before anything starts
  (`opts[:roots]`, by default `LoopyardRunner.roots/0`), answered as any other
  failed start is.
  """
  def start(id, spec, opts \\ []) do
    case Roots.check(Keyword.get(opts, :roots, LoopyardRunner.roots()), spec.cwd) do
      :ok -> launch(id, spec, opts)
      {:error, reason} -> failed(id, reason)
    end
  end

  defp launch(id, spec, opts) do
    case DynamicSupervisor.start_child(LoopyardRunner.ProcSupervisor, {Proc, {id, spec, opts}}) do
      {:ok, pid} -> started(id, pid)
      {:error, {:already_started, pid}} -> started(id, pid)
      {:error, {:shutdown, {:start_failed, reason}}} -> failed(id, reason)
      {:error, reason} -> failed(id, inspect(reason))
    end
  end

  # Said as text: a reason can hold bytes from the system (a path, an
  # error) that are not UTF-8, and the link carries only text here.
  defp failed(id, reason) when is_binary(reason),
    do: {:start_failed, id, reason |> String.replace_invalid("?") |> String.slice(0, 8_000)}

  defp failed(id, reason), do: failed(id, inspect(reason))

  # A process whose coding agent is still being installed says so, and
  # `started` follows from the process itself once it runs.
  defp started(id, pid) do
    case {Proc.installing(pid), Proc.row(pid)} do
      {line, {^id, _seq, _}} when is_binary(line) -> {:installing, id, line}
      {_, {^id, _seq, os_pid}} -> {:started, id, os_pid}
      _ -> {:start_failed, id, "the process ended as it started"}
    end
  end

  @doc "`{id, last_seq, os_pid}` for every process, for the hello message."
  def rows, do: each(&Proc.row/1)

  @doc """
  How many processes are running now, counting one whose coding agent is
  still being installed first. One that has ended but whose end the
  mothership has not yet taken (it lingers for that) is not counted.
  """
  def running do
    LoopyardRunner.Registry
    |> Registry.select([
      {{:_, :_, :"$1"}, [{:orelse, {:is_port, :"$1"}, {:==, :"$1", nil}}], [true]}
    ])
    |> length()
  end

  @doc "A vitals row for every process."
  def vitals, do: each(&Proc.vitals/1)

  defp each(fun) do
    LoopyardRunner.ProcSupervisor
    |> DynamicSupervisor.which_children()
    |> Enum.flat_map(fn
      {_, pid, _, _} when is_pid(pid) -> List.wrap(fun.(pid))
      _ -> []
    end)
  end
end
