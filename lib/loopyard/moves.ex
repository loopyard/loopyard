defmodule Loopyard.Moves do
  @moduledoc """
  Continuing an agent on another machine: its folder, as it is, packed on
  the machine it leaves, carried through this server and unpacked on the
  machine it goes to (`LoopyardRunner.Pack`), with the record its coding
  agent keeps of the session and the files people attached.

  Nothing is copied through git and no server is contacted: the pack goes
  over the links the two machines already have here, one stream read from
  the old machine and written to the new one as it comes. This server
  keeps none of it, in memory or on disk, beyond the piece in hand.

  A move is all or nothing. Each folder is written beside where it is to
  go and renamed into place only when every part came and is what its
  sender listed. The agent's record changes machine only once everything is
  there, so a move that stops anywhere leaves the agent startable where it
  was. The folder on the machine it leaves is not touched until the agent has
  started on the new one; what becomes of it then is `Loopyard.Moves.Sources`'.
  Every stage of a move is named in `Loopyard.Moves.Stage`.

  When a machine's link drops, or its runner or this server stops, the move
  waits and then does the same again from the top: each part is listed
  afresh, the new machine says what of it lies there already, and only the
  rest is sent. Nothing about how far it had got is kept here. It waits
  ten minutes, each time anything more has arrived; after that the agent
  goes on where it was. What had arrived stays on the new machine for a
  day (`left/1`), so that the same move made by hand sends only the rest as
  well. A cancelled move leaves nothing (`discard/2`).

  `plan/3` works out what a move would be and whether it can be made,
  changing nothing; `run/2` makes it, for `Loopyard.Agents.Server`, which
  owns the agent's part (stopping it first, and starting it after).
  """

  alias Loopyard.{Accounts, Agent, Agents, Folders, Machines}
  alias Loopyard.Inference.{Context, Session}
  alias Loopyard.Moves.{Rate, Sources}

  require Logger

  # --- which machines ---

  @doc "Whether a machine can pack and unpack now: its runner is attached and says so."
  def offered?(machine_id), do: why_not(machine_id) == nil

  @doc "Why a machine cannot take part in a move now, in a line; nil when it can."
  def why_not(machine_id) do
    facts = Machines.facts(machine_id)

    cond do
      not Machines.attached?(machine_id) ->
        "It is offline."

      get_in(facts, ["services", "pack"]) == "listed" ->
        nil

      is_map(facts["services"]) and facts["services"]["pack"] == "unsupported" ->
        "Its system cannot do this yet."

      true ->
        "It needs its update first."
    end
  end

  # --- asking a machine ---

  @doc """
  Ask a machine's runner about packing (`{:pack, ref, op, params}`):
  `{:ok, answer}` (a map with `"ok"`), or `{:error, :offline | :timeout}`.
  """
  def ask(machine_id, op, params, timeout \\ 30_000, same_link? \\ false) do
    ref = Loopyard.new_id() <> Loopyard.new_id()
    link = same_link? && link(machine_id)
    Loopyard.subscribe("pack:" <> ref)

    try do
      case Machines.send_to(machine_id, {:pack, ref, op, params}) do
        :ok ->
          heard(machine_id, ref, link, now() + timeout)

        :offline ->
          {:error, :offline}
      end
    after
      Phoenix.PubSub.unsubscribe(Loopyard.PubSub, "pack:" <> ref)
    end
  end

  # An answer that takes a while is not waited for on a link that dropped
  # since it was asked for (`link`, when that is wanted).
  defp heard(machine_id, ref, link, until) do
    receive do
      {:packed, ^machine_id, ^ref, %{"ok" => _} = answer} -> {:ok, answer}
    after
      min(1_000, max(until - now(), 0)) ->
        cond do
          now() >= until -> {:error, :timeout}
          link && link(machine_id) != link -> {:error, :offline}
          true -> heard(machine_id, ref, link, until)
        end
    end
  end

  defp link(machine_id), do: Loopyard.RunnerLink.peer(Machines.runner(machine_id))

  @doc false
  # What a runner said (`Loopyard.RunnerLink.deliver/2`): to whoever asked.
  def answered(machine_id, ref, answer),
    do: Loopyard.broadcast("pack:" <> ref, {:packed, machine_id, ref, answer})

  # --- what a move would be ---

  @doc """
  What continuing `agent` on machine `to` would be, and whether it can be
  made: a plain map (it is kept on disk while the move runs). Nothing is
  changed on either machine.

  `opts`: `"path"` (where its folder goes on the new machine, as typed:
  `~/...` or a full path; the same place by default), `"chosen"` (for a
  start folder that holds several projects, the ones to take, by their
  path under it), `"touched"` (paths the agent worked in, from its
  record) and `"ports"` (what it has open).

  `"problem"` is set, a line, when the move cannot be worked out at all;
  otherwise `"checks"` lists what was looked at, each `"ok"` or not, and
  `"ok"` says whether every one that matters holds.
  """
  def plan(%Agent{} = agent, to, opts \\ %{}) do
    from = agent.machine_id
    to_machine = Machines.get(to)
    from_machine = Machines.get(from)
    account = Accounts.get(agent.account_id)
    kind = Loopyard.AgentVersions.kind(account)

    # The same move as one that did not get to its end: what arrived for
    # that is used.
    left = left(agent.id)
    id = if left && left["to"] == to, do: left["move"], else: Loopyard.new_id()

    base = %{
      "id" => id,
      "agent" => agent.id,
      "name" => agent.name,
      "from" => from,
      "to" => to,
      "from_name" => from_machine && from_machine.name,
      "to_name" => to_machine && to_machine.name,
      "from_folder" => agent.folder,
      "kind" => to_string(kind)
    }

    # What it left on that machine when it moved away from there.
    over = Sources.of(agent.id, to)

    with :ok <- can(to_machine != nil, "There is no such machine."),
         :ok <- can(to != from, "It is on #{to_machine.name} already."),
         :ok <- can(why_not(from) == nil, "#{from_machine.name} cannot send it: #{why_not(from)}"),
         :ok <- can(why_not(to) == nil, "#{to_machine.name} cannot take it: #{why_not(to)}"),
         {:ok, measured} <- measure(agent, kind, opts),
         {:ok, room, to_base} <- room(agent, measured, to_machine, opts, id, over) do
      measured = joins(measured, agent, to_machine, to_base, over)

      Map.merge(
        base,
        build(agent, measured, room, to_base, to_machine, from_machine, account, kind, opts, over)
      )
    else
      {:error, line} -> Map.merge(base, %{"ok" => false, "problem" => line})
    end
  end

  defp can(true, _line), do: :ok
  defp can(false, line), do: {:error, line}

  defp measure(agent, kind, opts) do
    params = %{
      "start" => Agents.full_folder(agent),
      "touched" => opts |> Map.get("touched", []) |> Enum.take(2_000),
      "session" => session_unit(agent, kind, Agents.full_folder(agent)),
      "files" => agent.id
    }

    name = Machines.get(agent.machine_id).name

    case ask(agent.machine_id, "measure", params, measure_ms()) do
      {:ok, %{"ok" => true} = measured} ->
        {:ok, measured}

      {:ok, %{"why" => "missing"}} ->
        {:error, "#{agent.folder} is not there on #{name} any more, so there is nothing to move."}

      {:ok, %{"why" => "outside"}} ->
        {:error, "#{agent.folder} is outside the folders agents may use on #{name}."}

      {:ok, %{"why" => why}} ->
        {:error, "#{name} could not look at the folder: #{why}."}

      {:error, :timeout} ->
        {:error, "#{name} took too long to measure the folder. Try again."}

      {:error, :offline} ->
        {:error, "#{name} is offline."}
    end
  end

  defp measure_ms, do: Application.get_env(:loopyard, :move_measure_ms, 150_000)

  # The record a coding agent keeps of the session, as the runner finds it.
  defp session_unit(%Agent{session_id: id} = agent, kind, cwd) when is_binary(id) and id != "" do
    %{
      "kind" => "session",
      "harness" => to_string(kind),
      "session" => id,
      "cwd" => cwd,
      "account" => agent.account_id
    }
  end

  defp session_unit(_agent, _kind, _cwd), do: nil

  # Where it would go: the same place by default, as that machine has it.
  defp room(agent, measured, to_machine, opts, id, over) do
    from_home = Machines.get(agent.machine_id).home
    same = measured["base"] |> Folders.tilde(from_home || "/") |> Context.expand(to_machine.home)
    typed = clean(opts["path"])
    was = over && over["base"]
    wanted = if typed, do: Context.expand(typed, to_machine.home), else: was || same
    units = for p <- measured["projects"], do: p["path"]

    ask = fn start ->
      params = %{"start" => start, "units" => units, "move" => id}
      overs = overs(over, units, start)
      paths = for {unit, _part} <- overs, do: there(start, unit)

      # Every file of what it left there is looked at, and who works there.
      params =
        Map.merge(params, %{
          "over" => Map.new(overs, fn {unit, folder} -> {unit, folder["part"]} end),
          "shas" => Map.new(overs, fn {unit, folder} -> {unit, folder["sha"]} end),
          "others" => Sources.others(to_machine.id, paths)
        })

      ask(to_machine.id, "room", params, 120_000)
    end

    case ask.(wanted) do
      {:ok, %{"ok" => true, "inside" => false, "roots" => [root | _]}} when typed == nil ->
        # The same place is not one agents may start in there: the first
        # folder that is, with the same name.
        other = Path.join(root, Path.basename(wanted))

        case ask.(other) do
          {:ok, %{"ok" => true} = room} -> {:ok, room, other}
          _ -> {:error, "#{to_machine.name} did not answer. Try again."}
        end

      {:ok, %{"ok" => true} = room} ->
        {:ok, room, wanted}

      {:ok, %{"why" => why}} ->
        {:error, "#{to_machine.name} could not look at #{wanted}: #{why}."}

      {:error, :offline} ->
        {:error, "#{to_machine.name} is offline."}

      {:error, :timeout} ->
        {:error, "#{to_machine.name} did not answer. Try again."}
    end
  end

  # Which of the folders that go have what the agent left at their place on
  # the new machine, and as what that was sent.
  defp overs(over, units, start) do
    for unit <- units,
        path = there(start, unit),
        %{"path" => ^path, "part" => _} = folder <- (over && over["folders"]) || [],
        into: %{},
        do: {unit, folder}
  end

  defp there(start, "."), do: start
  defp there(start, rel), do: Path.join(start, rel)

  # For each worktree: whether its repository is on the new machine too
  # (it then joins it there, and only what that one lacks is sent), and
  # what that one lacks.
  defp joins(measured, agent, to_machine, to_base, over) do
    from_home = Machines.get(agent.machine_id).home

    projects =
      for p <- measured["projects"] do
        path =
          if p["path"] == ".",
            do: measured["base"],
            else: Path.join(measured["start"], p["path"])

        with %{"main" => main} = facts <- p["facts"],
             same = main |> Folders.tilde(from_home || "/") |> Context.expand(to_machine.home),
             asked =
               facts
               |> Map.take(~w(head branch remotes roots))
               |> Map.merge(%{"same" => same, "over" => left_at(over, to_base, p["path"])}),
             {:ok, %{"ok" => true, "found" => repo} = found} when is_binary(repo) <-
               ask(to_machine.id, "repo", asked),
             at = is_binary(found["branch_at"]) && found["branch_at"],
             lacks = %{"path" => path, "have" => found["have"], "branch_at" => at || nil},
             {:ok, %{"ok" => true} = lacking} <-
               ask(agent.machine_id, "lacking", lacks, 120_000) do
          join = %{
            "repo" => repo,
            "have" => found["have"] || [],
            "checked_out" => is_binary(found["checked_out"]) && found["checked_out"],
            "continues" => lacking["continues"] != false,
            "commits" => lacking["commits"],
            "bytes" => lacking["bytes"]
          }

          # What travels is the worktree's own, and what is lacking there.
          own = p["own"] || %{}

          p
          |> Map.put("join", join)
          |> Map.merge(
            if is_integer(own["bytes"]) and is_integer(p["bytes"]) do
              %{
                "bytes" => own["bytes"] + (join["bytes"] || 0),
                "files" => own["files"],
                "whole" => p["bytes"]
              }
            else
              %{}
            end
          )
        else
          _ -> p
        end
      end

    Map.put(measured, "projects", projects)
  end

  defp left_at(over, to_base, rel) do
    path = there(to_base, rel)
    if Enum.any?((over && over["folders"]) || [], &(&1["path"] == path)), do: path
  end

  defp clean(value) when is_binary(value),
    do: if(String.trim(value) == "", do: nil, else: String.trim(value))

  defp clean(_), do: nil

  defp build(agent, measured, room, to_base, to_machine, from_machine, account, kind, opts, over) do
    one? = measured["one"]
    chosen = opts["chosen"]
    taken = Map.new(room["units"], &{&1["path"], &1})
    others = others(agent, measured)

    units =
      for p <- measured["projects"] do
        at = taken[p["path"]] || %{}

        Map.merge(p, %{
          "chosen" => one? or if(is_list(chosen), do: p["path"] in chosen, else: p["wrote"]),
          # What the agent left there itself, and is as it was: not in the way.
          "taken" => at["taken"] == true and at["left"] != true,
          "over" => at["left"] == true,
          # And why it is, when it is not as it was or not only its own.
          "stays" => why_left(at, left_at(over, to_base, p["path"]), to_machine),
          "there" => at["git"],
          "offer" => at["offer"] && Folders.tilde(at["offer"], to_machine.home || "/"),
          "others" => Map.get(others, p["path"], [])
        })
      end

    going = units |> Enum.filter(& &1["chosen"]) |> outermost()
    # One of several agents that share a folder and move together
    # (`Loopyard.Moves.Queue`): the folder goes once, with the first, and
    # this one takes only what is its own.
    ride = clean(opts["ride"])

    extra =
      if ride,
        do: [measured["attached"], measured["session"]],
        else: [measured["loose"], measured["attached"], measured["session"]]

    sized = if ride, do: extra, else: going ++ extra
    bytes = Enum.sum(for u <- sized, is_integer(u["bytes"]), do: u["bytes"])
    files = Enum.sum(for u <- sized, is_integer(u["files"]), do: u["files"])
    prefix = measured["prefix"]
    to_start = if prefix == "", do: to_base, else: Path.join(to_base, prefix)

    plan = %{
      "one" => one?,
      "from_base" => measured["base"],
      "from_start" => measured["start"],
      "prefix" => prefix,
      "to_base" => to_base,
      "to_start" => to_start,
      "to_folder" => Folders.tilde(to_start, to_machine.home || "/"),
      "to_path" => Folders.tilde(to_base, to_machine.home || "/"),
      "from_path" => Folders.tilde(measured["base"], from_machine.home || "/"),
      "units" => units,
      "going" => Enum.map(going, & &1["path"]),
      "loose" => measured["loose"],
      "attached" => measured["attached"],
      "session" => session_unit(agent, kind, measured["start"]),
      "session_size" => measured["session"],
      "bytes" => bytes,
      "files" => files,
      "free" => room["free"],
      "arrived" => min(room["arrived"] || 0, bytes),
      "ports" => opts["ports"] || [],
      "ride" => ride
    }

    plan = Map.put(plan, "asked", over != nil and over["asked"] == true)
    checks = checks(plan, room, to_machine, from_machine, account, kind, going)
    Map.merge(plan, %{"checks" => checks, "ok" => Enum.all?(checks, &(&1["ok"] != false))})
  end

  # `own`: whether it is what the agent left there. A runner that does not
  # say what became of it is from before it could look.
  defp why_left(%{"stays" => %{} = stays}, _own, to), do: Map.put(stays, "machine_name", to.name)
  defp why_left(%{"left" => true}, _own, _to), do: nil

  defp why_left(%{"taken" => true}, own, to) when is_binary(own),
    do: %{"why" => "old", "names" => [], "machine_name" => to.name}

  defp why_left(_at, _own, _to), do: nil

  # A folder chosen inside another chosen one travels with it, once.
  defp outermost(units) do
    paths = Enum.map(units, & &1["path"])

    Enum.reject(units, fn u ->
      Enum.any?(paths, &(&1 != u["path"] and String.starts_with?(u["path"], &1 <> "/")))
    end)
  end

  # Other agents on the same machine at work in a project: by name.
  defp others(agent, measured) do
    start = measured["start"]

    rows =
      for other <- Agents.list(),
          other.id != agent.id and other.machine_id == agent.machine_id,
          Agents.status(other).phase != :idle,
          folder = Agents.full_folder(other),
          p <- measured["projects"],
          path = if(p["path"] == ".", do: measured["base"], else: Path.join(start, p["path"])),
          folder == path or String.starts_with?(folder, path <> "/"),
          do: {p["path"], other.name}

    Enum.group_by(rows, &elem(&1, 0), &elem(&1, 1))
  end

  # What was looked at, each in a line: `"ok"` true, false (the move cannot
  # be made as it stands) or nil (only said).
  defp checks(plan, room, to_machine, from_machine, account, kind, going) do
    name = to_machine.name
    harness = Session.integrations(kind).cli
    unmeasured = Enum.filter(going, &(not is_integer(&1["bytes"])))
    blocked = Enum.filter(going, & &1["taken"])
    left = left_names(going)

    folder_checks(plan, room, to_machine, from_machine, going, unmeasured, blocked) ++
      for(u <- going, plan["ride"] == nil, line = git_line(u, plan, to_machine), do: line) ++
      [
        if(
          Loopyard.Installs.versions(Machines.facts(to_machine.id), to_string(kind)) != [] or
            is_binary(Machines.facts(to_machine.id)[to_string(kind)]),
          do: ok("#{harness} is on #{name}."),
          else: note("#{harness} is not on #{name} yet. It is installed as the agent starts.")
        ),
        if(Accounts.signed_in?(account),
          do: ok("The same account, #{account.name}, is used from #{name}."),
          else: no("Its account, #{account && account.name}, has no working sign-in.")
        ),
        case plan["ports"] do
          [] -> ok("No dev servers are open.")
          ports -> note("These end with the move: #{Enum.join(ports, ", ")}.")
        end
      ] ++
      session_check(plan, from_machine.name, name) ++
      if(left == [] or plan["ride"],
        do: [],
        else: [note("Not carried (neither file, folder nor link): #{Enum.join(left, ", ")}.")]
      ) ++
      for(
        u <- going,
        u["others"] != [],
        plan["ride"] == nil,
        do:
          note(
            "#{Enum.join(u["others"], ", ")} also works in #{said(u, plan)} and stays on #{from_machine.name}; the folder there is left as it is."
          )
      )
  end

  # Whether it picks up its own session there, said before the person
  # confirms. One that never ran has nothing to pick up.
  defp session_check(%{"session" => nil}, _from, _to), do: []

  defp session_check(%{"session_size" => %{"files" => files}}, _from, _to)
       when is_integer(files) and files > 0,
       do: [ok("Its session comes along, so it picks up where it was.")]

  defp session_check(_plan, from, to),
    do: [
      note(
        "Its session's record was not found on #{from}, so on #{to} it starts fresh from its notes."
      )
    ]

  # Its folder goes with another agent's move: it only has to be there.
  defp folder_checks(
         %{"ride" => ride} = plan,
         room,
         to_machine,
         _from,
         going,
         _unmeasured,
         blocked
       )
       when is_binary(ride) do
    [
      cond do
        not room["inside"] ->
          no("#{plan["to_path"]} is outside the folders agents may use on #{to_machine.name}.")

        going != [] and length(blocked) == length(going) ->
          ok("Its folder is on #{to_machine.name} already: it went with #{ride}.")

        true ->
          no("Its folder goes with #{ride}, and is not on #{to_machine.name}.")
      end
    ]
  end

  defp folder_checks(plan, room, to_machine, from_machine, going, unmeasured, blocked) do
    name = to_machine.name

    [
      cond do
        going == [] ->
          no("Nothing is chosen to move.")

        unmeasured != [] and Enum.any?(unmeasured, & &1["problem"]) ->
          no(hd(for u <- unmeasured, u["problem"], do: u["problem"]))

        unmeasured != [] ->
          no(
            "#{from_machine.name} could not measure #{said(hd(unmeasured), plan)} in time. Try again."
          )

        not is_integer(plan["free"]) ->
          note("#{size(plan["bytes"])} to move. #{name} did not say how much room it has.")

        # Written beside where it goes first, so it needs its own size free.
        plan["bytes"] - max(plan["arrived"], there_already(going)) + 64_000_000 > plan["free"] ->
          no("It does not fit: #{to_move(plan)}, #{size(plan["free"])} free on #{name}.")

        true ->
          ok("It fits: #{to_move(plan)}, #{size(plan["free"])} free on #{name}.")
      end,
      cond do
        not room["inside"] ->
          roots = Enum.map_join(room["roots"], ", ", &Folders.tilde(&1, to_machine.home || "/"))

          no(
            "#{plan["to_path"]} is outside the folders agents may use on #{name} (#{roots}). Choose a path inside one."
          )

        unit = Enum.find(blocked, &(&1["stays"]["why"] in ["old", "unknown"])) ->
          no(
            "#{said_there(unit, plan)} on #{name} is this agent's own copy, left there when it moved away. #{not_known(unit["stays"], name)}"
          )

        unit = Enum.find(blocked, & &1["stays"]) ->
          no(
            "#{said_there(unit, plan)} on #{name} is what it left there, and #{Sources.why(unit["stays"])} Nothing is written over it: choose another path."
          )

        blocked != [] and plan["one"] ->
          no(
            "#{plan["to_path"]} is there already on #{name} and holds something. Nothing is written over it: choose another path."
          )

        blocked != [] ->
          no(
            "Already there on #{name}, and never written over: #{Enum.map_join(blocked, ", ", & &1["path"])}. Leave them out, or choose another path."
          )

        # Its own copy, and all that is in it is where it comes from too.
        plan["asked"] and Enum.any?(going, & &1["over"]) ->
          note(
            "You asked to keep what it left on #{name}. Moved back, it works in that folder again: only what differs is sent."
          )

        Enum.any?(going, & &1["over"]) ->
          ok("What it left on #{name} is still there, as it was: only what differs is sent.")

        true ->
          ok("#{plan["to_path"]} is free on #{name}.")
      end
    ]
  end

  # It cannot be said to be as it was left, so it is not replaced.
  defp not_known(%{"why" => "old"}, name),
    do:
      "#{name} needs its update before it can look at it and take the agent back into it. " <>
        "To go there before that, rename that folder there first, or choose another path."

  defp not_known(_stays, name),
    do:
      "#{name} has no list of what was sent, so whether it is as it was cannot be checked, and it is not written over. " <>
        "Rename that folder there first and the agent can go back to that place, or choose another path."

  # What is linked from the folder it left there takes no room.
  defp there_already(going),
    do: Enum.sum(for u <- going, u["over"], is_integer(u["bytes"]), do: u["bytes"])

  defp left_names(going), do: going |> Enum.flat_map(&(&1["left"] || [])) |> Enum.take(5)

  defp said_there(%{"path" => "."}, plan), do: plan["to_path"]
  defp said_there(%{"path" => path}, _plan), do: path

  defp to_move(%{"arrived" => 0} = plan), do: "#{size(plan["bytes"])} to move"

  defp to_move(plan),
    do: "#{size(plan["bytes"])} to move, #{size(plan["arrived"])} of it there from the last try"

  @doc "The first thing that stops a plan, in words."
  def first_problem(plan) do
    Enum.find_value(plan["checks"] || [], "It cannot be moved as it stands.", fn check ->
      check["ok"] == false && check["text"]
    end)
  end

  defp ok(text), do: %{"ok" => true, "text" => text}
  defp no(text), do: %{"ok" => false, "text" => text}
  defp note(text), do: %{"ok" => nil, "text" => text}

  defp said(%{"path" => "."}, plan), do: plan["from_path"]
  defp said(%{"path" => path}, _plan), do: path

  # Its repository is on the new machine: it joins it, unless its branch
  # cannot be the same branch there.
  defp git_line(%{"git" => "worktree", "join" => %{} = join} = u, plan, to) do
    branch = u["facts"]["branch"]
    repo = Folders.tilde(join["repo"], to.home || "/")

    cond do
      is_binary(join["checked_out"]) ->
        no(
          "Branch #{branch} is checked out on #{to.name} already, in #{Folders.tilde(join["checked_out"], to.home || "/")}, and a branch is checked out in one worktree at a time. Switch that one or #{said(u, plan)} to another branch, then move."
        )

      not join["continues"] ->
        no(
          "Branch #{branch} on #{to.name} (in #{repo}) has commits that #{said(u, plan)} does not have, so it cannot take its place. Bring the two together first, then move."
        )

      true ->
        commits =
          case join["commits"] do
            0 -> "every commit is there already"
            1 -> "the 1 commit that is not there yet comes with it"
            n when is_integer(n) -> "the #{n} commits that are not there yet come with it"
            _ -> "the commits that are not there yet come with it"
          end

        note(
          "#{said(u, plan)} is a worktree of #{u["of"]}. On #{to.name} it joins the same repository, #{repo}: #{commits}."
        )
    end
  end

  defp git_line(%{"git" => "worktree"} = u, plan, to),
    do:
      note(
        "#{said(u, plan)} is a worktree of #{u["of"]}, and that repository was not found on #{to.name}: it arrives as a repository of its own, with the whole history. Its other worktrees that move later join this one."
      )

  defp git_line(%{"git" => "repository"} = u, plan, _to),
    do: note("#{said(u, plan)} is a repository: it travels whole, history and uncommitted work.")

  defp git_line(_unit, _plan, _to), do: nil

  @doc "A size in words: `1.2 GB`."
  def size(bytes) when is_integer(bytes) do
    cond do
      bytes >= 1_000_000_000 -> "#{Float.round(bytes / 1_000_000_000, 1)} GB"
      bytes >= 1_000_000 -> "#{round(bytes / 1_000_000)} MB"
      bytes >= 1_000 -> "#{round(bytes / 1_000)} kB"
      true -> "#{bytes} bytes"
    end
  end

  def size(_unknown), do: "not measured"

  # --- what an agent worked in ---

  @doc """
  The paths an agent wrote to or ran commands in, from its conversation's
  steps (`Loopyard.Transcript` items): what tells which projects under
  its start folder are its own.
  """
  def touched(items, start) do
    items
    |> Enum.flat_map(fn
      %{kind: :tool, name: name, input: %{} = input} -> paths(name, input)
      _ -> []
    end)
    |> Enum.map(&Path.expand(&1, start))
    |> Enum.uniq()
  end

  defp paths(name, %{"file_path" => path})
       when name in ~w(Write Edit MultiEdit NotebookEdit) and is_binary(path),
       do: [path]

  defp paths("Bash", %{"command" => command}) when is_binary(command) do
    named = Regex.scan(~r/(?:\bcd|\s-C)\s+["']?([^\s"';&|)]+)/, command, capture: :all_but_first)

    made =
      if command =~ "worktree add",
        do: Regex.scan(~r/(?<=\s)["']?(\/[^\s"';&|)]+)/, command, capture: :all_but_first),
        else: []

    for [path] <- named ++ made, not String.starts_with?(path, ["-", "$"]), do: path
  end

  defp paths(_name, _input), do: []

  # --- making the move ---

  @doc """
  Carry what `plan` says to its machine, telling `owner` as it goes
  (`{:move_event, id, event}`): `{:progress, map}` while it runs, and at
  the end `{:done, result}` or `{:failed, line}`. Run in a process of its
  own (`start/2`), which ends with `owner`; `{:cancel, id}` sent to it stops
  it, and `stop/2` does so at once.

  While a machine that dropped is waited for, `"paused"` in the progress
  names it, `"until"` says how long it is waited for at most (ms, as
  `Loopyard.now/0`) and `"why"` what happened.
  """
  def start(plan, owner) do
    pid = spawn(fn -> send(owner, {:move_event, plan["id"], ended(plan, owner)}) end)

    # It does not outlive who it works for, and takes nobody with it.
    spawn(fn ->
      {mine, theirs} = {Process.monitor(owner), Process.monitor(pid)}

      receive do
        {:DOWN, ^mine, _, _, _} -> Process.exit(pid, :kill)
        {:DOWN, ^theirs, _, _, _} -> :ok
      end
    end)

    pid
  end

  defp ended(plan, owner) do
    result =
      try do
        run(plan, owner)
      rescue
        error ->
          wrong(plan, :error, error, __STACKTRACE__)
      catch
        {ended, line} when ended in [:failed, :put_back] -> {ended, line}
        kind, why -> wrong(plan, kind, why, __STACKTRACE__)
      end

    case result do
      {:done, _} -> left_none(plan["agent"])
      {:failed, _} -> leave(plan, Process.get(:arrived, 0))
      {:put_back, _} -> put_back(plan)
    end

    with {:put_back, line} <- result, do: {:failed, line}
  end

  defp wrong(plan, kind, why, stacktrace) do
    Logger.error("move #{plan["id"]}: " <> Exception.format(kind, why, stacktrace))
    {:put_back, "Something went wrong here while it was being carried."}
  end

  @doc """
  Stop carrying at once, wherever it has got to, and have everything taken
  away on the new machine. Nothing is waited for: that machine may be away,
  and is asked as soon as it is there (`discard/2`).
  """
  def stop(pid, plan) do
    if is_pid(pid) do
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)

      receive do
        {:DOWN, ^ref, _, _, _} -> :ok
      end
    end

    put_back(plan)
  end

  # What a try before this one left on another machine, or for another
  # move, is of no use to this one.
  defp run(%{"id" => id} = plan, owner) do
    case left(plan["agent"]) do
      nil -> :ok
      %{"move" => move, "arrived" => there} when move == id -> arrived(there)
      %{"move" => move, "to" => to} -> put_back(%{plan | "to" => to, "id" => move})
    end

    {parts, record?} = parts(plan)
    {held, placed} = go(plan, parts, owner, %{until: nil, best: 0, pause: 500}, nil)

    {:done,
     %{
       "folders" =>
         for(
           {n, %{"kind" => "folder", "path" => path}, verdict} <- held,
           do: %{"path" => path, "part" => part_id(plan, n), "sha" => verdict["sha"]}
         ),
       "folder" => plan["to_folder"],
       "left" => Enum.flat_map(held, fn {_n, _from, verdict} -> verdict["left"] || [] end),
       "beside" => placed["beside"] || [],
       "resumed" => record?,
       "bytes" => plan["bytes"],
       "files" => plan["files"]
     }}
  end

  # What is carried: `{[{what to pack, where it goes, bytes}], whether its
  # session's record is among them}`.
  defp parts(plan) do
    session = plan["session"]
    to_start = plan["to_start"]
    units = Map.new(plan["units"], &{&1["path"], &1})

    folders =
      for rel <- plan["going"] do
        from = if rel == ".", do: plan["from_base"], else: Path.join(plan["from_start"], rel)
        to = Map.put(folder(goes_to(plan, rel)), "mode", units[rel]["mode"])
        size = units[rel]["bytes"]

        to = if units[rel]["over"], do: over(to, plan), else: to

        # A worktree whose repository is there: it joins it
        # (`LoopyardRunner.Pack.Git`), and is sent what that one lacks.
        case units[rel] do
          %{"join" => %{"repo" => repo, "have" => have}, "facts" => facts} ->
            there = Map.take(facts, ~w(head branch)) |> Map.put("repo", repo)

            {Map.put(folder(from), "attach", %{"have" => have}), Map.put(to, "attach", there),
             size}

          _ ->
            {folder(from), to, size}
        end
      end

    # Riding with another agent's move, the folder is there already.
    folders = if plan["ride"], do: [], else: folders

    loose =
      if plan["ride"] == nil and not plan["one"] and plan["loose"]["files"] > 0,
        do: [{loose(plan["from_start"]), loose(to_start), plan["loose"]["bytes"]}],
        else: []

    files =
      if plan["attached"]["files"] > 0 do
        unit = %{"kind" => "files", "owner" => plan["agent"]}
        [{unit, unit, plan["attached"]["bytes"]}]
      else
        []
      end

    # The record its coding agent keeps of the session: part of the move
    # like the rest. A move with part missing is not a move.
    record =
      if session && plan["session_size"]["files"] > 0 do
        there = Map.merge(session, %{"cwd" => to_start, "was" => plan["from_start"]})
        [{session, there, plan["session_size"]["bytes"]}]
      else
        []
      end

    {folders ++ loose ++ files ++ record, record != []}
  end

  defp goes_to(plan, "."), do: plan["to_base"]
  defp goes_to(plan, rel), do: Path.join(plan["to_start"], rel)

  # In place of what the agent left there, if it is still what it left.
  defp over(to, plan) do
    path = to["path"]
    left = Sources.of(plan["agent"], plan["to"])

    case Enum.find((left && left["folders"]) || [], &(&1["path"] == path)) do
      %{"part" => part} ->
        # Who else works in it now, not as it was planned.
        Map.merge(to, %{"over" => part, "others" => Sources.others(plan["to"], [path])})

      nil ->
        to
    end
  end

  # Every part written and checked on the new machine, where each waits for
  # the rest; then all of them put in place together, or none: the new
  # machine is told what was seen to arrive, and answers only once every
  # part of that is where it goes. If a machine goes away meanwhile, all of
  # it again, or (`held`) only the last question.
  defp go(plan, parts, owner, tries, held) do
    held = held || everything(plan, parts, owner)
    {held, place(plan, held, owner)}
  catch
    {:lost, line, there, held} ->
      tries = lost(tries, there)
      again(plan, owner, tries, line, now() + tries.pause, held, nil)

      with %{} = last <- Process.get(:progress),
           do: progress(owner, plan["id"], Map.drop(last, ~w(paused until why)))

      go(plan, parts, owner, tries, held)
  end

  defp everything(plan, parts, owner) do
    # What was to be taken away there goes first, or taking it away would
    # take this one's too.
    if [plan["to"], plan["id"]] in owed() and not pay(plan["to"], plan["id"]),
      do: throw({:lost, "#{plan["to_name"]} is still putting back what was sent before.", 0, nil})

    total = length(parts)

    {held, _there} =
      for {{from, to, bytes}, n} <- Enum.with_index(parts, 1), reduce: {[], 0} do
        {held, there} ->
          # What the parts before this one were: how far all of it is.
          before =
            for {_, _, v} <- held, reduce: %{"bytes" => 0, "files" => 0} do
              b -> %{"bytes" => b["bytes"] + v["bytes"], "files" => b["files"] + v["files"]}
            end

          about = %{
            "unit" => n,
            "units" => total,
            "of" => bytes,
            "all" => Map.merge(before, %{"of" => plan["bytes"], "of_files" => plan["files"]})
          }

          case carry(plan, from, to, bytes, owner, about) do
            # It was there when the move was planned, and nothing of it came.
            {:ok, %{"files" => 0}} when is_map_key(from, "kind") and bytes > 0 ->
              throw(
                {:failed,
                 "#{String.capitalize(part(from))} was on #{plan["from_name"]} when this was planned and is not there now."}
              )

            {:ok, verdict} ->
              there = there + verdict["bytes"] + verdict["files"]
              arrived(there)
              {[{n, from, verdict} | held], there}

            {:lost, line, more} ->
              arrived(there + more)
              throw({:lost, line, there + more, nil})

            {:failed, line, more} ->
              arrived(there + more)
              throw({:failed, line})

            {ended, line} ->
              throw({ended, line})
          end
      end

    Enum.reverse(held)
  end

  defp arrived(there), do: Process.put(:arrived, max(there, Process.get(:arrived, 0)))

  # How long a move waits for a machine that dropped: from the drop, and
  # from the next one again if more had arrived by then. One that drops
  # every time at the same place does not go on for ever.
  @doc "How long a move waits for a machine that dropped, in ms."
  def wait_ms, do: Application.get_env(:loopyard, :move_wait_ms, 600_000)

  defp lost(%{until: until, best: best} = tries, there) when until == nil or there > best,
    do: %{tries | until: now() + wait_ms(), best: max(best, there), pause: 500}

  defp lost(tries, _there), do: %{tries | pause: min(tries.pause * 2, 15_000)}

  # Waits until both machines can take part again.
  defp again(plan, owner, tries, line, next, held, said) do
    away =
      for {id, name} <- [{plan["from"], plan["from_name"]}, {plan["to"], plan["to_name"]}],
          why_not(id) != nil,
          do: name

    # Said again now and then: how long it is still waited for goes on.
    if away != said or now() - Process.get(:paused, 0) > 20_000 do
      Process.put(:paused, now())
      paused(plan, owner, away, line, tries.until)
    end

    cond do
      gone = Enum.find(["from", "to"], &(Machines.get(plan[&1]) == nil)) ->
        throw({:put_back, "#{plan[gone <> "_name"]} was removed from Loopyard."})

      now() > tries.until ->
        line = "#{line} It was waited for #{minutes(wait_ms())}."
        # Whether it was put in place is not known: then nothing may stay.
        throw({if(held, do: :put_back, else: :failed), line})

      away == [] and now() >= next ->
        :ok

      true ->
        receive do
          {:cancel, _id} -> throw({:put_back, "Cancelled."})
        after
          250 -> again(plan, owner, tries, line, next, held, away)
        end
    end
  end

  defp minutes(ms) when ms >= 120_000, do: "#{div(ms, 60_000)} minutes"
  defp minutes(ms), do: "#{div(ms, 1_000)} seconds"

  defp paused(plan, owner, names, line, until) do
    zero = %{"files" => 0, "bytes" => 0}

    last =
      Process.get(:progress) ||
        %{
          "unit" => 1,
          "units" => 1,
          "of" => plan["bytes"],
          "at" => "packing",
          "pack" => zero,
          "send" => %{"bytes" => 0},
          "unpack" => zero,
          "all" => Map.merge(zero, %{"of" => plan["bytes"], "of_files" => plan["files"]})
        }

    progress(
      owner,
      plan["id"],
      last
      |> Map.merge(%{"paused" => names, "why" => line, "until" => Loopyard.now() + until - now()})
      |> Map.drop(["left_ms"])
    )
  end

  defp progress(owner, id, progress) do
    Process.put(:progress, progress)
    send(owner, {:move_event, id, {:progress, progress}})
  end

  defp place(plan, held, owner) do
    units =
      for {n, from, verdict} <- held do
        verdict
        |> Map.take(~w(files bytes sha))
        |> Map.merge(%{"id" => part_id(plan, n), "what" => part(from)})
      end

    at = fn at ->
      with %{} = last <- Process.get(:progress),
           do:
             progress(
               owner,
               plan["id"],
               last |> Map.drop(~w(paused until why left_ms)) |> Map.put("at", at)
             )
    end

    at.("placing")

    # Asked anew each time: an agent may have begun to work there meanwhile.
    paths = for rel <- plan["going"], do: goes_to(plan, rel)
    others = if plan["ride"], do: [], else: Sources.others(plan["to"], paths)
    params = %{"move" => plan["id"], "units" => units, "others" => others}

    case ask(plan["to"], "place", params, 120_000, true) do
      {:ok, %{"ok" => true, "parts" => parts} = answer} when parts == length(units) ->
        # Cancelled while the machine was waited for, just before this.
        receive do
          {:cancel, _id} -> throw({:put_back, "Cancelled."})
        after
          0 -> :ok
        end

        at.("placed")
        answer

      # Something changed what waited there: that is sent again.
      {:ok, %{"ok" => false, "again" => true, "why" => why}} ->
        throw({:lost, why, 0, nil})

      {:ok, %{"ok" => false, "why" => why}} when is_binary(why) ->
        throw({:failed, why})

      # Asked again, it says the same again.
      _ ->
        line = "#{plan["to_name"]} did not say that all of it was put in place, so nothing was."
        throw({:lost, line, 0, held})
    end
  end

  defp part_id(plan, n), do: plan["id"] <> "-" <> Integer.to_string(n)

  defp part(%{"kind" => "folder", "path" => path}), do: path
  defp part(%{"kind" => "loose"}), do: "the files beside the projects"
  defp part(%{"kind" => "files"}), do: "the attached files"
  defp part(%{"kind" => "session"}), do: "the session record"

  defp folder(path), do: %{"kind" => "folder", "path" => path}
  defp loose(path), do: %{"kind" => "loose", "path" => path}

  # --- an archived agent: nothing runs, and it has no server of its own ---

  @doc """
  Move an archived agent as `plan` says, in the calling process, until it
  is over: `:ok`, or `{:error, line}` with everything put back. Nothing is
  started on either machine: its folder, attached files and session
  record are carried, and its record says where it now is. Brought back
  (`Loopyard.Agents.unarchive/1`), it starts there with the next message,
  told that it moved.
  """
  def move_archived(agent, plan, tell \\ fn _progress -> :ok end)

  def move_archived(%Agent{archived: true} = agent, %{"ok" => true} = plan, tell) do
    keep(agent.id, plan, "carrying")

    case Loopyard.Moves.Turns.ask([plan["from"], plan["to"]]) do
      :go ->
        archived_wait(agent, plan, start(plan, self()), tell)

      :wait ->
        tell.(%{"turn" => true})
        until = now() + Loopyard.Moves.Stage.timeout(:machine, :queued)

        case archived_turn(plan, until) do
          :go ->
            archived_wait(agent, plan, start(plan, self()), tell)

          {:over, line} ->
            put_back(plan)
            forget(agent.id)
            {:error, line <> " Everything was put back."}
        end
    end
  end

  # Until its turn comes. Asked for again now and then: whoever gives the
  # turns may have been started again since, and knows of nobody then.
  defp archived_turn(plan, until) do
    left = until - now()

    receive do
      :move_turn -> :go
      :cancel_move -> {:over, "Cancelled."}
    after
      max(min(left, Loopyard.Moves.Turns.again_ms()), 0) ->
        cond do
          left <= 0 -> {:over, Loopyard.Moves.Stage.late(:machine, :queued, plan)}
          Loopyard.Moves.Turns.asked([plan["from"], plan["to"]]) == :go -> :go
          true -> archived_turn(plan, until)
        end
    end
  end

  # `:cancel_move` sent to the process stops it. The carrying says something
  # at least every two minutes (`stall_ms/0`), or has ended.
  defp archived_wait(agent, %{"id" => id} = plan, pid, tell) do
    receive do
      {:move_event, ^id, {:progress, progress}} ->
        tell.(progress)
        archived_wait(agent, plan, pid, tell)

      {:move_event, ^id, {:done, result}} ->
        archived_arrived(agent, plan, result)

      {:move_event, ^id, {:failed, line}} ->
        forget(agent.id)
        {:error, line <> kept_line(agent.id, plan["to_name"])}

      :cancel_move ->
        stop(pid, plan)
        forget(agent.id)
        {:error, "Cancelled. Everything was put back."}
    after
      Loopyard.Moves.Stage.timeout(:machine, :paused) ->
        stop(pid, plan)
        forget(agent.id)
        {:error, "Nothing was heard of the carrying for too long."}
    end
  end

  # From here a restart finishes the move, where before it put it back.
  defp archived_arrived(agent, plan, result) do
    keep(agent.id, Map.put(plan, "result", result), "placed")
    resumed? = result["resumed"] == true and agent.session_id != nil

    Loopyard.Store.put(%{
      agent
      | machine_id: plan["to"],
        folder: result["folder"],
        session_id: if(resumed?, do: agent.session_id),
        resume_at: if(resumed?, do: agent.resume_at),
        arrival_note:
          Loopyard.Inference.Handoff.arrival_prompt(
            :idle,
            plan["from_name"],
            plan["to_name"],
            agent.folder,
            result["folder"],
            [],
            []
          )
    })

    archived_over(agent, plan, result)
  end

  # The same again changes nothing, for a server that stopped in the middle.
  defp archived_over(agent, plan, result) do
    Sources.left(agent, plan, result)
    settle(plan["to"], plan["id"])
    forget(agent.id)
    Loopyard.broadcast("agents", {:agents, :changed})
    :ok
  end

  @doc """
  As the server starts: an archived agent's move that had put everything in
  place is finished (an agent with a server does this for itself), and one
  that was under way is answered, `{agent id, run}`: `run` goes on with it in
  the process that calls it (`move_archived/3`).
  """
  def recover_archived do
    for agent <- Agents.archived(), kept = kept(agent.id), reduce: [] do
      going ->
        case kept do
          {_plan, "placed"} ->
            try do
              :ok = finish_archived(agent.id)
              going
            rescue
              error ->
                Logger.error(
                  "move of #{agent.id}: " <> Exception.format(:error, error, __STACKTRACE__)
                )

                [{agent.id, finishing(agent.id)} | going]
            end

          # It goes on: nothing has to be started again for that.
          {%{"from" => from} = plan, "carrying"} when from == agent.machine_id ->
            [{agent.id, &move_archived(agent, plan, &1)} | going]

          _ ->
            forget(agent.id)
            going
        end
    end
  end

  @doc """
  Finish the move of an archived agent that had put everything in place. It
  can only be finished: its record may say the new machine already, so what
  is there must never be taken away again.
  """
  def finish_archived(id) do
    case {Agents.get(id), kept(id)} do
      {%Agent{archived: true, machine_id: here} = agent,
       {%{"result" => %{} = result} = plan, "placed"}} ->
        cond do
          plan["from"] == here -> archived_arrived(agent, plan, result)
          plan["to"] == here -> archived_over(agent, plan, result)
          # It has moved on since.
          true -> with _ <- forget(id), do: :ok
        end

      # Brought back meanwhile: its own server does it. Or it is done.
      _ ->
        :ok
    end
  end

  @doc "The same in a while, for whoever could not do it just now."
  def finishing(id) do
    fn _tell ->
      Process.sleep(Application.get_env(:loopyard, :move_finish_ms, 30_000))
      finish_archived(id)
    end
  end

  @doc """
  Take away again on `machine` what move `move` put in place there. Owed
  until that machine has done it: asked again each time it attaches
  (`attached/1`) and every minute (`Loopyard.Moves.Sources`), so one that
  was away, or went as it was asked, still ends up as it was.
  """
  def discard(machine, move) do
    owe(fn owed -> Enum.uniq([[machine, move] | owed]) end)
    spawn(fn -> pay(machine, move) end)
    :ok
  end

  @doc "A machine's runner attached: ask it again for what is still owed there."
  def attached(machine) do
    for [^machine, move] <- owed(), do: spawn(fn -> pay(machine, move) end)
    for [^machine, op, move] <- told(), do: spawn(fn -> tell(machine, op, move) end)
    :ok
  end

  @doc "Ask every machine that is here for what is still owed there."
  def owing do
    machines = Enum.map(owed(), &hd/1) ++ Enum.map(told(), &hd/1)

    for machine <- Enum.uniq(machines),
        Machines.attached?(machine) or Machines.get(machine) == nil,
        do: attached(machine)

    :ok
  end

  # One at a time, and not again once it is done: a move made again under
  # the same id would lose what it has there by then. Whether it is paid.
  defp pay(machine, move) do
    :global.trans({{__MODULE__, machine, move}, self()}, fn ->
      # A machine that was removed since has nothing of this server's to ask for.
      paid? =
        [machine, move] not in owed() or Machines.get(machine) == nil or
          match?({:ok, %{"ok" => true}}, ask(machine, "discard", %{"move" => move}, 60_000, true))

      if paid?, do: owe(fn owed -> owed -- [[machine, move]] end)
      paid?
    end)
  end

  defp owed_file, do: Loopyard.path(["moves", "owed.json"])

  @doc false
  def owed, do: read(owed_file(), [])
  defp owe(fun), do: edit(owed_file(), [], fun)

  # What a machine is told once a move is over, owed in the same way:
  # `"settle"` (forget what it placed) and `"source_forget"` (the list of
  # what it sent).
  defp told_file, do: Loopyard.path(["moves", "told.json"])

  @doc false
  def told, do: read(told_file(), [])

  defp owe_word(machine, op, move) do
    edit(told_file(), [], fn told -> Enum.uniq([[machine, op, move] | told]) end)
    spawn(fn -> tell(machine, op, move) end)
    :ok
  end

  defp tell(machine, op, move) do
    :global.trans({{__MODULE__, machine, op, move}, self()}, fn ->
      # Any answer will do: a runner from before the question says no to it.
      if [machine, op, move] in told() and
           (Machines.get(machine) == nil or
              match?({:ok, _}, ask(machine, op, %{"move" => move}, 60_000, true))),
         do: edit(told_file(), [], &(&1 -- [[machine, op, move]]))
    end)
  end

  @doc false
  def read(file, none) do
    with {:ok, text} <- File.read(file),
         {:ok, kept} when is_list(kept) == is_list(none) <- Jason.decode(text),
         do: kept,
         else: (_ -> none)
  end

  @doc false
  def edit(file, none, fun) do
    :global.trans({{__MODULE__, file}, self()}, fn ->
      File.mkdir_p!(Path.dirname(file))
      File.write!(file <> ".part", Jason.encode!(fun.(read(file, none))))
      File.rename!(file <> ".part", file)
    end)
  end

  @doc "The move finished: the machine it went to forgets what it placed."
  def settle(machine, move), do: owe_word(machine, "settle", move)

  @doc "The machine it was sent from forgets the list of what it sent."
  def forget_sent(machine, move), do: owe_word(machine, "source_forget", move)

  # --- what a move that did not get to its end left ---

  defp left_file, do: Loopyard.path(["moves", "left.json"])
  # As long as its machine keeps it (`LoopyardRunner.Pack.sweep/1`), less a bit.
  @left_s 23 * 3_600

  @doc """
  The last move of agent `agent_id` that did not get to its end, if what had
  arrived of it is still kept: `%{"move", "to", "arrived", "at"}`, or nil.
  """
  def left(agent_id) do
    with %{"at" => at} = left <- read(left_file(), %{})[agent_id],
         true <- System.os_time(:second) - at < @left_s,
         do: left,
         else: (_ -> nil)
  end

  @doc "A line for a move that did not get to its end: what is kept of it, if anything is."
  def kept_line(agent_id, to_name) do
    case left(agent_id) do
      %{"arrived" => n} when n > 0 ->
        " What had arrived is kept on #{to_name} for a day, so the same move made again sends only the rest."

      _ ->
        ""
    end
  end

  @doc "Remember what a move left on its machine, for the same move made again."
  def leave(plan, arrived \\ 0)
  # Nothing worth it.
  def leave(plan, 0), do: put_back(plan)

  def leave(plan, arrived) do
    left = %{
      "move" => plan["id"],
      "to" => plan["to"],
      "arrived" => arrived,
      "at" => System.os_time(:second)
    }

    forget_sent(plan["from"], plan["id"])
    # Those whose machine has let go of them by now go too.
    old = System.os_time(:second) - @left_s

    edit(left_file(), %{}, fn lefts ->
      lefts |> Map.filter(fn {_, l} -> l["at"] > old end) |> Map.put(plan["agent"], left)
    end)
  end

  defp left_none(agent_id), do: edit(left_file(), %{}, &Map.delete(&1, agent_id))

  @doc "Nothing of it is to stay on the machine it was going to."
  def put_back(plan) do
    left_none(plan["agent"])
    forget_sent(plan["from"], plan["id"])
    discard(plan["to"], plan["id"])
  end

  # --- a move kept on disk while it runs ---

  defp kept_file(agent_id), do: Loopyard.path(["moves", agent_id <> ".json"])

  @doc """
  Keep `plan` and how far it has got for agent `agent_id`, through a
  restart: `"waiting"` (not begun: it waits for an update), `"carrying"`
  (nothing has changed for the agent's record yet: a
  restart goes on with it, if its `"stopped"` says that the agent had been
  stopped for it), `"cancelled"` (given up while the agent was ending, for
  the line in its `"ended"`: a restart only waits for that, and starts the
  agent again) or `"placed"` (all of it is on the new machine,
  with what arrived as the plan's `"result"`: a restart finishes it), or
  `"starting"` (its record says the new machine, `"back"` is what it said
  before, and it has not started there yet).
  """
  def keep(agent_id, plan, stage) do
    File.mkdir_p!(Path.dirname(kept_file(agent_id)))
    part = kept_file(agent_id) <> ".part"
    File.write!(part, Jason.encode!(%{"plan" => plan, "stage" => stage}))
    File.rename!(part, kept_file(agent_id))
  end

  @doc "The move kept for an agent: `{plan, stage}`, or nil."
  def kept(agent_id) do
    with {:ok, text} <- File.read(kept_file(agent_id)),
         {:ok, %{"plan" => %{} = plan, "stage" => stage}} <- Jason.decode(text) do
      {plan, stage}
    else
      _ -> nil
    end
  end

  def forget(agent_id), do: File.rm(kept_file(agent_id))

  # --- one pack, from one machine to the other ---

  # How long nothing may move before the move gives up.
  defp stall_ms, do: Application.get_env(:loopyard, :move_stall_ms, 120_000)

  @doc false
  # Opens a pack on the old machine and an unpack on the new, and carries
  # the one into the other: `{:ok, verdict}` (what the new machine said once
  # it was whole there), `{:lost, line, arrived}` when a machine went away,
  # `{:failed, line, arrived}` when one of them said it cannot be, or
  # `{:failed | :put_back, line}`.
  def carry(plan, from, to, bytes, owner, about) do
    # A name for this try alone: what the one before still says is not for it.
    id = part_id(plan, about["unit"]) <> "-" <> Loopyard.new_id()
    Loopyard.subscribe("pack:" <> id)
    carried = carry(plan, from, to, bytes, owner, about, id)
    Phoenix.PubSub.unsubscribe(Loopyard.PubSub, "pack:" <> id)
    carried
  end

  defp carry(plan, from, to, bytes, owner, about, id) do
    from_name = plan["from_name"]
    to_name = plan["to_name"]
    # How many commits a joining worktree brings is only known roughly.
    max =
      if is_integer(bytes) and not is_map(from["attach"]),
        do: bytes + div(bytes, 10) + 16_000_000

    # It waits where it is written until every part is there (`place/3`).
    unpack = %{
      "do" => "unpack",
      "unit" => to,
      "move" => plan["id"],
      "part" => part_id(plan, about["unit"]),
      "max" => max
    }

    # What it sends is written down there under the part's name
    # (`LoopyardRunner.Pack.Source`).
    pack = %{"do" => "pack", "unit" => from, "part" => part_id(plan, about["unit"])}

    with {:ok, out} <- open(plan["to"], id, unpack, to_name, to),
         {:ok, inn} <-
           opened(open(plan["from"], id, pack, from_name, from), out) do
      # What the two helpers send is marked as this part's: one of them
      # can still be sending as it is stopped, and a line left over from
      # the part before was once taken for the next part's answer, which
      # then ended before it had been sent.
      tag = make_ref()
      me = {self(), tag}
      # Counted on from the try before: all that was sent of this part.
      sent = Process.get({:part, about["unit"]}, %{})["sent"] || 0
      pipe = spawn_link(fn -> pipe(inn, out, me, sent, now()) end)
      reader = spawn_link(fn -> lines(out, inn, me, "") end)

      state = %{
        id: plan["id"],
        unit: id,
        tag: tag,
        owner: owner,
        about: about,
        pack: %{"files" => 0, "bytes" => 0, "done" => false},
        send: %{"bytes" => sent, "done" => false},
        unpack: %{"files" => 0, "bytes" => 0},
        at: "packing",
        # What has arrived, and when: for how fast it goes. Through all the parts.
        came: Process.get(:came, []),
        moved: now(),
        # Monotonic time is often below zero: "never told" is a time ago, not 0.
        told: now() - 1_000
      }

      result = wait(state, from_name, to_name)
      Process.unlink(pipe)
      Process.unlink(reader)
      Process.exit(pipe, :kill)
      Process.exit(reader, :kill)

      case result do
        {:ok, _} ->
          Tether.Stream.close(out)
          Tether.Stream.close(inn)

        _ ->
          Tether.Stream.reset(out, :stopped)
          Tether.Stream.reset(inn, :stopped)
      end

      result
    end
  end

  defp open(machine, id, params, name, unit) do
    case Loopyard.Ports.stream(
           machine,
           {:service, "pack", id, params},
           30_000,
           Loopyard.Wire.Shapes.move_window_bytes()
         ) do
      {:ok, stream} ->
        {:ok, stream}

      {:error, {:refused, :exists}} ->
        {:failed,
         "#{unit["path"]} appeared on #{name} meanwhile, and nothing is written over it."}

      {:error, {:refused, :outside}} ->
        {:failed, "#{unit["path"]} is outside the folders agents may use on #{name}."}

      {:error, {:refused, :git}} ->
        {:failed, "#{name} could not gather the commits of #{unit["path"]} with git."}

      {:error, {:refused, :missing}} ->
        {:failed, "#{unit["path"]} is not there on #{name} any more."}

      {:error, {:refused, _}} ->
        {:failed, "#{name} would not do it. It may need its update."}

      {:error, _} ->
        {:lost, "The link to #{name} is down.", 0}
    end
  end

  # The new machine is already waiting for a pack that will not come.
  defp opened({:ok, inn}, _out), do: {:ok, inn}

  defp opened(error, out) do
    Tether.Stream.reset(out, :stopped)
    error
  end

  defp now, do: System.monotonic_time(:millisecond)

  # The pack's bytes from the one stream to the other, as they come: a
  # send waits until the new machine has room, so nothing piles up here.
  defp pipe(inn, out, to, sent, told) do
    case Tether.Stream.recv(inn, :infinity) do
      {:ok, bytes} ->
        case Tether.Stream.send(out, bytes, :infinity) do
          :ok ->
            sent = sent + byte_size(bytes)

            if now() - told >= 200 do
              mine(to, {:sent, sent})
              pipe(inn, out, to, sent, now())
            else
              pipe(inn, out, to, sent, told)
            end

          {:error, why} ->
            mine(to, {:sent, sent})
            mine(to, {:pipe, :to, why})
        end

      :eof ->
        Tether.Stream.close(out)
        mine(to, {:sent, sent})
        mine(to, :sent_all)

      {:error, why} ->
        mine(to, {:sent, sent})
        mine(to, {:pipe, :from, why})
    end
  end

  # What the new machine says as it unpacks, a line of JSON each. What it
  # has of the pack already is for the old machine to hear.
  defp lines(out, inn, to, held) do
    case Tether.Stream.recv(out, :infinity) do
      {:ok, bytes} ->
        {whole, held} = split(held <> bytes)

        for line <- whole do
          case Jason.decode(line) do
            {:ok, %{"have" => _}} -> Tether.Stream.send(inn, line <> "\n", :infinity)
            {:ok, %{} = said} -> mine(to, {:said, said})
            _ -> :ok
          end
        end

        lines(out, inn, to, held)

      :eof ->
        with {:ok, %{} = said} <- Jason.decode(held), do: mine(to, {:said, said})
        mine(to, :said_all)

      {:error, why} ->
        mine(to, {:pipe, :to, why})
    end
  end

  defp mine({pid, tag}, message), do: send(pid, {tag, message})

  defp split(text) do
    parts = String.split(text, "\n")
    {Enum.drop(parts, -1), List.last(parts)}
  end

  defp wait(%{tag: tag} = s, from_name, to_name) do
    receive do
      {:cancel, _id} ->
        {:put_back, "Cancelled."}

      {:packed, _machine, unit, %{"progress" => %{} = progress}} when unit == s.unit ->
        wait(tell(%{s | pack: Map.merge(s.pack, progress), moved: now()}), from_name, to_name)

      {^tag, {:sent, bytes}} ->
        send = %{s.send | "bytes" => bytes}
        at = if s.at == "packing" and bytes > 0, do: "sending", else: s.at
        wait(tell(%{s | send: send, at: at, moved: now()}), from_name, to_name)

      {^tag, :sent_all} ->
        s = %{s | send: Map.put(s.send, "done", true), pack: Map.put(s.pack, "done", true)}
        wait(tell(%{s | at: "unpacking", moved: now()}, true), from_name, to_name)

      {^tag, {:said, %{"at" => at} = said}} ->
        unpack = Map.merge(s.unpack, Map.take(said, ["files", "bytes"]))
        # What lay there already did not come now.
        came = if at == "looking", do: [], else: s.came
        # Looking through what lies there already, or writing what comes.
        early? = at == "unpacking" and not s.send["done"]
        at = if at == "looking" or early?, do: s.at, else: at

        wait(
          tell(
            %{s | unpack: unpack, came: came, at: at, moved: now()},
            at in ["checking", "placing"]
          ),
          from_name,
          to_name
        )

      {^tag, {:said, %{"ok" => _} = verdict}} ->
        verdict(s, verdict)

      # The same, said beside the stream (`LoopyardRunner.Pack.accept/3`).
      {:packed, _machine, unit, %{"verdict" => %{"ok" => _} = verdict}} when unit == s.unit ->
        verdict(s, verdict)

      {^tag, :said_all} ->
        receive do
          {:packed, _machine, unit, %{"verdict" => %{"ok" => _} = verdict}} when unit == s.unit ->
            verdict(s, verdict)
        after
          5_000 -> wait_lost(s, "#{to_name} stopped before it said that all of it was there.")
        end

      {^tag, {:pipe, :from, _why}} ->
        wait_lost(s, "The link to #{from_name} ended while it was sending.")

      {^tag, {:pipe, :to, _why}} ->
        wait_lost(s, "The link to #{to_name} ended while it was being sent.")
    after
      1_000 ->
        if now() - s.moved > stall_ms(),
          do: wait_lost(s, "Nothing moved for #{div(stall_ms(), 1000)} seconds."),
          # Told all the same: a rate goes down while nothing comes.
          else: wait(tell(s), from_name, to_name)
    end
  end

  # A machine went away: how much was there by then. What was sent is told
  # by the other of the two helpers, which may hear of it a moment later.
  defp wait_lost(%{tag: tag} = s, line) do
    s =
      receive do
        {^tag, {:sent, bytes}} -> %{s | send: Map.put(s.send, "bytes", bytes)}
      after
        200 -> s
      end

    tell(s, true)
    {:lost, line, there(s)}
  end

  defp there(s), do: s.unpack["bytes"] + s.unpack["files"]

  # Written and checked there, and waiting for the rest.
  defp verdict(s, %{"ok" => true, "held" => true, "sha" => sha} = verdict) when is_binary(sha) do
    unpack = Map.take(verdict, ["files", "bytes"])
    tell(%{s | at: "checking", unpack: Map.merge(s.unpack, unpack)}, true)
    {:ok, verdict}
  end

  defp verdict(s, %{"cut" => _, "why" => why}), do: wait_lost(s, why)
  # The machine has cleared all of it away.
  defp verdict(_s, %{"cleared" => true, "why" => why}), do: {:put_back, why}
  defp verdict(s, %{"ok" => false, "why" => why}), do: {:failed, why, there(s)}
  defp verdict(_s, _verdict), do: {:failed, "It was not kept there to be put in place."}

  # How long the rest takes at the rate it comes in, once that is known.
  defp left_ms(all, rate) do
    if rate > 0 and all["of"] > all["bytes"], do: div((all["of"] - all["bytes"]) * 1000, rate)
  end

  defp tell(s, now? \\ false) do
    if now? or now() - s.told >= 250 do
      # Every time, and also when nothing came: that is when it goes down.
      s = %{s | came: Rate.at(s.came, now(), all(s)["bytes"])}
      Process.put(:came, s.came)
      # Kept, for what is said if a machine goes away (`paused/3`).
      progress(s.owner, s.id, progress(s))
      %{s | told: now()}
    else
      s
    end
  end

  defp progress(s) do
    whole = whole(s)
    all = all(s)
    rate = if all["bytes"] < all["of"], do: Rate.per_second(s.came), else: 0

    Map.merge(s.about, %{
      "at" => s.at,
      "pack" => s.pack,
      "send" => s.send,
      "unpack" => s.unpack,
      "all" => all,
      "whole" => whole,
      "rate" => rate,
      "left_ms" => left_ms(all, rate)
    })
  end

  # How much of the whole move has arrived.
  defp all(s) do
    all = s.about["all"] || %{"bytes" => 0, "files" => 0, "of" => 0, "of_files" => 0}

    %{
      all
      | "bytes" => min(all["bytes"] + s.unpack["bytes"], all["of"]),
        "files" => min(all["files"] + s.unpack["files"], all["of_files"])
    }
  end

  # What was read and sent of every part so far, this one too: the figures
  # a page shows. Kept by part, so that one begun again after a link
  # dropped is not counted twice, nor from the start. What the old machine
  # says of its reading comes behind what it sends, seconds later on a slow
  # link: what is there was read.
  defp whole(s) do
    n = s.about["unit"]
    was = Process.get({:part, n}, %{"read" => 0, "files" => 0, "sent" => 0})

    Process.put({:part, n}, %{
      "read" => Enum.max([was["read"], s.pack["bytes"], s.unpack["bytes"]]),
      "files" => Enum.max([was["files"], s.pack["files"], s.unpack["files"]]),
      "sent" => s.send["bytes"]
    })

    for n <- 1..s.about["units"], part = Process.get({:part, n}), reduce: %{} do
      sum -> Map.merge(sum, part, fn _what, a, b -> a + b end)
    end
  end
end
