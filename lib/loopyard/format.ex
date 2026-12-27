defmodule Loopyard.Format do
  @moduledoc """
  The shape of what is kept in the home folder, as a number in its `format`
  file, and the migrate steps that bring an older home up to this build's
  shape.

  The server runs `upgrade/1` before anything reads the home. A home with no
  `format` file is format 1. A home written by a newer build is refused, so
  an older build never reads records it does not understand.

  To change the shape of a record: add a module's `run/1` to `steps/0`. The
  first step takes a home from format 1 to 2, the second from 2 to 3, and so
  on, so steps are only ever added at the end and never edited once
  released. A step is given the home's path, changes the files there, and
  returns `:ok` or `{:error, text}`. Beside `run/1` its module says:

    * `touches/0` (needed): the files it changes, as patterns relative to
      the home (`"agents/*/agent.json"`; a folder stands for all in it)
    * `undo/1`: the step backwards, on what the home holds by then. Without
      it, going back restores the files as they were.
    * `kept_by/0`: the processes that keep those files in memory, by module.
      A deploy the running server takes needs a new state version of each,
      with its conversion (`Loopyard.StateVersion`), or it restarts.

  ## One way, whichever way a deploy goes

  The new program runs the steps: as it starts, or beside the running
  server when that takes the new code (`Loopyard.Deploy`). First a snapshot
  of all they touch is kept (`Loopyard.Snapshot`). It is on trial until
  `good/1`, said once the new code has proven itself. `back/1` takes the
  home back. A step cut short by a crash is not gone on with: the snapshot
  is restored and the steps run from the start. And an older build that
  finds a home a newer one was still trying restores it by itself, so
  putting the build before back needs nothing else.
  """

  alias Loopyard.Snapshot

  @file_name "format"

  @doc "The steps, oldest first. Step n takes a home from format n to n + 1."
  def steps,
    do: [&Loopyard.Format.PeopleAreTheirIds.run/1, &Loopyard.Format.PassesAreWorkedOut.run/1]

  @doc "The format this build reads and writes."
  def current(steps \\ steps()), do: 1 + length(steps)

  @doc "The format of the home at `home`."
  def of(home) do
    with {:ok, text} <- File.read(Path.join(home, @file_name)),
         {n, ""} when n > 0 <- Integer.parse(String.trim(text)) do
      n
    else
      _ -> 1
    end
  end

  @doc "Bring `home` up to this build's format, one step at a time."
  def upgrade(home, steps \\ steps()) do
    with :ok <- settle(home, current(steps)) do
      at = of(home)
      current = current(steps)

      cond do
        at > current ->
          {:error,
           "#{home} was written by a newer Loopyard (format #{at}; this one reads up to #{current}). Install the newer Loopyard, or choose another folder with --home."}

        at == current ->
          stamp(home, at)

        true ->
          migrate(home, at, Enum.drop(steps, at - 1))
      end
    end
  end

  # A migrate step cut short, or a newer build's that never proved itself.
  defp settle(home, current) do
    case Snapshot.read(home) do
      %{"state" => "migrating"} -> Snapshot.restore(home)
      %{"state" => "trying"} -> if of(home) > current, do: Snapshot.restore(home), else: :ok
      _ -> :ok
    end
    |> case do
      :ok -> :ok
      {:error, text} -> {:error, "#{home} is between two formats, and #{text}"}
    end
  end

  defp migrate(home, at, steps) do
    with :ok <- keep(home, at, steps) do
      steps
      |> Enum.with_index(at + 1)
      |> Enum.reduce_while(stamp(home, at), fn {step, to}, :ok ->
        case run(step, home) do
          :ok -> {:cont, stamp(home, to)}
          {:error, text} -> {:halt, stopped(home, to, text, steps)}
        end
      end)
      |> case do
        :ok -> if Enum.all?(steps, &says?/1), do: Snapshot.mark(home, "trying"), else: :ok
        error -> error
      end
    else
      {:error, text} ->
        {:error, "Could not bring #{home} up to date: #{text} Nothing was started."}
    end
  end

  defp run(step, home) do
    step.(home)
  rescue
    error -> {:error, Exception.message(error)}
  end

  # Steps that say what they touch leave the home as it was when one of
  # them fails.
  defp stopped(home, to, text, steps) do
    if Enum.all?(steps, &says?/1), do: Snapshot.restore(home)
    {:error, "Could not bring #{home} up to format #{to}: #{text} Nothing was started."}
  end

  defp keep(home, at, steps) do
    if Enum.all?(steps, &says?/1) do
      Snapshot.take(home, [@file_name | touches(steps)], %{
        "from" => at,
        "to" => at + length(steps),
        "build" => LoopyardRunner.Upgrade.own()
      })
    else
      :ok
    end
  end

  @doc "The new code has proven itself: what its steps did stays."
  def good(home) do
    if match?(%{"state" => "trying"}, Snapshot.read(home)), do: Snapshot.mark(home, "good")
    :ok
  end

  @doc """
  Take `home` back to the format it had before the last steps ran: each
  step's `undo/1`, newest first, or the snapshot when one has none (or it
  fails). `{:ok, :undone}`, `{:ok, :restored}`, `{:ok, :nothing}` when no
  steps ran, or `{:error, text}`.
  """
  def back(home, steps \\ steps()) do
    case Snapshot.read(home) do
      %{"state" => state, "from" => from, "to" => to} when state in ["trying", "good"] ->
        ran = steps |> Enum.slice((from - 1)..(to - 2)//1) |> Enum.reverse()

        if length(ran) == to - from and of(home) == to and Enum.all?(ran, &undo(&1, home)) do
          stamp(home, from)
          Snapshot.mark(home, "restored")
          {:ok, :undone}
        else
          with :ok <- Snapshot.restore(home), do: {:ok, :restored}
        end

      %{"state" => "migrating"} ->
        with :ok <- Snapshot.restore(home), do: {:ok, :restored}

      _ ->
        {:ok, :nothing}
    end
  end

  defp undo(step, home) do
    module = module(step)
    module != nil and function_exported?(module, :undo, 1) and module.undo(home) == :ok
  rescue
    _ -> false
  end

  @doc "What the steps from format `at` on touch, and who keeps those files in memory."
  def ahead(at, steps \\ steps()) do
    steps = Enum.drop(steps, at - 1)

    %{
      touches: touches(steps),
      kept_by:
        for(
          step <- steps,
          module = module(step),
          function_exported?(module, :kept_by, 0),
          kept <- module.kept_by(),
          uniq: true,
          do: kept
        )
    }
  end

  defp touches(steps),
    do: steps |> Enum.flat_map(&if(says?(&1), do: module(&1).touches(), else: [])) |> Enum.uniq()

  defp says?(step) do
    module = module(step)
    module != nil and function_exported?(module, :touches, 0)
  end

  # The module of a step given as `&Module.run/1`.
  defp module(step) do
    with {:type, :external} <- :erlang.fun_info(step, :type),
         {:module, module} <- :erlang.fun_info(step, :module),
         true <- Code.ensure_loaded?(module),
         do: module,
         else: (_ -> nil)
  end

  defp stamp(home, n) do
    Loopyard.write_private!(Path.join(home, @file_name), "#{n}\n")
  end
end
