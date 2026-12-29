defmodule Loopyard.Moves.Sources do
  @moduledoc """
  The folders moves left behind: each stays on the machine it was moved
  from until the agent has started on the new one, then for one day more,
  and is then removed. A person may keep one, or have it removed at once.

  A folder is never removed by itself when something says it should stay:
  something in it was not carried, another agent (archived ones too) works
  in it, worktrees elsewhere hang off its repository, or it changed since
  it was sent. The machine that has it looks (`LoopyardRunner.Pack.Source`):
  as soon as the agent has started, and again right before it is removed,
  every file read. One that stays is looked at again every hour, and gets
  a whole day from when nothing keeps it any more.

  And it is not removed before the machine the agent went on to has said
  that what was carried is there. While that one is away, it stays.

  An entry's `"stage"`:

    * `"waits"`: the agent has not started on the new machine yet;
    * `"kept"`: removed at `"until"`;
    * `"stays"`: with `"why"`, or because someone said so (`"asked"`);
    * `"going"`: to be removed now, once every file has been read;
    * `"removing"`: its machine was told to. Until here it can be kept;
      from here on its machine decides (`LoopyardRunner.Pack.Source.remove/1`),
      and is asked again until it has said how it ended;
    * `"gone"`: removed (or, `"by_hand"`, found gone); said for an hour.

  Why one stays is of two kinds. What passes (`@passing`: a machine is away
  or needs its update) is looked at again as a machine attaches, as the agent
  moves on, and as a page that shows it is opened (`look_again/1`), and it can
  be removed all the same, which looks at once. What is about the folder
  itself (it changed, someone else works in it) only the hourly look clears.

  A folder that is no longer there, whoever took it away, is said to be gone
  for an hour, and then not at all. A person can have Loopyard forget one
  that nothing else is to become of (`forget/1`): the folder stays.

  All of it is in `moves/sources.json`, read and written each time, so a
  server that starts again goes on with it; this process only sees to it
  that what is due is done, one folder at a time on each machine. It also asks machines
  again for what they still owe a move (`Loopyard.Moves.owing/0`).
  """
  use GenServer
  use Loopyard.StateVersion, version: 1, keys: [:busy]

  alias Loopyard.{Agent, Agents, Machines, Moves}

  require Logger

  @topic "moves:sources"
  @hour 3_600_000
  # These say nothing of the folder itself.
  @passing ~w(old fixed moving to_away to_old to_gone)
  @of_the_new_one ~w(to_away to_old to_gone)

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  def subscribe, do: Loopyard.subscribe(@topic)

  # --- what there is ---

  @doc "Every folder left behind, the newest first."
  def list, do: Moves.read(file(), [])

  @doc "Those agent `id` left."
  def for_agent(id), do: Enum.filter(list(), &(&1["agent"] == id))

  @doc "What agent `id` left on `machine` and is still there, or nil."
  def of(id, machine),
    do: Enum.find(for_agent(id), &(&1["machine"] == machine and &1["stage"] != "gone"))

  @doc """
  A move is over: what it left on the machine it came from. What the agent
  had left on the one it went to was used for it, and is no more.
  """
  def left(%Agent{} = agent, plan, result) do
    # Where each folder was, and where it is now.
    went =
      for rel <- plan["going"] || [], into: %{} do
        {place(plan["from_base"], plan["from_start"], rel),
         place(plan["to_base"], plan["to_start"], rel)}
      end

    used = Map.values(went)

    folders =
      for folder <- result["folders"] || [],
          do: Map.put(folder, "there", [plan["to"], went[folder["path"]]])

    entry = %{
      "id" => plan["id"],
      "agent" => agent.id,
      "name" => agent.name,
      "machine" => plan["from"],
      "machine_name" => plan["from_name"],
      "to" => plan["to"],
      "to_name" => plan["to_name"],
      "base" => plan["from_base"],
      "path" => plan["from_path"],
      "folders" => folders,
      "left" => result["left"] || [],
      "stage" => "waits",
      "at" => Loopyard.now()
    }

    change(fn entries ->
      entries =
        for e <- entries,
            e["id"] != entry["id"],
            e = e |> moved_on(agent.id, plan, went) |> without(plan["to"], used),
            do: e

      if entry["folders"] == [], do: entries, else: [entry | entries]
    end)

    GenServer.cast(__MODULE__, :look)
  end

  defp place(base, _start, "."), do: base
  defp place(_base, start, rel), do: Path.join(start, rel)

  # What it left before went on from where it was: that is where to look for it.
  defp moved_on(%{"agent" => id} = entry, id, %{"from" => from, "to" => to}, went) do
    folders =
      for folder <- entry["folders"] do
        case folder["there"] do
          [^from, path] when is_map_key(went, path) -> %{folder | "there" => [to, went[path]]}
          _ -> folder
        end
      end

    entry = %{entry | "folders" => folders}

    # What was said of the machine it has just left is no longer so.
    if entry["stage"] == "stays" and entry["why"] in @of_the_new_one,
      do: Map.merge(entry, day()),
      else: entry
  end

  defp moved_on(entry, _id, _plan, _went), do: entry

  defp without(%{"machine" => machine, "agent" => _} = entry, machine, used) do
    case Enum.reject(entry["folders"], &(&1["path"] in used)) do
      [] ->
        if entry["stage"] != "gone", do: Moves.forget_sent(machine, entry["id"])
        nil

      folders ->
        %{entry | "folders" => folders}
    end
  end

  defp without(entry, _machine, _used), do: entry

  @doc "Agent `id`'s process came up on `machine`: what it left elsewhere has its day from now."
  def started(id, machine) do
    due? = &(&1["agent"] == id and &1["stage"] == "waits" and &1["machine"] != machine)

    if Enum.any?(list(), due?) do
      change(fn entries ->
        for e <- entries, do: if(due?.(e), do: Map.merge(e, day()), else: e)
      end)

      GenServer.cast(__MODULE__, :look)
    end

    :ok
  end

  defp day do
    now = Loopyard.now()
    %{"stage" => "kept", "until" => now + keep_ms(), "look_at" => now, "why" => nil}
  end

  defp keep_ms, do: Application.get_env(:loopyard, :move_keep_ms, 24 * @hour)

  @doc """
  Keep it: it is not removed by itself any more. `{:error, line}` once its
  machine was told to remove it.
  """
  def keep(id), do: said(id, &keepable?/1, %{"stage" => "stays", "asked" => true, "why" => nil})

  @doc "Remove it now, if nothing says it should stay."
  def remove(id) do
    now = %{"stage" => "going", "look_at" => Loopyard.now(), "asked" => false}
    with :ok <- said(id, &removable?/1, now), do: GenServer.cast(__MODULE__, :look)
  end

  # What a person said of one, if that can be said of it now.
  defp said(id, may?, changes) do
    case claim(id, may?, changes) do
      %{} -> :ok
      nil -> {:error, if(entry = find(id), do: line(entry), else: "It is not there any more.")}
    end
  end

  defp find(id), do: Enum.find(list(), &(&1["id"] == id))

  @doc """
  Look again at what may have passed since: of agent `:agent`, or what has to
  do with machine `:machine`, or all. A page asks as it is opened; what was
  looked at a moment ago is not looked at again for that.
  """
  def look_again(which \\ []), do: GenServer.cast(__MODULE__, {:look_again, Map.new(which)})

  @doc """
  Say no more of it. What Loopyard knows of the folder goes, on its machine
  too; the folder itself stays.
  """
  def forget(id) do
    case find(id) do
      nil ->
        :ok

      entry ->
        me = make_ref()

        change(fn entries ->
          Enum.reject(entries, fn e ->
            gone? = e["id"] == id and forgettable?(e)
            if gone?, do: Process.put(me, true)
            gone?
          end)
        end)

        if Process.delete(me) do
          if entry["stage"] != "gone", do: Moves.forget_sent(entry["machine"], id)
          :ok
        else
          {:error, line(find(id) || entry)}
        end
    end
  end

  # Not asked to stay yet: also what stays by itself goes once it may.
  def keepable?(entry),
    do:
      entry["stage"] in ["waits", "kept", "going"] or
        (entry["stage"] == "stays" and entry["asked"] != true)

  def removable?(entry) do
    case entry["stage"] do
      "kept" -> true
      # Its agent will not start there by itself.
      "waits" -> at_rest?(entry)
      "stays" -> entry["asked"] == true or (passing?(entry) and entry["why"] != "to_gone")
      _ -> false
    end
  end

  def forgettable?(entry) do
    entry["stage"] == "gone" or
      (entry["stage"] == "stays" and (not passing?(entry) or entry["why"] == "to_gone"))
  end

  def there?(entry), do: entry["stage"] in ["waits", "kept", "stays"]

  @doc "Whether its agent could move back there: one that is archived is brought back first."
  def movable?(entry), do: there?(entry) and not at_rest?(entry)

  defp passing?(entry), do: entry["asked"] != true and entry["why"] in @passing

  defp at_rest?(entry), do: not match?(%Agent{archived: false}, Agents.get(entry["agent"]))

  @doc "Whether `path` on `machine` is, or is in, a folder that is being removed right now."
  def going?(machine, path) do
    Enum.any?(list(), fn entry ->
      entry["stage"] == "removing" and entry["machine"] == machine and
        Enum.any?(entry["folders"], &within?(path, &1["path"]))
    end)
  end

  @doc "What is to be said of one, in a line or two."
  def line(%{"stage" => "gone", "by_hand" => true} = e),
    do: "The folder on #{e["machine_name"]} is not there any more."

  def line(%{"stage" => "gone"} = e), do: "The folder on #{e["machine_name"]} was removed."

  def line(%{"stage" => stage} = e) when stage in ["going", "removing"] do
    if Machines.attached?(e["machine"]),
      do: "The folder on #{e["machine_name"]} is being removed.",
      else: "The folder is removed as soon as #{e["machine_name"]} is back."
  end

  def line(e) do
    there = "The folder on #{e["machine_name"]} is still there"

    case e do
      %{"stage" => "waits"} ->
        if at_rest?(e),
          do: "#{there}, as it was. #{e["name"]} is archived, so it is not removed by itself.",
          else:
            "#{there}, as it was. It is kept until #{e["name"]} has started on #{e["to_name"]}, and for a day after."

      %{"stage" => "kept"} ->
        "#{there}, as it was. It is removed #{until(e)}."

      %{"asked" => true} ->
        "#{there}. It stays, as you asked."

      _ ->
        "#{there}, and it stays: #{why(e)}"
    end
  end

  defp until(e) do
    if e["until"] <= Loopyard.now(),
      do: "as soon as #{e["machine_name"]} is back",
      # A second less: a day from now is "in 24 hours", not 25.
      else: LoopyardWeb.UI.Words.until(div(e["until"], 1000) - 1)
  end

  @doc false
  def why(%{"why" => why} = e) do
    names = Enum.join(if(why in @of_the_new_one, do: went_to(e), else: e["names"] || []), ", ")
    machine = e["machine_name"]

    case why do
      "changed" -> "it changed since the move (#{names})."
      "left" -> "it holds what could not be carried (#{names})."
      "agents" -> "#{names} also works in it."
      "worktrees" -> "other worktrees on #{machine} belong to its repository (#{names})."
      "locked" -> "git was told to keep this worktree."
      "root" -> "agents may start in it, or in a folder in it."
      "old" -> "#{machine} needs its update before it can check it."
      "fixed" -> "#{machine} could not move it out of the way."
      "to_away" -> "#{names} is not here to say that it has what was carried."
      "to_gone" -> "what was carried is not on #{names} any more."
      "to_old" -> "#{names} needs its update before it can say that it has what was carried."
      _ -> "#{machine} has no list of what was sent, so it cannot be checked."
    end
  end

  # Where what was carried is by now, by name.
  defp went_to(entry) do
    for folder <- entry["folders"],
        [id, _path] = folder["there"] || there_now(entry),
        uniq: true,
        do: (Machines.get(id) || %{name: entry["to_name"]}).name
  end

  # --- seeing to it ---

  @impl true
  def init(nil) do
    send(self(), :tick)
    {:ok, %{busy: %{}}}
  end

  @impl true
  def handle_cast(:look, state), do: {:noreply, look(state)}

  def handle_cast({:look_again, which}, state) do
    now = Loopyard.now()
    lately = now - Application.get_env(:loopyard, :move_look_again_ms, 30_000)

    # Up on the new machine without a word of it having come here.
    for %{"stage" => "waits"} = e <- list(),
        up_elsewhere?(e),
        do: started(e["agent"], Agents.get(e["agent"]).machine_id)

    again? = fn e ->
      e["stage"] in ["waits", "kept", "stays"] and
        case which do
          %{machine: id} -> passing?(e) and (e["machine"] == id or id in where(e))
          %{agent: id} -> e["agent"] == id and (e["looked"] || 0) < lately
          _ -> (e["looked"] || 0) < lately
        end
    end

    if Enum.any?(list(), again?) do
      change(fn entries ->
        for e <- entries, do: if(again?.(e), do: Map.put(e, "look_at", now), else: e)
      end)
    end

    {:noreply, look(state)}
  end

  defp where(entry), do: for(%{"there" => [id, _path]} <- entry["folders"], do: id)

  defp up_elsewhere?(entry) do
    case Agents.get(entry["agent"]) do
      %Agent{archived: false} = agent ->
        agent.machine_id != entry["machine"] and
          Agents.status(agent).phase in [:ready, :working]

      _ ->
        false
    end
  end

  @impl true
  def handle_info(:tick, state) do
    Process.send_after(self(), :tick, Application.get_env(:loopyard, :move_sources_ms, 60_000))
    Moves.owing()
    {:noreply, look(state)}
  end

  # What was looked at has been written down; the next, if there is one.
  def handle_info({:DOWN, ref, :process, _, why}, %{busy: busy} = state)
      when is_map_key(busy, ref) do
    {{id, _machine}, busy} = Map.pop!(busy, ref)

    if why != :normal do
      Logger.error("folder left by move #{id}: #{inspect(why, limit: 20)}")
      claim(id, fn _ -> true end, %{"look_at" => Loopyard.now() + @hour})
    end

    {:noreply, look(%{state | busy: busy})}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp look(state) do
    now = Loopyard.now()
    entries = list()

    if Enum.any?(entries, &over?(&1, now)),
      do: change(fn entries -> Enum.reject(entries, &over?(&1, now)) end)

    for entry <- entries, not over?(entry, now), due?(entry, now), reduce: state do
      state ->
        machine = entry["machine"]

        if Enum.any?(state.busy, fn {_, {_, at}} -> at == machine end) do
          state
        else
          {_pid, ref} = spawn_monitor(fn -> see_to(entry) end)
          put_in(state.busy[ref], {entry["id"], machine})
        end
    end
  end

  # Said for long enough; or its machine was taken away from Loopyard.
  defp over?(%{"stage" => "gone", "at" => at}, now),
    do: now - at > Application.get_env(:loopyard, :move_gone_ms, @hour)

  defp over?(entry, _now), do: Machines.get(entry["machine"]) == nil

  defp due?(entry, now) do
    # One that waits is looked at when someone asks (`look_again/1`).
    (entry["stage"] in ["kept", "stays", "going", "removing"] or
       (entry["stage"] == "waits" and is_integer(entry["look_at"]))) and
      (entry["look_at"] || 0) <= now and Machines.attached?(entry["machine"]) and
      Moves.kept(entry["agent"]) == nil
  end

  # When its time has come: every file is read first, for as long as that
  # takes, and until then it can still be kept. Then its machine is told, and
  # looks once more as it takes it.
  defp see_to(%{"stage" => stage} = entry) do
    cond do
      gone?(entry) -> seen(entry, :gone)
      # Only whether it is there: a person has said that it stays, or it is
      # known to.
      stage == "waits" or entry["asked"] == true -> later(entry)
      true -> see_whether(entry)
    end
  end

  # Asked first, and of every one: also a folder that stays for a reason of
  # its own may have been removed by hand.
  defp gone?(entry) do
    paths = Enum.map(entry["folders"], & &1["path"])

    match?(
      {:ok, %{"ok" => true, "there" => []}},
      Moves.ask(entry["machine"], "source_there", %{"paths" => paths}, 60_000, true)
    )
  end

  defp later(entry) do
    now = now()
    claim(entry["id"], &same?(&1, entry), %{"look_at" => now + @hour, "looked" => now})
  end

  defp see_whether(entry) do
    due? =
      entry["stage"] in ["going", "removing"] or
        (entry["stage"] == "kept" and entry["until"] <= now())

    stays = looked(entry, due?)

    cond do
      stays != [] or (entry["stage"] == "kept" and not due?) -> seen(entry, stays)
      why = not_there(entry) -> seen(entry, [why])
      due? -> take(entry)
      true -> seen(entry, [])
    end
  end

  # Why it stays: `[]` when nothing says so, or `:later`.
  defp looked(%{"left" => [_ | _] = left}, _read?), do: [%{"why" => "left", "names" => left}]

  defp looked(entry, read?) do
    wait = if read?, do: 1_200_000, else: 300_000
    entry |> asked("source", %{"read" => read?}, wait) |> stays()
  end

  defp asked(entry, op, more, wait) do
    others = others(entry["machine"], Enum.map(entry["folders"], & &1["path"]))
    params = Map.merge(%{"folders" => entry["folders"], "others" => others}, more)
    Moves.ask(entry["machine"], op, params, wait, true)
  end

  defp stays({:ok, %{"ok" => true, "removed" => _}}), do: :gone

  defp stays({:ok, %{"ok" => true, "stays" => stays}}) do
    case Enum.reject(stays, &(&1["why"] == "gone")) do
      [] when stays != [] -> :gone
      stays -> stays
    end
  end

  defp stays({:ok, _}), do: [%{"why" => "old"}]
  # Asked again when it is there.
  defp stays({:error, _}), do: :later

  # The machine each folder went on to has it, or why it is not known to.
  defp not_there(entry) do
    entry["folders"]
    |> Enum.map(&(&1["there"] || there_now(entry)))
    |> Enum.group_by(&hd/1, &List.last/1)
    |> Enum.find_value(fn {machine, paths} ->
      name = (Machines.get(machine) || %{name: entry["to_name"]}).name
      wanted = Enum.uniq(paths)

      why =
        case Moves.ask(machine, "source_there", %{"paths" => wanted}, 60_000, true) do
          {:ok, %{"ok" => true, "there" => there}} -> if wanted -- there != [], do: "to_gone"
          {:ok, _} -> "to_old"
          {:error, _} -> "to_away"
        end

      why && %{"why" => why, "names" => [name]}
    end)
  end

  # Of one written down before where it went was: where its agent works.
  defp there_now(entry) do
    case Agents.get(entry["agent"]) do
      nil -> [entry["to"], nil]
      agent -> [agent.machine_id, Agents.full_folder(agent)]
    end
  end

  # From here on nobody can keep it. Unless a person has just said so, or a
  # move of its agent began: that one is written down before it looks at
  # what the agent left, so one of the two sees the other. And its machine
  # does one thing at a time with it.
  defp take(entry) do
    case claim(entry["id"], &same?(&1, entry), %{"stage" => "removing"}) do
      nil ->
        :ok

      taken ->
        if Moves.kept(entry["agent"]) == nil do
          seen(taken, taken |> asked("source_remove", %{}, 300_000) |> stays())
        else
          seen(taken, [%{"why" => "moving"}])
        end
    end
  end

  # As it was looked at, whatever was done meanwhile.
  defp same?(now, entry),
    do: Map.take(now, ~w(stage folders asked)) == Map.take(entry, ~w(stage folders asked))

  defp seen(entry, stays) do
    changes =
      case stays do
        :gone ->
          mine? = entry["stage"] in ["going", "removing"]
          %{"stage" => "gone", "at" => now(), "by_hand" => not mine?}

        [] ->
          if entry["stage"] == "stays", do: day(), else: %{"look_at" => entry["until"]}

        :later ->
          %{"look_at" => now() + 60_000}

        # A move has something to do with it: looked at again after that.
        [%{"why" => "moving"} | _] ->
          %{"stage" => "kept", "until" => now(), "look_at" => now() + 60_000}

        [%{"why" => why} = first | _] ->
          %{
            "stage" => "stays",
            "why" => why,
            "names" => first["names"] || [],
            "look_at" => now() + if(why == "to_away", do: 60_000, else: @hour)
          }
      end

    # Unless a person said something else of it meanwhile, or its agent moved on.
    claim(entry["id"], &same?(&1, entry), Map.put(changes, "looked", now()))
  end

  @doc """
  Where every other agent of `machine` works (archived ones too), for
  folders at `paths` there: `[[name, path]]`. Its folder, and, for one whose
  folder holds one of those, what in them its record says it worked in.
  """
  def others(machine, paths) do
    for agent <- Agents.list() ++ Agents.archived(),
        agent.machine_id == machine,
        folder = Agents.full_folder(agent),
        is_binary(folder),
        path <- [folder | touched(agent, folder, paths)],
        uniq: true,
        do: [agent.name, path]
  end

  defp touched(agent, folder, paths) do
    if Enum.any?(paths, &(&1 != folder and within?(&1, folder))) do
      agent.id
      |> Agents.Server.record_items()
      |> Moves.touched(folder)
      |> Enum.filter(fn at -> Enum.any?(paths, &within?(at, &1)) end)
      |> Enum.take(20)
    else
      []
    end
  end

  # Whichever letters it was written in: most Macs take them for the same,
  # and one more that is asked about does no harm.
  defp within?(path, dir) do
    {path, dir} = {String.downcase(path), String.downcase(dir)}
    path == dir or String.starts_with?(path, dir <> "/")
  end

  defp now, do: Loopyard.now()

  # --- on disk ---

  defp file, do: Loopyard.path(["moves", "sources.json"])

  # Change one, if `may?` still says so of it as it is written: the entry as
  # it is then, or nil.
  defp claim(id, may?, changes) do
    me = {make_ref(), self()}

    change(fn entries ->
      for e <- entries do
        if e["id"] == id and may?.(e) do
          e = Map.merge(e, changes)
          Process.put(me, e)
          e
        else
          e
        end
      end
    end)

    Process.delete(me)
  end

  defp change(fun) do
    Moves.edit(file(), [], fun)
    Loopyard.broadcast(@topic, :sources)
    :ok
  end
end
