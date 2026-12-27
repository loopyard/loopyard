defmodule Loopyard.Deploy.Switch do
  @moduledoc """
  Puts new code, state and files in place of the old in this running VM,
  and takes them back (`Loopyard.Deploy`). Knows nothing of builds or
  trials: it is given the code, the processes and the steps.

  What is switched (`over/1`, `back/3`):

    * `new`, `old` the changed modules, `[{module, file, beam}]`: loaded at
      once, all or none (`:code.finish_loading/1`), so no process ever sees
      some of them new and some old, and there is no order to load them in
    * `added`, `removed` modules only one of the two has
    * `convert` `[%{module, from, to, pids}]` the processes whose state
      changes shape
    * `pids` a function: the processes of a module alive now, for ones that
      start while this goes on
    * `writers` processes held still while files change
    * `migrate`, `restore` functions (`:ok | {:error, text}`), or nil: the
      home's files, forward and back
    * `rehearse` a function given what is to be converted, run elsewhere
      first (`:ok | {:error, text}`), or nil

  The order forward: suspend; keep a copy of each state; migrate the
  files; rehearse the conversions; load; convert (OTP's `code_change/3`, in
  each process); resume. Up to the load nothing is changed that is not
  put back, so an error there leaves everything as it was.
  """

  require Logger

  alias Loopyard.Deploy.{Loop, Trial}

  @suspend_ms 5_000
  @convert_ms 10_000

  # --- old code out of the way ---

  @doc """
  Wait until no process runs old code of any of `modules`, at most `ms`:
  `:ok` or `{:held, [text]}`, who still does. Nothing is ever killed: the
  loops of ours are told to move on (`Loopyard.Deploy.Loop`), the rest is
  waited for.
  """
  def free(modules, ms) do
    case Enum.reject(modules, &purged?/1) do
      [] ->
        :ok

      left when ms > 0 ->
        Loop.nudge()
        Process.sleep(min(ms, 250))
        free(left, ms - 250)

      left ->
        {:held, held_by(left)}
    end
  end

  defp purged?(module), do: not :erlang.check_old_code(module) or :code.soft_purge(module)

  @doc "Who runs old code of `modules`, in words."
  def held_by(modules) do
    held =
      for module <- modules,
          :erlang.check_old_code(module),
          pid <- Process.list(),
          pid != self(),
          :erlang.check_process_code(pid, module) == true,
          do: "#{name(pid)} (#{inspect(module)})"

    Enum.uniq(held)
  end

  @doc "What a person would call the process `pid`."
  def name(pid) do
    info = Process.info(pid, [:registered_name, :dictionary, :initial_call]) || []

    case info[:registered_name] do
      name when is_atom(name) and name not in [nil, []] ->
        inspect(name)

      _ ->
        case List.keyfind(info[:dictionary] || [], :"$initial_call", 0) do
          {_, {module, _, _}} -> inspect(module)
          _ -> "a process"
        end
    end
  end

  # --- forward ---

  @doc """
  Switch over: `{:ok, kept}` (what `back/3` needs), `{:untouched, text}` (it
  failed, and everything is as it was), or `{:lost, text}` (it failed, and
  could not be put back).
  """
  def over(s) do
    pids =
      Enum.uniq(Enum.flat_map(s.convert, & &1.pids) ++ if(s.migrate, do: s.writers, else: []))

    with {:ok, prepared} <- prepare(s.new),
         :ok <- suspend(pids) do
      try do
        files(s, fn ->
          with {:ok, kept} <- keep_all(s.convert),
               :ok <- step(s.migrate),
               :ok <- rehearse(s.rehearse, kept),
               :ok <- finish(prepared) do
            Enum.each(s.removed, &:code.delete/1)
            {:loaded, kept}
          else
            {:error, text} ->
              with(:ok <- step(s.migrate && s.restore), do: {:untouched, text}) |> lost(text)
          end
        end)
        |> case do
          {:loaded, kept} -> converted(s, kept)
          failed -> failed
        end
      after
        resume(pids)
      end
    else
      {:error, text} -> {:untouched, text}
    end
  end

  defp lost({:error, why}, text), do: {:lost, text <> " " <> why}
  defp lost(other, _text), do: other

  defp converted(s, kept) do
    Enum.find_value(kept, {:ok, kept}, fn k ->
      case change(k.pid, k.module, k.from, nil) do
        :ok -> nil
        {:error, why} -> {why, k}
      end
    end)
    |> case do
      {:ok, kept} ->
        Enum.each(s.convert, &late(&1, s, kept))
        {:ok, kept}

      # Every process is still suspended: what was kept is exactly what
      # they held.
      {why, k} ->
        text = "#{inspect(k.module)} could not convert its state: #{why}"

        with :ok <- Enum.reduce_while(kept, :ok, &put_back/2),
             :ok <- unload(s, 15_000),
             :ok <- files(s, fn -> step(s.migrate && s.restore) end) do
          {:untouched, text}
        else
          {:error, why} -> {:lost, "#{text}. #{why}"}
        end
    end
  end

  # One that started after its kind was looked for: with the old code, in
  # the old shape, or with the new, already right.
  defp late(c, s, kept) do
    declared = Loopyard.StateVersion.of(c.module)

    for pid <- s.pids.(c.module) -- Enum.map(kept, & &1.pid), suspend([pid]) == :ok do
      unless match?({:ok, %{state: state}} when is_map(state), keep(pid, c)) and
               Loopyard.StateVersion.shaped?(declared, elem(keep(pid, c), 1).state),
             do: change(pid, c.module, c.from, nil)

      resume([pid])
    end
  end

  # --- back ---

  @doc """
  Take it back: every state to its old shape, from what the processes hold
  by now, the files, then the old code. `held` answers the processes held in a
  callback by now (`Loopyard.Deploy.Trial`), which convert their own. `:ok` or
  `{:error, text}`.
  """
  def back(s, kept, held) do
    # The old code's place is taken by whoever still runs what it was
    # before: waited for while everything goes on.
    with :ok <- let_go(s, 15_000) do
      # And those started since, which have only ever held the new shape.
      had = Enum.map(kept, & &1.pid)

      since =
        for c <- s.convert, pid <- s.pids.(c.module) -- had do
          %{pid: pid, module: c.module, from: c.from, state: nil, tables: []}
        end

      kept = kept ++ since
      held = held.()
      pids = Enum.uniq(Enum.map(kept, & &1.pid) ++ if(s.migrate, do: s.writers, else: []))
      alive = Enum.filter(pids, &(Process.alive?(&1) and &1 not in held))

      with :ok <- suspend(alive) do
        try do
          with :ok <- Enum.reduce_while(kept, :ok, &down(&1, &2, held)),
               :ok <-
                 files(s, fn -> with(:ok <- step(s.migrate && s.restore), do: load_old(s)) end) do
            :ok
          end
        after
          resume(alive)
        end
      end
    end
  end

  defp down(k, :ok, held) do
    result =
      cond do
        k.pid in held ->
          send(k.pid, {:deploy, self(), {:down, k.from, k.state}})

          receive do
            {:trial, {:down, pid, answer}} when pid == k.pid -> answer
          after
            @convert_ms -> {:error, "no answer"}
          end

        Process.alive?(k.pid) ->
          change(k.pid, k.module, {:down, k.from}, k.state)

        true ->
          :ok
      end

    case result do
      :ok ->
        {:cont, :ok}

      {:error, why} ->
        {:halt, {:error, "#{inspect(k.module)} could not convert its state back: #{why}"}}
    end
  end

  # --- pieces ---

  defp prepare(new) do
    list = for {module, file, beam} <- new, do: {module, String.to_charlist(file), beam}

    case :code.prepare_loading(list) do
      {:ok, prepared} -> {:ok, prepared}
      {:error, errors} -> {:error, "its code did not load: #{inspect(Enum.take(errors, 5))}"}
    end
  end

  defp finish(prepared) do
    case :code.finish_loading(prepared) do
      :ok -> :ok
      {:error, errors} -> {:error, "its code did not load: #{inspect(Enum.take(errors, 5))}"}
    end
  end

  defp let_go(s, ms) do
    case free(modules(s), ms) do
      :ok ->
        :ok

      {:held, who} ->
        {:error, "Code from before is still in use by #{Enum.join(Enum.take(who, 3), ", ")}"}
    end
  end

  defp unload(s, ms), do: with(:ok <- let_go(s, ms), do: load_old(s))

  defp load_old(s) do
    with {:ok, prepared} <- prepare(s.old), :ok <- finish(prepared) do
      Enum.each(s.added, &:code.delete/1)
      :ok
    end
  end

  @doc "Every module a switch touches."
  def modules(s), do: Enum.uniq(for({m, _, _} <- s.new ++ s.old, do: m) ++ s.added ++ s.removed)

  defp step(nil), do: :ok
  defp step(fun), do: fun.()

  defp rehearse(_fun, []), do: :ok
  defp rehearse(nil, _kept), do: :ok
  defp rehearse(fun, kept), do: fun.(kept)

  # Nobody writes a file, or reads settings, while they change.
  defp files(%{migrate: nil}, fun), do: fun.()

  defp files(_s, fun),
    do: Loopyard.Settings.alone(fn -> Loopyard.Held.while(fun) end)

  defp suspend(pids) do
    Enum.reduce_while(pids, {:ok, []}, fn pid, {:ok, done} ->
      try do
        :ok = :sys.suspend(pid, @suspend_ms)
        {:cont, {:ok, [pid | done]}}
      catch
        # Ended by itself meanwhile (a terminal closed): nothing to carry.
        :exit, {reason, _} when reason in [:noproc, :normal, :shutdown] ->
          {:cont, {:ok, done}}

        :exit, _ ->
          {:halt, {:error, "#{name(pid)} did not stop for it", [pid | done]}}
      end
    end)
    |> case do
      {:ok, _} ->
        :ok

      {:error, text, done} ->
        resume(done)
        {:error, text}
    end
  end

  defp resume(pids) do
    for pid <- pids do
      try do
        :sys.resume(pid, @suspend_ms)
      catch
        :exit, _ -> :ok
      end
    end

    :ok
  end

  defp keep_all(convert) do
    kept = for c <- convert, pid <- c.pids, Process.alive?(pid), do: keep(pid, c)

    case Enum.find(kept, &match?({:error, _}, &1)) do
      nil -> {:ok, Enum.map(kept, &elem(&1, 1))}
      error -> error
    end
  end

  defp keep(pid, c) do
    tables = Loopyard.StateVersion.of(c.module)[:tables] || []

    {:ok,
     %{
       pid: pid,
       module: c.module,
       from: c.from,
       state: :sys.get_state(pid, @suspend_ms),
       tables: for(t <- tables, do: {t, :ets.info(t), :ets.tab2list(t)})
     }}
  catch
    :exit, _ -> {:error, "#{name(pid)} did not say what it holds"}
  end

  defp put_back(k, :ok) do
    :sys.replace_state(
      k.pid,
      fn _ ->
        for {table, _info, rows} <- k.tables do
          :ets.delete_all_objects(table)
          :ets.insert(table, rows)
        end

        k.state
      end,
      @convert_ms
    )

    {:cont, :ok}
  catch
    :exit, _ -> {:halt, {:error, "#{inspect(k.module)} did not take its state back"}}
  end

  defp change(pid, module, version, extra) do
    case :sys.change_code(pid, module, version, extra, @convert_ms) do
      :ok -> :ok
      {:error, {:EXIT, {reason, stack}}} when is_list(stack) -> {:error, raised(reason, stack)}
      {:error, _answered} -> {:error, "code_change/3 did not answer {:ok, state}"}
    end
  catch
    :exit, _ -> if Process.alive?(pid), do: {:error, "no answer"}, else: :ok
  end

  # Whole in the log; for a page, without the state it may quote.
  defp raised(reason, stack) do
    Logger.error("a conversion failed: " <> Exception.format(:error, reason, stack))
    Trial.said(:error, reason, stack)
  end

  # --- rehearsing ---

  @most_rehearsed 8_000_000

  @doc """
  What `rehearse/1` needs of `kept`, at least one process of each kind and
  at most 8 MB: carried to another VM that has the new code.
  """
  def to_rehearse(kept) do
    {_, _, out} =
      Enum.reduce(kept, {MapSet.new(), 0, []}, fn k, {seen, size, out} ->
        one = :erlang.term_to_binary({k.module, k.from, k.state, k.tables})
        size = size + byte_size(one)

        if size <= @most_rehearsed or not MapSet.member?(seen, k.module),
          do: {MapSet.put(seen, k.module), size, [one | out]},
          else: {seen, size, out}
      end)

    :erlang.term_to_binary(out)
  end

  @doc """
  Convert copies of the states in a VM that is not the server's (the new
  program's own, beside it), to find a conversion that fails before
  anything is touched: `:ok` or `{:error, text}`.
  """
  def rehearsed(binary) do
    binary
    |> :erlang.binary_to_term()
    |> Enum.map(&:erlang.binary_to_term/1)
    |> Enum.find_value(:ok, fn {module, from, state, tables} ->
      {pid, ref} =
        spawn_monitor(fn ->
          for {table, info, rows} <- tables do
            :ets.new(table, [:named_table, info[:type], info[:protection], keypos: info[:keypos]])
            :ets.insert(table, rows)
          end

          exit(
            try do
              case module.code_change(from, state, nil) do
                {:ok, new} ->
                  if Loopyard.StateVersion.shaped?(Loopyard.StateVersion.of(module), new),
                    do: :rehearsed,
                    else: {:failed, "what it converts to is not the shape it says"}

                _other ->
                  {:failed, "code_change/3 did not answer {:ok, state}"}
              end
            rescue
              error -> {:failed, raised(error, __STACKTRACE__)}
            catch
              kind, reason -> {:failed, Trial.said(kind, reason, __STACKTRACE__)}
            end
          )
        end)

      receive do
        {:DOWN, ^ref, _, ^pid, :rehearsed} -> nil
        {:DOWN, ^ref, _, ^pid, {:failed, why}} -> {:error, failed(module, why)}
        {:DOWN, ^ref, _, ^pid, _reason} -> {:error, failed(module, "it ended")}
      after
        @convert_ms -> {:error, failed(module, "it took too long")}
      end
    end)
  end

  defp failed(module, why), do: "#{inspect(module)} could not convert its state: #{why}"
end
