defmodule Loopyard.Moves.Queue do
  @moduledoc """
  Several agents moved to one machine: a queue of single moves
  (`Loopyard.Moves`), made one after another and kept on disk.

  `plan/2` works out every agent's move and adds them up against the room
  on the new machine. Agents that share a folder move together: the
  folder goes once, with the first of them, and the others take only what
  is their own (their session record and attached files). `start/1` keeps
  the queue (`moves/queue.json`) and begins. Each agent's move is the
  whole single move, with its own steps on its own page; one that fails
  is said and the rest go on. An agent whose folder was to go with one
  that did not arrive is left where it is.

  One queue at a time. A server that stops in the middle picks the queue
  up as it starts: the move it was making is gone on with, or finished, by the
  agent itself (`Loopyard.Agents.Server`), and is read off where the agent
  now is.
  """
  use GenServer
  use Loopyard.StateVersion, version: 2, keys: [:queue, :carriers, :progress, :looking]

  alias Loopyard.{Agents, Machines, Moves}

  @topic "moves:queue"

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  def subscribe, do: Loopyard.subscribe(@topic)

  @doc "The queue as it stands (running or over), or nil when there is none."
  def get, do: GenServer.call(__MODULE__, :get)

  @doc "Put away a queue that is over."
  def clear, do: GenServer.call(__MODULE__, :clear)

  @doc """
  What moving `agents` (ids) to machine `to` would be: each one's plan
  (`Loopyard.Moves.plan/3`), with `"ride"` on those whose folder goes with
  another's, the total against the room there, and whether it can begin
  (`"ok"`: at least one agent can move and all that can fit together).
  Agents that cannot move are listed with why, and are left out.

  Each folder goes to the same path on the new machine, or, with
  `under`, into that folder there under its own name.
  """
  def plan(agents, to, under \\ nil) when is_list(agents) do
    target = Machines.get(to)
    under = if is_binary(under) and String.trim(under) != "", do: String.trim(under)

    one = fn id ->
      plan = Agents.move_plan(id, to)

      if under && is_binary(plan["from_base"]),
        do:
          Agents.move_plan(id, to, %{"path" => Path.join(under, Path.basename(plan["from_base"]))}),
        else: plan
    end

    rows =
      agents
      |> Enum.uniq()
      |> Task.async_stream(
        fn id -> {id, Agents.get(id), one.(id)} end,
        timeout: 200_000,
        max_concurrency: 4,
        ordered: true
      )
      |> Enum.map(fn {:ok, row} -> row end)
      |> Enum.filter(fn {_id, agent, _plan} -> agent != nil end)

    # The first agent of each folder carries it; the others ride.
    {items, _leads} =
      Enum.map_reduce(rows, %{}, fn {id, agent, plan}, leads ->
        key = {plan["from"], plan["from_base"], plan["to_base"]}
        lead = plan["from_base"] && leads[key]

        cond do
          lead ->
            riding = Agents.move_plan(id, to, %{"ride" => lead.name, "path" => plan["to_base"]})
            {item(agent, riding, lead), leads}

          plan["ok"] == true ->
            {item(agent, plan, nil), Map.put(leads, key, agent)}

          true ->
            {item(agent, plan, nil), leads}
        end
      end)

    moving = Enum.filter(items, & &1["ok"])
    bytes = Enum.sum(for i <- moving, do: i["bytes"] || 0)
    free = Enum.find_value(items, & &1["free"])
    fits = not is_integer(free) or bytes + 64_000_000 <= free

    %{
      "to" => to,
      "to_name" => target && target.name,
      "items" => items,
      "bytes" => bytes,
      "free" => free,
      "fits" => fits,
      "ok" => target != nil and moving != [] and fits
    }
  end

  defp item(agent, plan, lead) do
    ride = lead && lead.name

    # Before the first has moved, a rider's folder is not there yet: that
    # is looked at again when its turn comes. Everything else is as said.
    problem =
      plan["problem"] ||
        Enum.find_value(plan["checks"] || [], fn check ->
          (check["ok"] == false and not (ride != nil and check["text"] =~ "goes with")) &&
            check["text"]
        end)

    %{
      "agent" => agent.id,
      "name" => agent.name,
      "archived" => agent.archived,
      "from_name" => plan["from_name"],
      "from_path" => plan["from_path"],
      "to_path" => plan["to_path"],
      "path" => plan["to_base"],
      "bytes" => plan["bytes"],
      "free" => plan["free"],
      "ride" => ride,
      "lead" => lead && lead.id,
      "ok" => problem == nil,
      "state" => if(problem == nil, do: "waiting", else: "left"),
      "said" => problem
    }
  end

  @doc """
  Cancel one agent's move: one that waits its turn is left where it is, and
  one that is under way is put back (an archived one too, which has no page
  of its own to say so on).
  """
  def cancel(agent), do: GenServer.call(__MODULE__, {:cancel, agent})

  @doc "Begin what `plan/2` worked out. `:ok`, or `{:error, text}`."
  def start(%{"ok" => true} = plan), do: GenServer.call(__MODULE__, {:start, plan})
  def start(_plan), do: {:error, "This cannot be begun as it stands."}

  # --- the queue ---

  defp file, do: Loopyard.path(["moves", "queue.json"])

  @impl true
  def init(nil) do
    queue =
      with {:ok, text} <- File.read(file()), {:ok, %{} = queue} <- Jason.decode(text) do
        queue
      else
        _ -> nil
      end

    # An archived agent has no server to go on with or finish its own move.
    carriers = for {id, run} <- Moves.recover_archived(), into: %{}, do: {id, carrier(id, run)}
    if running?(queue), do: send(self(), :next)
    {:ok, %{queue: queue, carriers: carriers, progress: %{}, looking: nil}}
  end

  # The process that carries an archived agent: `run` is told whom to tell
  # how far it has got. It says how it ended, and if it cannot, its end does.
  # It ends with this process: the next one goes on with the move itself
  # (`init/1`), and two may not carry one move.
  defp carrier(id, run) do
    queue = self()

    {pid, _ref} =
      spawn_monitor(fn ->
        result = run.(&send(queue, {:progress, id, &1}))
        send(queue, {:archived_moved, id, result})
      end)

    spawn(fn ->
      {mine, theirs} = {Process.monitor(queue), Process.monitor(pid)}

      receive do
        {:DOWN, ^mine, _, _, _} -> Process.exit(pid, :kill)
        {:DOWN, ^theirs, _, _, _} -> :ok
      end
    end)

    pid
  end

  defp running?(nil), do: false
  defp running?(queue), do: Enum.any?(queue["items"], &(&1["state"] in ["waiting", "moving"]))

  @impl true
  def handle_call(:get, _from, state), do: {:reply, view(state), state}

  def handle_call(:clear, _from, state) do
    if running?(state.queue) do
      {:reply, {:error, "It is still running."}, state}
    else
      File.rm(file())
      Loopyard.broadcast(@topic, :queue)
      {:reply, :ok, %{state | queue: nil}}
    end
  end

  def handle_call({:cancel, agent}, _from, state) do
    item = state.queue && Enum.find(state.queue["items"], &(&1["agent"] == agent))

    case {item && item["state"], state.carriers[agent]} do
      {"waiting", _} ->
        {:reply, :ok, put(state, agent, %{"state" => "left", "said" => "Cancelled."})}

      {_, pid} when is_pid(pid) ->
        send(pid, :cancel_move)
        {:reply, :ok, state}

      # Its own server puts it back, and says so to whoever looks (`look/2`).
      {"moving", nil} ->
        spawn(fn -> Agents.move_cancel(agent) end)
        {:reply, :ok, state}

      _ ->
        {:reply, {:error, "It is not being moved."}, state}
    end
  end

  def handle_call({:start, plan}, _from, state) do
    if running?(state.queue) or state.looking != nil do
      {:reply, {:error, "Agents are being moved already. Wait for that to end."}, state}
    else
      queue = %{
        "id" => Loopyard.new_id(),
        "to" => plan["to"],
        "to_name" => plan["to_name"],
        "started_at" => Loopyard.now(),
        "items" => plan["items"]
      }

      send(self(), :next)
      {:reply, :ok, keep(%{state | queue: queue})}
    end
  end

  defp view(%{queue: nil}), do: nil

  defp view(%{queue: queue} = state) do
    items =
      for item <- queue["items"] do
        cond do
          item["state"] == "moving" -> Map.put(item, "progress", state.progress[item["agent"]])
          looking?(state, item) -> Map.put(item, "looking", true)
          true -> item
        end
      end

    Map.merge(queue, %{"items" => items, "running" => running?(queue)})
  end

  defp looking?(state, item),
    do: state.looking != nil and elem(state.looking, 1) == item["agent"]

  defp keep(state) do
    File.mkdir_p!(Path.dirname(file()))
    Loopyard.write_private!(file(), Jason.encode_to_iodata!(state.queue))
    Loopyard.broadcast(@topic, :queue)
    state
  end

  defp put(state, agent, changes) do
    items =
      Enum.map(state.queue["items"], fn item ->
        if item["agent"] == agent, do: Map.merge(item, changes), else: item
      end)

    keep(%{state | queue: Map.put(state.queue, "items", items)})
  end

  # One at a time: the one that was moving when the server last stopped is
  # read off where its agent now is; then the next that waits.
  @impl true
  def handle_info(:next, %{queue: nil} = state), do: {:noreply, state}
  def handle_info(:next, %{looking: {_, _}} = state), do: {:noreply, state}

  def handle_info(:next, state) do
    items = state.queue["items"]
    moving = Enum.find(items, &(&1["state"] == "moving"))
    waiting = Enum.find(items, &(&1["state"] == "waiting"))

    cond do
      moving ->
        Process.send_after(self(), {:look, moving["agent"]}, 250)
        {:noreply, state}

      waiting ->
        {:noreply, begin(state, waiting)}

      true ->
        {:noreply, state}
    end
  end

  def handle_info({:progress, agent, progress}, state) do
    Loopyard.broadcast(@topic, :queue)
    {:noreply, %{state | progress: Map.put(state.progress, agent, progress)}}
  end

  def handle_info({:archived_moved, agent, result}, state) do
    send(self(), :next)

    state = %{
      state
      | carriers: Map.delete(state.carriers, agent),
        progress: Map.delete(state.progress, agent)
    }

    case {state.queue, result} do
      {nil, _} -> {:noreply, state}
      {_, :ok} -> {:noreply, put(state, agent, %{"state" => "done", "said" => nil})}
      {_, {:error, line}} -> {:noreply, put(state, agent, %{"state" => "failed", "said" => line})}
    end
  end

  # The one whose turn it is was looked at, and begun if it has a server.
  def handle_info({:DOWN, ref, :process, _, why}, %{looking: {ref, id}} = state) do
    state = %{state | looking: nil}
    item = state.queue && Enum.find(state.queue["items"], &(&1["agent"] == id))

    case {item, why} do
      {%{"state" => "waiting"}, {:begun, result}} ->
        {:noreply, begun(state, id, result)}

      {%{"state" => "waiting"}, _} ->
        {:noreply, begun(state, id, {:error, "It could not be looked at."})}

      # Cancelled meanwhile.
      _ ->
        if why == {:begun, :ok}, do: spawn(fn -> Agents.move_cancel(id) end)
        send(self(), :next)
        {:noreply, state}
    end
  end

  # Its carrier ended without saying how: everything is put back. Unless all
  # of it was in place: the agent may be there by now, and it is finished,
  # as after a restart (`Loopyard.Moves.recover_archived/0`).
  def handle_info({:DOWN, _ref, :process, pid, _why}, state) do
    case Enum.find(state.carriers, fn {_id, carrier} -> carrier == pid end) do
      {id, _pid} ->
        case Moves.kept(id) do
          {_plan, "placed"} ->
            {:noreply, put_in(state.carriers[id], carrier(id, Moves.finishing(id)))}

          kept ->
            with {plan, _stage} <- kept do
              Moves.put_back(plan)
              Moves.forget(id)
            end

            line = "It stopped unexpectedly on the way. Everything was put back."
            send(self(), {:archived_moved, id, {:error, line}})
            {:noreply, state}
        end

      nil ->
        {:noreply, state}
    end
  end

  def handle_info({:look, agent}, state) do
    item = state.queue && Enum.find(state.queue["items"], &(&1["agent"] == agent))

    cond do
      item == nil or item["state"] != "moving" ->
        {:noreply, state}

      # An archived agent's move is being carried, and says itself when it is over.
      is_map_key(state.carriers, agent) ->
        {:noreply, state}

      true ->
        look(state, agent)
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp look(state, agent) do
    case outcome(agent, state.queue["to"]) do
      :going ->
        Process.send_after(self(), {:look, agent}, 250)
        {:noreply, state}

      :done ->
        send(self(), :next)
        {:noreply, put(state, agent, %{"state" => "done", "said" => nil})}

      {:failed, line} ->
        send(self(), :next)
        {:noreply, put(state, agent, %{"state" => "failed", "said" => line})}
    end
  end

  # How an agent's move stands, by the agent itself: what its page shows.
  defp outcome(id, to) do
    # An agent that does not answer in time (a busy machine) has said
    # nothing about its move: it is asked again, never taken as put back.
    move =
      try do
        Agents.view(id)[:move]
      catch
        _, _ -> :unanswered
      end

    # Read after its move, never before: a move that ends between the two
    # looks is then seen on the new machine, not taken as put back.
    agent = Agents.get(id)

    case {agent, move} do
      {nil, _} -> {:failed, "The agent is not there any more."}
      {_, :unanswered} -> :going
      {_, %{outcome: :done, to: ^to}} -> :done
      {_, %{outcome: :going}} -> :going
      {%{machine_id: ^to}, _} -> :done
      {_, %{outcome: {:failed, line}}} -> {:failed, line}
      # Nothing said and not there: the server stopped and it was put back.
      _ -> {:failed, "It was put back where it was when the server stopped."}
    end
  end

  defp begin(state, item) do
    id = item["agent"]
    lead = item["lead"] && Enum.find(state.queue["items"], &(&1["agent"] == item["lead"]))

    if lead && lead["state"] != "done" do
      send(self(), :next)

      put(state, id, %{
        "state" => "left",
        "said" => "Its folder was to go with #{lead["name"]}, which was not moved."
      })
    else
      # Looked at afresh: what moved before it changed the room there.
      opts = %{"path" => item["path"]}
      opts = if item["ride"], do: Map.put(opts, "ride", item["ride"]), else: opts
      to = state.queue["to"]
      # Not in here: a slow machine takes minutes to answer, and whoever
      # looks at the queue, or cancels, would wait as long.
      {_pid, ref} = spawn_monitor(fn -> exit({:begun, looked(id, to, opts)}) end)
      Loopyard.broadcast(@topic, :queue)
      %{state | looking: {ref, id}}
    end
  end

  # Archived: nothing to stop or start, and no server of its own to carry
  # it. It is carried from here, and says when it is over.
  defp looked(id, to, opts) do
    agent = Agents.get(id)

    # Begun just before this server stopped, and gone on with by itself.
    going? =
      match?(%{archived: false}, agent) and
        match?(%{outcome: :going, to: ^to}, Agents.view(id)[:move])

    plan = if going?, do: %{}, else: Agents.move_plan(id, to, opts)

    cond do
      going? -> :ok
      plan["ok"] != true -> {:error, plan["problem"] || Moves.first_problem(plan)}
      match?(%{archived: true}, agent) -> {:archived, agent, plan}
      true -> Agents.move_machine(id, plan)
    end
  end

  defp begun(state, id, {:archived, agent, plan}) do
    carrier = carrier(id, &Moves.move_archived(agent, plan, &1))
    state |> put_in([:carriers, id], carrier) |> begun(id, :ok)
  end

  defp begun(state, id, :ok) do
    Process.send_after(self(), {:look, id}, 250)
    put(state, id, %{"state" => "moving", "said" => nil})
  end

  defp begun(state, id, {:error, line}) do
    send(self(), :next)
    put(state, id, %{"state" => "failed", "said" => line})
  end
end
