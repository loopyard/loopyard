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

  @doc "The folder each process running now was started in."
  def folders do
    Registry.select(LoopyardRunner.Registry, [{{{:in, :_}, :_, :"$1"}, [], [:"$1"]}])
  end

  @doc """
  How many processes are running now, counting one whose coding agent is
  still being installed first. One that has ended but whose end the
  mothership has not yet taken (it lingers for that) is not counted.
  """
  def running do
    LoopyardRunner.Registry
    |> Registry.select([
      {{:"$1", :_, :"$2"},
       [
         {:is_binary, :"$1"},
         {:orelse, {:orelse, {:is_port, :"$2"}, {:==, :"$2", nil}},
          {:andalso, {:is_tuple, :"$2"}, {:==, {:element, 1, :"$2"}, :kept}}}
       ], [true]}
    ])
    |> length()
  end

  @doc """
  How many of the processes running now would end if this runner stopped:
  those no keeper holds (a port, or one still being installed). A switch
  that stops the runner may happen at once when this is 0.
  """
  def unkept do
    LoopyardRunner.Registry
    |> Registry.select([
      {{:"$1", :_, :"$2"}, [{:is_binary, :"$1"}, {:orelse, {:is_port, :"$2"}, {:==, :"$2", nil}}],
       [true]}
    ])
    |> length()
  end

  @doc """
  What a switch that stops this runner waits for: every process no
  keeper holds (`unkept/0`), every proposal a process waits on an answer
  to (`LoopyardRunner.Ports`), whose asker the stop would cut, and every
  folder on its way to or from here (`LoopyardRunner.Pack.under_way/0`). At
  0 a switch happens at once, and the processes run on through it.
  """
  def waits_for do
    proposals =
      try do
        length(LoopyardRunner.Ports.proposals())
      catch
        :exit, _ -> 0
      end

    unkept() + proposals + LoopyardRunner.Pack.under_way()
  end

  @doc """
  What a switch that stops this runner would cut now, in words ("2 agents
  would be cut off"), or nil when nothing: `waits_for/0`, said.
  """
  def waits do
    moves = LoopyardRunner.Pack.under_way()
    waits(unkept(), waits_for() - moves, moves)
  end

  @doc false
  def waits(unkept, all, moves \\ 0) do
    asking = max(all - unkept, 0)

    [
      if(unkept > 0, do: count(unkept, "agent", "agents") <> " would be cut off"),
      if(asking > 0,
        do: count(asking, "request", "requests") <> " would lose the answer waited for"
      ),
      if(moves > 0, do: count(moves, "move", "moves") <> " of a folder would be cut off")
    ]
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      said -> Enum.join(said, " and ")
    end
  end

  defp count(1, one, _many), do: "1 #{one}"
  defp count(n, _one, many), do: "#{n} #{many}"

  @doc """
  Take back every process a keeper holds in this runner's folder
  (`LoopyardRunner.Keeper`), each under the id, line number and input
  count it had: done as the runner starts, before it links, so the
  `hello` that follows lists them. A keeper that is gone leaves a socket
  file that goes with it; one that holds a shell is the shell's
  (`LoopyardRunner.Shell`). Answers the ids taken back.
  """
  def adopt(opts \\ []) do
    state_dir = Keyword.get(opts, :state_dir, LoopyardRunner.state_dir())

    with keeper when keeper != nil <- Keyword.get(opts, :keeper, LoopyardRunner.Systems.keeper()),
         {:ok, dir} <- keeper.dir(state_dir) do
      for socket <- keeper.list(dir),
          {:ok, pid} when is_pid(pid) <- [Proc.adopt(socket, [keeper: keeper] ++ opts)],
          {id, _seq, _os_pid} <- [Proc.row(pid)],
          do: id
    else
      _ -> []
    end
  end

  @doc """
  End every process a keeper holds, and every other keeper in this
  runner's folder (a shell's, one nothing took back): the machine was
  removed, or the runner is taken off it. Nothing is left running.
  """
  def end_all(opts \\ []) do
    each(&Proc.end_kept/1)
    state_dir = Keyword.get(opts, :state_dir, LoopyardRunner.state_dir())

    with keeper when keeper != nil <- Keyword.get(opts, :keeper, LoopyardRunner.Systems.keeper()),
         {:ok, dir} <- keeper.dir(state_dir) do
      keeper.end_all(dir)
    end

    :ok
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
