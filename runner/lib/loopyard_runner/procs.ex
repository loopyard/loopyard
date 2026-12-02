defmodule LoopyardRunner.Procs do
  @moduledoc "The set of processes this runner is running."

  alias LoopyardRunner.Proc

  @doc """
  Start a process, answering with the wire message to send back. Asking again
  for an id that is already running answers `started` again and starts nothing.
  """
  def start(id, spec, opts \\ []) do
    case DynamicSupervisor.start_child(LoopyardRunner.ProcSupervisor, {Proc, {id, spec, opts}}) do
      {:ok, pid} -> started(id, pid)
      {:error, {:already_started, pid}} -> started(id, pid)
      {:error, {:shutdown, {:start_failed, reason}}} -> {:start_failed, id, reason}
      {:error, reason} -> {:start_failed, id, inspect(reason)}
    end
  end

  defp started(id, pid) do
    case Proc.row(pid) do
      {^id, _seq, os_pid} -> {:started, id, os_pid}
      _ -> {:start_failed, id, "the process ended as it started"}
    end
  end

  @doc "`{id, last_seq, os_pid}` for every process, for the hello message."
  def rows, do: each(&Proc.row/1)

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
