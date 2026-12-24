defmodule Loopyard.Deploy.Plan do
  @moduledoc """
  Whether the running server can take a build as it runs, or has to start
  again for it. A pure comparison of the two builds' manifests
  (`Loopyard.Deploy.Manifest`) and what is alive in the running one.

  `of/3` answers `{:hot, plan}` or `{:restart, reasons}`, each reason a
  phrase for a person. What it cannot tell is a restart.

  `alive`:

    * `running` the modules with a process that lives in the server now
    * `holding` a function: given the names of structs whose fields
      changed, `%{struct => [the names of what holds one]}`
    * `touched` a function: given the running format, what the new build's
      migrate steps touch, in bytes, and which modules keep those files in
      memory (`%{bytes:, kept_by:}`)

  The plan: `changed`, `added`, `removed` (module names), `protocols`
  (changed ones), `convert` (`%{module, from, to}`) and `migrate` (whether
  migrate steps run).
  """

  # What the server is started by, holds its ports with, or judges a deploy
  # with. Never replaced under it.
  @fixed ~w(Loopyard.Application Loopyard.PortLock Loopyard.StateVersion Loopyard.Held
            Loopyard.Snapshot Loopyard.LocalPeer LoopyardRunner.Single)
  @fixed_under "Elixir.Loopyard.Deploy"
  @fixed_apps ~w(keel loopyard_kernel)

  # A GenServer or a channel is found alive by its module. What answers for
  # another library's process is not, so it is taken to be alive.
  @unseen ~w(Tether.Handler Phoenix.Socket Phoenix.Socket.Transport WebSock)
  # Processes this has no way to carry over at all.
  @never ~w(Application Supervisor :supervisor DynamicSupervisor :gen_event)

  # The most a migrate step may change while the server waits for it.
  @most_bytes 64_000_000

  def of(old, new, alive) do
    was = Loopyard.Deploy.Manifest.modules(old)
    now = Loopyard.Deploy.Manifest.modules(new)

    changed = for {name, m} <- now, w = was[name], w != m, do: name
    added = Map.keys(now) -- Map.keys(was)
    removed = Map.keys(was) -- Map.keys(now)
    changes = %{was: was, now: now, changed: changed, removed: removed}
    convert = converting(changes, alive)
    steps = steps(old, new, alive)

    reasons =
      runtime(old["runtime"], new["runtime"]) ++
        named(old["deps"], new["deps"], &dep/3) ++
        named(old["config"], new["config"], fn app, _, _ ->
          "the settings of #{app} it starts with changed"
        end) ++
        apps(old["ours"], new["ours"]) ++
        tree(old["tree"], new["tree"]) ++
        fixed(old, new, changed ++ added ++ removed) ++
        native(now, changed ++ added) ++
        processes(changes, alive) ++
        structs(changes, alive, convert) ++
        format(steps, convert)

    case Enum.uniq(reasons) do
      [] ->
        {:hot,
         %{
           changed: Enum.sort(changed),
           added: Enum.sort(added),
           removed: Enum.sort(removed),
           protocols: for({name, d} <- new["protocols"], old["protocols"][name] != d, do: name),
           convert: convert,
           migrate: steps != nil
         }}

      reasons ->
        {:restart, reasons}
    end
  end

  # --- what the VM and its libraries are ---

  defp runtime(same, same), do: []

  defp runtime(old, new) do
    for key <- Enum.uniq(Map.keys(old) ++ Map.keys(new)), old[key] != new[key] do
      case key do
        "erts" -> "Erlang changed"
        "elixir" -> "Elixir changed"
        "launcher" -> "how the program is started changed"
        app -> "Erlang's #{app} changed"
      end
    end
    |> Enum.sort()
  end

  defp named(old, new, say) do
    for key <- Enum.sort(Enum.uniq(Map.keys(old) ++ Map.keys(new))),
        old[key] != new[key],
        do: say.(key, old[key], new[key])
  end

  defp dep(app, nil, _), do: "#{app} is new"
  defp dep(app, _, nil), do: "#{app} is gone"

  defp dep(app, old, new) do
    [was, _] = String.split(old, " ", parts: 2)
    [now, _] = String.split(new, " ", parts: 2)
    if was == now, do: "#{app} changed", else: "#{app} changed (#{was} to #{now})"
  end

  defp apps(old, new) do
    named(old, new, fn
      app, nil, _ -> "the application #{app} is new"
      app, _, nil -> "the application #{app} is gone"
      app, a, b -> if a["spec"] != b["spec"], do: "how #{app} is declared changed"
    end)
    |> Enum.reject(&is_nil/1)
  end

  defp tree(same, same), do: []

  defp tree(old, new) do
    ids = fn list -> Enum.map(list, &hd/1) end

    (for(id <- ids.(new) -- ids.(old), do: "the server now also runs #{id}") ++
       for(id <- ids.(old) -- ids.(new), do: "the server no longer runs #{id}") ++
       for([id, d] <- new, [^id, was] <- old, was != d, do: "how the server runs #{id} changed"))
    |> case do
      [] -> ["the order the server starts its parts in changed"]
      reasons -> reasons
    end
  end

  # --- our own modules ---

  defp fixed(old, new, names) do
    kept =
      for app <- @fixed_apps,
          m <- [old, new],
          name <- Map.keys(get_in(m, ["ours", app, "modules"]) || %{}),
          do: name

    for name <- Enum.sort(names),
        short(name) in @fixed or String.starts_with?(name, @fixed_under) or name in kept,
        do: "#{short(name)} changed, which is not replaced as it runs"
  end

  defp native(now, names),
    do: for(name <- names, now[name]["on_load"], do: "#{short(name)} loads native code")

  # Processes that go on running: what a changed module of theirs asks.
  defp processes(%{was: was, now: now} = c, alive) do
    gone =
      for name <- c.removed,
          name in alive.running or never?(was[name]) or unseen?(was[name]),
          do: "#{short(name)} is gone, and runs now"

    gone ++
      Enum.flat_map(Enum.sort(c.changed), fn name ->
        {w, n} = {was[name], now[name]}

        cond do
          never?(w) or never?(n) ->
            ["#{short(name)} changed, which is not replaced as it runs"]

          name in alive.running or unseen?(w) or unseen?(n) ->
            process(short(name), w, n, unseen?(n))

          true ->
            []
        end
      end)
  end

  defp process(name, w, n, unseen?) do
    case {w["state"], n["state"]} do
      {nil, _} ->
        ["#{name} runs now and has no state version"]

      {_, nil} ->
        ["#{name} runs now and no longer has a state version"]

      {%{"version" => v} = a, %{"version" => v} = b} ->
        cond do
          a["keys"] != b["keys"] ->
            ["the state of #{name} changed, but not its state version"]

          w["starts"] != n["starts"] and not unseen? ->
            ["#{name} starts differently, and its state version is the same"]

          true ->
            []
        end

      {%{"version" => from}, %{"version" => to} = b} ->
        if from in b["converts"] and from < to and not unseen?,
          do: [],
          else: [
            "the state of #{name} changed (state version #{from} to #{to}), with no conversion"
          ]
    end
  end

  defp converting(c, alive) do
    for name <- Enum.sort(c.changed),
        name in alive.running,
        from = c.was[name]["state"]["version"],
        to = c.now[name]["state"]["version"],
        from != to,
        from in (c.now[name]["state"]["converts"] || []),
        do: %{module: name, from: from, to: to}
  end

  # A struct whose fields changed, held by something that does not convert.
  defp structs(c, alive, convert) do
    names =
      for name <- c.changed ++ c.removed,
          fields = c.was[name]["struct"],
          fields != c.now[name]["struct"],
          do: name

    if names == [] do
      []
    else
      converting = Enum.map(convert, &short(&1.module))

      for {struct, holders} <- alive.holding.(names),
          holder <- Enum.uniq(holders),
          holder not in converting,
          do: "#{holder} holds a #{short(struct)}, whose fields changed, with no conversion"
    end
  end

  # --- the home's files ---

  defp steps(%{"format" => same}, %{"format" => same}, _alive), do: nil

  defp steps(%{"format" => from}, %{"format" => to}, alive),
    do: Map.merge(%{from: from, to: to}, if(to > from, do: alive.touched.(from), else: %{}))

  defp format(nil, _convert), do: []

  defp format(%{from: from, to: to}, _convert) when to < from,
    do: ["the home is in a newer format (#{from}) than this build's (#{to})"]

  defp format(%{bytes: bytes, kept_by: kept_by}, convert) do
    converting = Enum.map(convert, &short(&1.module))

    if(bytes > @most_bytes,
      do: ["its migrate step changes #{div(bytes, 1_000_000)} MB of files"],
      else: []
    ) ++
      for name <- kept_by, short(name) not in converting do
        "#{short(name)} keeps files the migrate step changes, with no conversion"
      end
  end

  defp never?(module), do: Enum.any?(module["roles"] || [], &(&1 in @never))

  defp unseen?(module),
    do: Enum.any?(module["roles"] || [], &(&1 in @unseen)) or module["state"]["handler"] == true

  defp short("Elixir." <> name), do: name
  defp short(name), do: name
end
