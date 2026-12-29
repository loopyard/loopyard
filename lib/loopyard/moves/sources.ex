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

  An entry's `"stage"`:

    * `"waits"`: the agent has not started on the new machine yet;
    * `"kept"`: removed at `"until"`;
    * `"stays"`: with `"why"`, or because someone said so (`"asked"`);
    * `"going"`: to be removed now;
    * `"gone"`: removed; said for a day.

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
    used = for rel <- plan["going"] || [], do: place(plan["to_base"], plan["to_start"], rel)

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
      "folders" => result["folders"] || [],
      "left" => result["left"] || [],
      "stage" => "waits",
      "at" => Loopyard.now()
    }

    change(fn entries ->
      entries =
        for e <- entries, e["id"] != entry["id"], e = without(e, plan["to"], used), do: e

      if entry["folders"] == [], do: entries, else: [entry | entries]
    end)
  end

  defp place(base, _start, "."), do: base
  defp place(_base, start, rel), do: Path.join(start, rel)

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

  @doc "Keep it: it is not removed by itself any more."
  def keep(id), do: put(id, %{"stage" => "stays", "asked" => true, "why" => nil})

  @doc "Remove it now, if nothing says it should stay."
  def remove(id) do
    case Enum.find(list(), &(&1["id"] == id)) do
      nil ->
        {:error, "It is not there any more."}

      entry ->
        if removable?(entry) do
          put(id, %{"stage" => "going", "look_at" => Loopyard.now(), "asked" => false})
          GenServer.cast(__MODULE__, :look)
        else
          {:error, line(entry)}
        end
    end
  end

  def keepable?(entry), do: entry["stage"] in ["waits", "kept"]

  def removable?(entry),
    do: entry["stage"] == "kept" or (entry["stage"] == "stays" and entry["asked"] == true)

  def there?(entry), do: entry["stage"] in ["waits", "kept", "stays"]

  @doc "What is to be said of one, in a line or two."
  def line(%{"stage" => "gone"} = e), do: "The folder on #{e["machine_name"]} was removed."

  def line(%{"stage" => "going"} = e) do
    if Machines.attached?(e["machine"]),
      do: "The folder on #{e["machine_name"]} is being removed.",
      else: "The folder is removed as soon as #{e["machine_name"]} is back."
  end

  def line(e) do
    there = "The folder on #{e["machine_name"]} is still there"

    case e do
      %{"stage" => "waits"} ->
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

  defp why(%{"why" => why} = e) do
    names = Enum.join(e["names"] || [], ", ")
    machine = e["machine_name"]

    case why do
      "changed" -> "it changed since the move (#{names})."
      "left" -> "it holds what could not be carried (#{names})."
      "agents" -> "#{names} also works in it."
      "worktrees" -> "other worktrees on #{machine} belong to its repository (#{names})."
      "locked" -> "git was told to keep this worktree."
      "root" -> "agents may start in it, or in a folder in it."
      "old" -> "#{machine} needs its update before it can check it."
      _ -> "#{machine} has no list of what was sent, so it cannot be checked."
    end
  end

  # --- seeing to it ---

  @impl true
  def init(nil) do
    send(self(), :tick)
    {:ok, %{busy: %{}}}
  end

  @impl true
  def handle_cast(:look, state), do: {:noreply, look(state)}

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
      put(id, %{"look_at" => Loopyard.now() + @hour})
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
  defp over?(%{"stage" => "gone", "at" => at}, now), do: now - at > keep_ms()
  defp over?(entry, _now), do: Machines.get(entry["machine"]) == nil

  defp due?(entry, now) do
    entry["stage"] in ["kept", "stays", "going"] and entry["asked"] != true and
      (entry["look_at"] || 0) <= now and Machines.attached?(entry["machine"]) and
      Moves.kept(entry["agent"]) == nil
  end

  defp see_to(entry) do
    due? = entry["stage"] == "going" or (entry["stage"] == "kept" and entry["until"] <= now())
    params = %{"folders" => entry["folders"], "others" => others(entry)}
    {op, wait} = if due?, do: {"source_remove", 1_200_000}, else: {"source", 300_000}

    answer =
      if entry["left"] != [],
        do: {:ok, %{"ok" => true, "stays" => [%{"why" => "left", "names" => entry["left"]}]}},
        else: Moves.ask(entry["machine"], op, params, wait, true)

    seen(entry, answer)
  end

  defp seen(entry, answer) do
    changes =
      case answer do
        {:ok, %{"ok" => true, "removed" => _}} ->
          gone()

        {:ok, %{"ok" => true, "stays" => []}} ->
          if entry["stage"] == "stays", do: day(), else: %{"look_at" => entry["until"]}

        {:ok, %{"ok" => true, "stays" => stays}} ->
          case Enum.reject(stays, &(&1["why"] == "gone")) do
            [] -> gone()
            [%{"why" => why} = first | _] -> stays(why, first["names"] || [])
          end

        {:ok, _} ->
          stays("old", [])

        # Asked again when it is there.
        {:error, _} ->
          %{"look_at" => now() + 60_000}
      end

    # Unless a person said something else of it meanwhile.
    change(fn entries ->
      for e <- entries,
          do:
            if(e["id"] == entry["id"] and e["stage"] == entry["stage"],
              do: Map.merge(e, changes),
              else: e
            )
    end)
  end

  defp gone, do: %{"stage" => "gone", "at" => now()}

  defp stays(why, names),
    do: %{"stage" => "stays", "why" => why, "names" => names, "look_at" => now() + @hour}

  # Where every other agent of that machine works: its folder, and, for one
  # whose folder holds this one, what in it its record says it worked in.
  defp others(entry) do
    paths = Enum.map(entry["folders"], & &1["path"])

    for agent <- Agents.list() ++ Agents.archived(),
        agent.machine_id == entry["machine"],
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

  defp within?(path, dir), do: path == dir or String.starts_with?(path, dir <> "/")

  defp now, do: Loopyard.now()

  # --- on disk ---

  defp file, do: Loopyard.path(["moves", "sources.json"])

  defp put(id, changes) do
    change(fn entries ->
      for e <- entries, do: if(e["id"] == id, do: Map.merge(e, changes), else: e)
    end)
  end

  defp change(fun) do
    Moves.edit(file(), [], fun)
    Loopyard.broadcast(@topic, :sources)
    :ok
  end
end
