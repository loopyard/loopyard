defmodule Loopyard.Agent do
  @moduledoc """
  One conversation with Claude Code. Its identity is Loopyard's own `id`;
  Claude's session id is something it carries, and changes if a session ever
  has to be rebuilt.

  `incarnation` counts the processes that have been started for it: the
  process a runner holds is named `<id>.<incarnation>`.
  """
  @derive Jason.Encoder
  defstruct [
    :id,
    :name,
    :group,
    :folder,
    :machine_id,
    :account_id,
    :model,
    # How hard Claude thinks: low, medium, high, xhigh or max; nil is its default.
    :effort,
    :session_id,
    # Set by a rewind: the Claude message the next start resumes up to, in
    # a fork of `session_id` (the session itself is left as it was).
    # Cleared once the forked session has started.
    :resume_at,
    # Set by a rewind: what Claude is told with the next message (what was
    # taken back, and the files changed after it). Cleared once said.
    :rewind_note,
    :created_at,
    # When it last did something (`Loopyard.Agents.Log.activity?/1`), kept
    # so an agent at rest keeps its place in a list ordered by it.
    :active_at,
    incarnation: 0,
    archived: false,
    # Routine changes its Claude proposes (`Loopyard.Actions`) are made
    # without asking. What is not routine always asks.
    auto_approve: false,
    # Its commands and edits run without asking the person, on whatever
    # machine it is (`Loopyard.AgentSettings.decide/4`), unless turned off:
    # then the machine's own settings file and the shared rules decide.
    never_ask: true,
    # Its conversation shows every step written out, not each run of steps
    # as one line. This agent's own: another's is as it was left.
    every_step: false,
    # Links that let someone follow this agent without being signed in:
    # `%{"id" => id, "hash" => sha256 of the token, "at" => ms}`. The token
    # itself is shown once and never kept.
    watch: [],
    # Set when it arrives on another machine with nothing running: what its
    # coding agent is told with the next message (where it is now, and
    # that tools and paths may differ). Cleared once said.
    arrival_note: nil,
    # Held still while its machine is brought up to date
    # (`Loopyard.Agents.Pause.dump/1`), until it is picked up: nil otherwise.
    paused: nil,
    # The id of the person who last said something to it: who hears that it
    # needs someone (`Loopyard.Alerts.Policy.audience/1`).
    spoke: nil
  ]
end

defmodule Loopyard.Agents do
  @moduledoc """
  Agents: making them, finding them, and talking to the server that runs each
  one (`Loopyard.Agents.Server`).

  An agent has a folder, a machine, an account and a model. A group is a label
  the owner makes up; nothing here reads it.
  """

  alias Loopyard.{Accounts, Agent, Machines, Store}
  alias Loopyard.Agents.Server

  @registry Loopyard.Agents.Registry

  def subscribe, do: Loopyard.subscribe("agents")
  def subscribe(id), do: Loopyard.subscribe("agent:" <> id)

  def list, do: Agent |> Store.all() |> Enum.reject(& &1.archived)

  @doc "The archived agents: no page shows them, and they have no process and no server."
  def archived, do: Agent |> Store.all() |> Enum.filter(& &1.archived)

  @doc """
  Bring an archived agent back among the agents: its conversation is as it
  was, and it starts with the next message, on the machine it is on now.
  """
  def unarchive(id) do
    case get(id) do
      %Agent{archived: true} = agent ->
        # Its record is about to say another machine.
        if Loopyard.Moves.kept(id) do
          {:error, "It is being moved to another machine. Bring it back when that is over."}
        else
          Store.put(%{agent | archived: false})
          Loopyard.broadcast("agents", {:agents, :changed})
          :ok
        end

      %Agent{} ->
        :ok

      nil ->
        {:error, "No such agent."}
    end
  end

  def get(id), do: Store.get(Agent, id)

  @doc """
  The agent's folder as its machine has it, in full: a folder is kept the way
  it was chosen (`~/code/shop`), which says nothing of where that machine's
  home is. As kept, when the machine has not said its home.
  """
  def full_folder(%Agent{folder: folder, machine_id: machine_id}) do
    case Machines.get(machine_id) do
      %{home: home} when is_binary(home) -> Loopyard.Inference.Context.expand(folder, home)
      _ -> folder
    end
  end

  @doc "The group labels in use, in alphabetical order."
  def groups,
    do:
      list()
      |> Enum.map(& &1.group)
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.uniq()
      |> Enum.sort()

  @doc "Make an agent. Nothing runs until it is sent its first message."
  def create(attrs) do
    name = clean(attrs["name"])
    folder = clean(attrs["folder"])

    cond do
      folder == nil ->
        {:error, "Choose the folder to work in."}

      Machines.get(attrs["machine_id"] || "") == nil ->
        {:error, "Choose a machine."}

      Accounts.get(attrs["account_id"] || "") == nil ->
        {:error, "Choose an account."}

      not allowed?(attrs["machine_id"], folder) ->
        {:error, outside(attrs["machine_id"], folder)}

      Loopyard.Moves.Sources.going?(
        attrs["machine_id"],
        full_folder(%Agent{folder: folder, machine_id: attrs["machine_id"]})
      ) ->
        {:error, "#{folder} is being removed: its agent moved to another machine."}

      true ->
        agent = %Agent{
          id: Loopyard.new_id(),
          name: name || Path.basename(folder),
          group: clean(attrs["group"]),
          folder: folder,
          machine_id: attrs["machine_id"],
          account_id: attrs["account_id"],
          model: clean(attrs["model"]),
          never_ask: attrs["never_ask"] != false,
          created_at: Loopyard.now()
        }

        Store.put(agent)
        Loopyard.broadcast("agents", {:agents, :changed})
        {:ok, agent}
    end
  end

  # The machine's runner says which folders it may start agents in; when it
  # has not said, nothing is refused here. The runner checks again with real
  # paths, so this is the early, readable refusal, not the only one.
  defp allowed?(machine_id, folder) do
    machine = Machines.get(machine_id)
    Machines.allows?(Machines.roots(machine_id), folder, machine.home)
  end

  defp outside(machine_id, folder) do
    machine = Machines.get(machine_id)
    home = machine.home || System.user_home() || "/"

    listed =
      machine_id |> Machines.roots() |> Enum.map_join(", ", &Loopyard.Folders.tilde(&1, home))

    "#{folder} is outside the folders agents may use on #{machine.name}: #{listed}."
  end

  defp clean(value) when is_binary(value),
    do: if(String.trim(value) == "", do: nil, else: String.trim(value))

  defp clean(_), do: nil

  @doc "Change an agent's name or group."
  def update(id, attrs),
    do: call(id, {:update, %{name: clean(attrs["name"]), group: clean(attrs["group"])}})

  @doc """
  Answer a proposal of its Claude's (`Loopyard.Actions`): approved or
  declined, `by` the id of the person who answered.
  """
  def decide(id, ref, approved?, by \\ nil, generation \\ nil) when is_boolean(approved?),
    do: call(id, {:decide, ref, approved?, by, generation})

  @doc "Whether routine proposals of its Claude's are made without asking."
  def set_auto_approve(id, on?) when is_boolean(on?), do: call(id, {:auto_approve, on?})

  @doc """
  Whether its commands and edits run without asking. Said here and not to
  the coding agent, so it holds at once for one already working: what waits
  for an answer now is allowed too.
  """
  def set_never_ask(id, on?) when is_boolean(on?), do: call(id, {:never_ask, on?})

  @doc "Whether its conversation shows every step, or each run of steps as one line."
  def set_every_step(id, on?) when is_boolean(on?), do: call(id, {:every_step, on?})

  @doc """
  Make a link that lets someone follow this agent: read what it says and
  does, never write to it. Answers `{:ok, token}`; the token is not kept, so
  this is the only time it can be shown.
  """
  def watch_link(id), do: call(id, :watch_link)

  @doc "End one watch link. Whoever has it open is turned away at once."
  def unwatch(id, link_id), do: call(id, {:unwatch, link_id})

  @doc "The agent a watch token is for, or nil. A token that was ended, or never was one, is nil."
  def watched(token) when is_binary(token) do
    if token =~ ~r/\A[A-Za-z0-9_-]{43}\z/ do
      hash = watch_hash(token)
      Enum.find(list(), fn agent -> Enum.any?(agent.watch || [], &(&1["hash"] == hash)) end)
    end
  end

  def watched(_token), do: nil

  @doc false
  def watch_hash(token), do: :sha256 |> :crypto.hash(token) |> Base.encode16(case: :lower)

  @doc "Put an agent away: its process is stopped and it leaves the list. Its record is kept."
  def archive(id), do: call(id, :archive)

  @doc """
  What an agent is doing, without waking it: `phase` (`:idle`, `:starting`,
  `:ready`, `:working`, `:stopping`), whether it is `waiting` on the person,
  whether its machine is `online`, and the account it is `moving` to, if any.
  """
  def status(%Agent{id: id, machine_id: machine_id} = agent) do
    case Registry.lookup(@registry, id) do
      [{_pid, %{} = status}] ->
        status

      _ ->
        %{
          phase: :idle,
          waiting: false,
          online: Machines.attached?(machine_id),
          moving: nil,
          moving_machine: nil,
          at: active_at(agent),
          queued: 0
        }
    end
  end

  # An agent saved before it kept the time it last did something: read once
  # from the end of its record, and kept.
  defp active_at(%Agent{active_at: at}) when is_integer(at), do: at

  defp active_at(%Agent{} = agent) do
    case Loopyard.Agents.Log.last_activity_on_disk(agent.id) do
      at when is_integer(at) ->
        if get(agent.id), do: Store.put(%{agent | active_at: at})
        at

      nil ->
        nil
    end
  end

  @doc """
  How busy the agents are, from 0.0 to 1.0: three or more working is 1.0.
  Nothing is woken to answer.
  """
  def busy do
    working = Enum.count(list(), &(status(&1).phase == :working))
    min(working / 3, 1.0)
  end

  @doc "Everything a screen needs to show an agent."
  def view(id), do: call(id, :view)

  @doc "The conversation window, counted after routing each child's work to its task."
  def conversation(id), do: call(id, :conversation)

  @doc "A single item by its transcript id, even after it leaves the latest page."
  def item(id, item_id), do: call(id, {:item, item_id})

  @doc "The same without the conversation: for a screen that already has it."
  def summary(id), do: call(id, :summary)

  @doc "One sub-agent or background command of an agent, by the id of the call that started it, or nil."
  def task(id, tool), do: call(id, {:task, tool})

  @doc "The agent with every sub-agent it has used, as `runs` (`Loopyard.Inference.SubAgents`)."
  def sub_agents(id), do: call(id, :sub_agents)

  def stop_task(id, tool, generation), do: call(id, {:stop_task, tool, generation})

  @doc """
  Ask the agent's machine for the end of a background command's output.
  The answer comes to whoever follows the agent, as `{:task_output, tool,
  text | nil}`; nothing comes if Claude is not running there.
  """
  def peek(id, tool) do
    with {:ok, pid} <- ensure(id), do: GenServer.cast(pid, {:peek, tool})
    :ok
  end

  @doc """
  What a rewind to before message `n` would take back: `%{yours:, theirs:,
  steps:, commands:, files:, since:, text:}`, or nil.
  """
  def rewind_scope(id, n), do: call(id, {:rewind_scope, n})

  @doc """
  Say something to an agent, `by` the id of the person saying it (kept with
  the message; their name is looked up as it is shown). `images` are what
  `Loopyard.Attachments.fit/3` gives.
  """
  def send_message(id, text, images \\ [], by \\ nil, stamp \\ nil),
    do: call(id, {:send, text, images, by, stamp})

  @doc "Remove a file the person attached from the agent's machine (`Loopyard.Uploads`)."
  def unfile(id, name) when is_binary(name), do: call(id, {:unfile, name})

  @doc "Take back a message that is still waiting to be sent (`n` is its number)."
  def unsend(id, n), do: call(id, {:unsend, n})

  @doc "Hand a waiting message to Claude now, mid-turn."
  def send_now(id, n), do: call(id, {:send_now, n})

  @doc "Go on after an error stopped it."
  def try_again(id), do: call(id, :try_again)

  @doc "Interrupt this turn only while the selected follow-up is still queued."
  def stop_and_send(id, n, since), do: call(id, {:stop_and_send, n, since})

  @doc "Stop the current turn and keep the conversation."
  def interrupt(id), do: call(id, :interrupt)

  @doc "End the agent's process. It starts again, resuming, on the next message."
  def stop(id), do: call(id, :stop)

  @doc "Control only the process the person saw when they pressed the button."
  def control(id, action, proc), do: call(id, {:control, action, proc})

  @doc "Answer a question (`{:answers, map}`) or a permission (`:allow`, `:deny`)."
  def answer(id, request_id, answer), do: call(id, {:answer, request_id, answer})

  @doc """
  Allow what the agent asked, and keep a rule with the shared settings so
  that kind of command never asks again on any machine
  (`Loopyard.AgentSettings.suggest/2`).
  """
  def always_allow(id, request_id), do: call(id, {:always_allow, request_id})

  @doc "Send a hand-off (SendMessage) Claude is asking about to another agent instead."
  def readdress(id, request_id, to) when is_binary(to), do: call(id, {:readdress, request_id, to})

  @doc """
  Continue an agent on another account. `:drain` first asks Claude to note
  where it is (skipped when the account is out of quota or nothing is
  running); `:now` stops it as it is.
  """
  def move(id, account_id, mode \\ :drain) when mode in [:drain, :now] do
    if Accounts.signed_in?(Accounts.get(account_id)) do
      call(id, {:move, account_id, mode})
    else
      {:error,
       "That account has no working sign-in. Sign in again or paste a token on its page first."}
    end
  end

  @doc """
  What continuing an agent on machine `to` would be, and whether it can
  be made (`Loopyard.Moves.plan/3`): nothing is changed. `opts` may hold
  `"path"` and `"chosen"`. Takes as long as measuring its folder does.
  """
  def move_plan(id, to, opts \\ %{}) do
    case get(id) do
      # Archived: nothing runs and nothing is open; what it worked in is
      # read from its record.
      %Agent{archived: true} = agent ->
        touched = Loopyard.Moves.touched(Server.record_items(id), full_folder(agent))
        Loopyard.Moves.plan(agent, to, Map.merge(%{"touched" => touched, "ports" => []}, opts))

      %Agent{} = agent ->
        case call(id, :move_facts) do
          %{} = facts -> Loopyard.Moves.plan(agent, to, Map.merge(facts, opts))
          _ -> %{"ok" => false, "problem" => "No such agent."}
        end

      nil ->
        %{"ok" => false, "problem" => "No such agent."}
    end
  end

  @doc """
  Continue an agent on another machine, as `plan` says (`move_plan/3`).
  One that is working is first asked to come to a stopping place and note
  where it is (`:drain`; `:now` stops it as it is); one that is not is
  moved at once. `:ok` once it is under way: `view/1` says how far it has
  got (`move`).
  """
  def move_machine(id, plan, mode \\ :drain) when is_map(plan) and mode in [:drain, :now] do
    case get(id) do
      # It has no server to carry it: `Loopyard.Moves.move_archived/2`
      # does, for the queue of moves (`Loopyard.Moves.Queue`).
      %Agent{archived: true} ->
        {:error, "It is archived. Archived agents are moved from the Move agents page."}

      _ ->
        call(id, {:move_machine, plan, mode})
    end
  end

  @doc false
  # A move that waited for its machine's update (`Loopyard.Agents.Server`):
  # worked out again as things are now, the same choices, and begun. Said
  # in the conversation if it can no longer be made.
  def move_waited(id, plan, mode) do
    # Its runner was started again by the update, or this server was: both
    # machines are most likely on their way.
    here(plan, 120)

    opts =
      %{"path" => plan["to_path"], "chosen" => plan["going"], "ride" => plan["ride"]}
      |> Map.reject(fn {_key, value} -> is_nil(value) end)

    again = move_plan(id, plan["to"], opts)

    result =
      if again["ok"] == true,
        do: move_machine(id, Map.put(again, "waited", plan["id"]), mode),
        else: {:error, again["problem"] || Loopyard.Moves.first_problem(again)}

    with {:error, line} <- result do
      call(id, {:move_not_begun, plan["id"], line})
    end
  end

  defp here(_plan, 0), do: :ok

  defp here(plan, tries) do
    if Enum.any?(["from", "to"], &(Loopyard.Moves.why_not(plan[&1]) != nil)) do
      Process.sleep(1_000)
      here(plan, tries - 1)
    end
  end

  @doc "Stop waiting for an agent that is finishing up before a move: stop it as it is."
  def move_hurry(id), do: call(id, :move_hurry)

  @doc "Cancel a move, until its agent has started on the new machine: everything is put back."
  def move_cancel(id), do: call(id, :move_cancel)

  @doc "Put away what the page shows of a move that is over."
  def move_seen(id), do: call(id, :move_seen)

  @doc """
  Take back the person's message `n` and everything after it: they leave the
  conversation on screen and Claude's context, and the agent carries on from
  just before it (a fork of its session, cut there). What the removed turns
  did (files, commands) is not undone. Not while a turn is running.
  """
  def rewind(id, n) when is_integer(n), do: call(id, {:rewind, n})

  @doc """
  Hold an agent still for an update of its machine (`Loopyard.Agents.Pause`):
  `{:ok, word}` (`:draining`, `:held`), `:busy` (`:quiet`, and a turn is
  running) or `{:error, why}`. `why` is what it stops for, as its
  conversation says it: "an update of Claude Code to 2.1.355".
  """
  def pause(id, mode \\ :hand, why \\ nil) when mode in [:hand, :quiet],
    do: call(id, {:pause, mode, why})

  @doc """
  Stop now: an agent whose turn is being let finish before an update is
  interrupted and asked for its note at once (`Loopyard.Agents.Pause.hurry/2`).
  """
  def hurry(id), do: call(id, :pause_hurry)

  @doc "Let an agent held for an update carry on."
  def pick_up(id), do: call(id, :pick_up)

  @doc "Stop waiting for a limit to reset: the agent will not go on by itself."
  def dont_wait(id), do: call(id, :dont_wait)

  def set_model(id, model), do: call(id, {:model, clean(model)})

  @doc false
  def receive_message(message, stamp) do
    # Archived or gone: refused, said as such, never "unconfirmed" (which
    # invites the sender to try again).
    case get(message.target.id) do
      %{archived: false} -> call(message.target.id, {:receive_message, message, stamp}, 1)
      _ -> {:error, :changed}
    end
  end

  def command_page(id, token, query, page), do: call(id, {:commands, token, query, page})

  def commands(id, token, query) do
    case command_page(id, token, query, 0) do
      %{matches: matches} -> matches
      _ -> []
    end
  end

  def send_command(id, token, text, by, stamp), do: call(id, {:command, token, text, by, stamp})

  def change_control(id, token, key, value), do: call(id, {:session_option, token, key, value})

  def reconnect_tools(id, token), do: call(id, {:reconnect_tools, token})

  def change_setting(id, token, key, value) when key in [:model, :effort],
    do: call(id, {:setting, token, {key, clean(value)}})

  @doc "Choose an effort offered by this session. A blank choice restores the default."
  def set_effort(id, effort), do: call(id, {:effort, clean(effort)})

  defp call(id, message, tries \\ 3) do
    case ensure(id) do
      {:ok, pid} -> GenServer.call(pid, message, 15_000)
      :error -> {:error, "No such agent."}
    end
  catch
    # Its server ended just now and has not been replaced yet. Nothing was
    # delivered, so asking again is safe.
    :exit, {:noproc, _} when tries > 1 ->
      Process.sleep(25)
      call(id, message, tries - 1)

    :exit, _ ->
      {:error, "The agent is not responding."}
  end

  defp ensure(id) do
    case DynamicSupervisor.start_child(Loopyard.Agents.Supervisor, {Server, id}) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      _ -> :error
    end
  end

  # --- from the runners ---

  @doc "A runner said something about a process. Its name says whose it is."
  def from_runner(machine_id, message) do
    if Loopyard.Installs.proc?(elem(message, 1)),
      do: Loopyard.Installs.from_runner(machine_id, message),
      else: for_agent(machine_id, message)
  end

  @doc """
  What `account`'s sign-in is changed (`Loopyard.SignIns`): its agents say
  so, and one it had stopped goes on. `only` tells one agent.
  """
  def sign_in_changed(account, only \\ nil) do
    for %Agent{account_id: ^account, id: id} <- list(),
        only in [nil, id],
        {:ok, pid} <- [ensure(id)],
        do: GenServer.cast(pid, :sign_in_changed)

    :ok
  end

  # Vitals must never create an agent or start a process.
  def tools_status(machine, proc, connected) do
    with {:ok, id, _} <- parse(proc),
         [{pid, _}] <- Registry.lookup(Loopyard.Agents.Registry, id) do
      GenServer.cast(pid, {:tools_status, machine, proc, connected})
    end
  end

  defp for_agent(machine_id, message) do
    proc = elem(message, 1)
    # A process's ports end with it, whoever it belonged to.
    if elem(message, 0) == :exited, do: Loopyard.Ports.proc_ended(machine_id, proc)

    with {:ok, agent_id, _incarnation} <- parse(proc),
         %Agent{machine_id: ^machine_id, archived: false} <- get(agent_id) do
      # One that is not up for now (`Server`) is still answered for: its
      # machine keeps what it said, and is asked for it when it is back.
      with {:ok, pid} <- ensure(agent_id), do: GenServer.cast(pid, {:runner, message})
      :ok
    else
      _ -> disown(machine_id, message)
    end
  end

  @doc "Start an agent's server again, after it was left alone for a while."
  def wake(id), do: ensure(id)

  # A process nobody here answers for is ended, and its exit acknowledged so
  # the runner can let go of it.
  defp disown(machine_id, {:output, proc, _seq, _line}),
    do: Machines.send_to(machine_id, {:stop, proc})

  defp disown(machine_id, {:started, proc, _os_pid}),
    do: Machines.send_to(machine_id, {:stop, proc})

  defp disown(machine_id, {:exited, proc, seq, _status, _tail}),
    do: Machines.send_to(machine_id, {:ack, proc, seq})

  defp disown(_machine_id, _message), do: :ok

  @doc "A machine's runner attached and is running `procs` (`{proc, seq, os_pid}`)."
  def machine_attached(machine_id, procs) do
    # An install's lines are acknowledged as they come: whatever is still
    # held was not seen.
    for {proc, _seq, _os_pid} <- procs,
        Loopyard.Installs.proc?(proc),
        do: Machines.send_to(machine_id, {:resume, proc, 0})

    for {proc, _seq, _os_pid} <- procs, not Loopyard.Installs.proc?(proc) do
      case parse(proc) do
        {:ok, agent_id, incarnation} ->
          case get(agent_id) do
            %Agent{machine_id: ^machine_id, archived: false, incarnation: ^incarnation} -> :ok
            _ -> Machines.send_to(machine_id, {:stop, proc})
          end

        :error ->
          Machines.send_to(machine_id, {:stop, proc})
      end
    end

    # Before any agent there starts again.
    Loopyard.SignIns.attached(machine_id)

    for %Agent{machine_id: ^machine_id, id: id} <- list(),
        {:ok, pid} <- [ensure(id)],
        do: GenServer.cast(pid, :attached)

    # What a move that did not finish left to take away there.
    Loopyard.Moves.attached(machine_id)
    # And what could not be said of folders left behind while it was away, or
    # before its update.
    Loopyard.Moves.Sources.look_again(machine: machine_id)
    :ok
  end

  @doc """
  An install of a coding agent's CLI (`spec`, `"claude"` or
  `"claude@2.1.300"`) did not finish on a machine: an agent there waiting
  for it says so (`line`, the install's last words).
  """
  def install_failed(machine_id, spec, line) do
    kind = spec |> String.split("@", parts: 2) |> hd()

    for %Agent{machine_id: ^machine_id, id: id} <- list(),
        [{pid, _}] <- [Registry.lookup(@registry, id)],
        do: GenServer.cast(pid, {:install_failed, kind, line})

    :ok
  end

  def machine_detached(machine_id) do
    for %Agent{machine_id: ^machine_id, id: id} <- list(),
        [{pid, _}] <- [Registry.lookup(@registry, id)],
        do: GenServer.cast(pid, :detached)

    :ok
  end

  @doc "The name of the process for an agent's current incarnation."
  def proc_id(%Agent{id: id, incarnation: incarnation}), do: "#{id}.#{incarnation}"

  defp parse(proc) do
    with [agent_id, incarnation] <- String.split(proc, "."),
         {incarnation, ""} <- Integer.parse(incarnation) do
      {:ok, agent_id, incarnation}
    else
      _ -> :error
    end
  end
end
