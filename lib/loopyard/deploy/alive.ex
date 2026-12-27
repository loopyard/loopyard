defmodule Loopyard.Deploy.Alive do
  @moduledoc """
  What lives in the running server now, for a deploy (`Loopyard.Deploy`):
  which modules have a process, what holds a struct, and whether the
  server still works (the self-check).
  """

  @doc """
  Every process started by a module's `init/1` (or a channel's `join/3`):
  `%{module => [pid]}`. Pages are not among them (`pages/0`), nor tasks: a
  task has no state to convert, answers no system message, and runs the
  code it began with to its end.
  """
  def processes, do: started(&(&1 in [init: 1, join: 3]))

  # By the function each was started with. A task's is the module that
  # started it.
  defp started(how) do
    for pid <- Process.list(),
        {:dictionary, words} <- [Process.info(pid, :dictionary)],
        not page?(words),
        {_, {module, name, arity}} when is_atom(module) <-
          [List.keyfind(words, :"$initial_call", 0)],
        how.({name, arity}),
        reduce: %{} do
      all -> Map.update(all, module, [pid], &[pid | &1])
    end
  end

  @doc "The processes of `module` alive now."
  def of(module), do: Map.get(processes(), module, [])

  @doc """
  The open pages' processes. They are mounted again with every deploy, so
  what they hold goes, and which module each runs does not matter.
  """
  def pages do
    for pid <- Process.list(),
        {:dictionary, words} <- [Process.info(pid, :dictionary)],
        page?(words),
        do: pid
  end

  # LiveView says a page is its view's, as if `mount/3` had started it.
  defp page?(words),
    do: match?({_, {_view, :mount, 3}}, List.keyfind(words, :"$initial_call", 0))

  # The rest of LiveView's own processes, gone with their page.
  @pages [Phoenix.LiveView.Channel, Phoenix.LiveView.UploadChannel]

  @doc """
  Who holds an instance of any of `structs` (module names as text), in a
  process, a table or a persistent term: `%{struct => [name]}`. A process
  that will not say what it holds is taken to hold every one.
  """
  def holding(structs) do
    wanted = MapSet.new(structs, &String.to_atom/1)

    all =
      for {module, pids} <- started(fn _ -> true end),
          module not in @pages,
          pid <- pids,
          pid != self(),
          do: {module, pid}

    # What a process holds is copied to be looked through, so one at a time;
    # but whether it answers at all is asked of every one at once. A hundred
    # waiting for connections never do, and each in turn took the whole time
    # a deploy has (2026-12-26).
    in_processes =
      all
      |> Task.async_stream(fn {_, pid} -> answers(pid) end,
        max_concurrency: max(length(all), 1),
        timeout: :infinity
      )
      |> Enum.zip_with(all, fn
        {:ok, true}, {module, pid} -> {short(module), state(pid)}
        {:ok, false}, {module, _} -> {short(module), :unknown}
        {:ok, :gone}, {module, _} -> {short(module), {:ok, nil}}
      end)

    in_tables =
      for table <- :ets.all(),
          :ets.info(table, :protection) in [:public, :protected],
          owner = :ets.info(table, :owner),
          is_pid(owner),
          do: {owner_name(owner), {:ok, rows(table)}}

    in_terms = [
      {"The server's memory", {:ok, for({_key, term} <- :persistent_term.get(), do: term)}}
    ]

    for {name, held} <- in_processes ++ in_tables ++ in_terms,
        struct <- found(held, wanted),
        reduce: %{} do
      all -> Map.update(all, Atom.to_string(struct), [name], &Enum.uniq([name | &1]))
    end
  end

  defp found({:ok, term}, wanted), do: MapSet.to_list(walk(term, wanted, MapSet.new()))
  defp found(:unknown, wanted), do: MapSet.to_list(wanted)

  defp answers(pid) do
    {:ok, _} = :sys.statistics(pid, :get, 2_000)
    true
  catch
    :exit, {reason, _} when reason in [:noproc, :normal, :shutdown] -> :gone
    :exit, _ -> false
  end

  defp state(pid) do
    {:ok, :sys.get_state(pid, 2_000)}
  catch
    :exit, {reason, _} when reason in [:noproc, :normal, :shutdown] -> {:ok, nil}
    :exit, _ -> :unknown
  end

  defp rows(table) do
    :ets.tab2list(table)
  rescue
    ArgumentError -> []
  end

  defp owner_name(pid) do
    case Process.info(pid, :dictionary) do
      {:dictionary, words} ->
        case List.keyfind(words, :"$initial_call", 0) do
          {_, {module, _, _}} -> short(module)
          _ -> Loopyard.Deploy.Switch.name(pid)
        end

      _ ->
        "a process"
    end
  end

  defp walk(%name{} = struct, wanted, found) do
    found = if MapSet.member?(wanted, name), do: MapSet.put(found, name), else: found
    struct |> Map.from_struct() |> walk(wanted, found)
  end

  defp walk(map, wanted, found) when is_map(map),
    do: Enum.reduce(:maps.to_list(map), found, &walk(&1, wanted, &2))

  defp walk([head | tail], wanted, found), do: walk(tail, wanted, walk(head, wanted, found))

  defp walk(tuple, wanted, found) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> walk(wanted, found)

  defp walk(_other, _wanted, found), do: found

  defp short(module), do: inspect(module)

  # --- the self-check ---

  @doc "What there is before a switch, for `check/1` to compare with."
  def look do
    %{
      parts: parts(),
      links: links(),
      kernels: for({id, %{connected: true, pid: pid}} <- Loopyard.Kernels.all(), do: {id, pid})
    }
  end

  @doc "`:ok`, or `{:error, text}`: what does not work, or is not what it was in `before`."
  def check(before) do
    with :ok <- same(before.parts, parts(), fn id -> "#{id} ended and was started again" end),
         :ok <- answering(),
         :ok <- same(before.links, links(), fn id -> "the link to #{machine(id)} dropped" end),
         :ok <- kernels(before.kernels),
         do: web()
  end

  # The server's own parts, as its supervisor has them.
  defp parts do
    for {id, pid, _, _} <- Supervisor.which_children(Loopyard.Supervisor),
        is_pid(pid),
        do: {id, pid}
  end

  defp links do
    for %{machine: %{id: id}} <- Loopyard.Machines.list(),
        pid = Loopyard.Machines.runner(id),
        is_pid(pid),
        do: {id, pid}
  end

  defp kernels(before) do
    now = Loopyard.Kernels.all()

    same(before, for({id, %{connected: true, pid: pid}} <- now, do: {id, pid}), fn id ->
      "the kernel link to #{machine(id)} dropped"
    end)
  end

  defp same(before, now, say) do
    case before -- now do
      [] -> :ok
      [{id, _} | _] -> {:error, say.(if is_atom(id), do: inspect(id), else: id)}
    end
  end

  defp machine(id) do
    case Loopyard.Machines.get(id) do
      %{name: name} -> name
      _ -> "a machine"
    end
  end

  # Each long-lived process of ours takes its turn in time.
  defp answering do
    for({module, pids} <- processes(), Loopyard.StateVersion.of(module), pid <- pids, do: pid)
    |> Enum.find_value(:ok, fn pid ->
      try do
        :sys.statistics(pid, :get, 2_000)
        nil
      catch
        :exit, _ ->
          if Process.alive?(pid),
            do: {:error, "#{Loopyard.Deploy.Switch.name(pid)} does not answer"}
      end
    end)
  end

  # A page anyone may see, and the stylesheet it names, over HTTP as a
  # browser on this machine asks.
  defp web do
    http = Application.get_env(:loopyard, LoopyardWeb.Endpoint, [])[:http] || []
    host = if tuple_size(ip = http[:ip] || {127, 0, 0, 1}) == 8, do: "[::1]", else: host(ip)
    origin = "http://#{host}:#{http[:port]}"

    with {:ok, page} <- get(origin <> "/welcome"),
         [_, css] <-
           Regex.run(~r{href="(/assets/[^"]+\.css[^"]*)"}, page) ||
             {:error, "its page names no stylesheet"},
         {:ok, _} <- get(origin <> css),
         do: :ok
  end

  defp host({127, _, _, _}), do: "localhost"
  defp host({0, 0, 0, 0}), do: "localhost"
  defp host(ip), do: ip |> :inet.ntoa() |> to_string()

  defp get(url) do
    path = URI.parse(url).path

    case :httpc.request(
           :get,
           {String.to_charlist(url), []},
           [timeout: 5_000, autoredirect: false],
           body_format: :binary
         ) do
      {:ok, {{_, status, _}, _, body}} when status in 200..299 -> {:ok, body}
      {:ok, {{_, status, _}, _, _}} -> {:error, "#{path} answers #{status}"}
      {:error, reason} -> {:error, "#{path} does not answer (#{inspect(reason, limit: 3)})"}
    end
  end
end
