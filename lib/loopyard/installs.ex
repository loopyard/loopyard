defmodule Loopyard.Installs do
  @moduledoc """
  Installing or updating a coding agent (Claude Code, Codex) on a machine,
  from its page. Which agents can be installed, and with what, comes from
  each harness's registration: its `install` names the runner's tool
  (`LoopyardRunner.Tools`), whose installer does the work. An agent started
  on a machine without its coding agent is installed there by the runner
  itself (`LoopyardRunner.Proc`); this is the same, asked for by a person.

  The machine's runner is asked to start `loopyard runner install-agent
  NAME` as it starts an agent's process (the program its "acp" fact names),
  so nothing new crosses the wire: the install's output comes back as lines
  of a process, under a name of its own (`install-…`), and ends with its
  exit. `LoopyardRunner.Tools` does the work on the machine; the same is
  `loopyard install NAME` typed there.

  Where each install stands is kept here (`state/2`) and told to whoever
  watches (`subscribe/0`): `%{phase: :running | :done | :failed, lines:}`.
  """
  use GenServer

  alias Loopyard.Machines

  @topic "installs"
  @prefix "install-"
  @keep_lines 12

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  def subscribe, do: Loopyard.subscribe(@topic)

  @doc "Whether a process name is an install's."
  def proc?(proc), do: is_binary(proc) and String.starts_with?(proc, @prefix)

  @doc """
  Install `name` (a provider's kind, `claude` or `codex`, with `@VERSION` for
  one version) on a machine. With no version it is the newest, installed
  beside what is there, so it is also how an agent is updated: running
  agents keep the version they started with.
  """
  def start(machine_id, name) do
    if valid?(name),
      do: GenServer.call(__MODULE__, {:start, machine_id, name}),
      else: {:error, "Loopyard installs " <> Enum.map_join(providers(), " and ", & &1.cli) <> "."}
  end

  alias LoopyardRunner.Tools
  @doc "The providers whose harness registers a tool the runner installs."
  def providers,
    do: Enum.filter(Loopyard.Inference.Providers.all(), &(&1[:install] && Tools.tool(&1.install)))

  @doc "The runner's tool a provider's registration names, or nil."
  def tool(kind) do
    with %{install: name} when is_binary(name) <- Enum.find(providers(), &(&1.kind == kind)),
         do: Tools.tool(name),
         else: (_ -> nil)
  end

  @doc """
  Whether a machine's runner keeps versions that failed to start apart
  itself (its "acp" fact says "bad"): then a version that fails there is
  marked bad on that machine only. A runner from before that is held back
  by the version pin shared by every machine (`Loopyard.AgentVersions`).
  """
  def per_machine?(facts), do: match?(%{"acp" => %{"bad" => %{}}}, facts)

  @doc "The versions of a provider's tool that failed to start on a machine."
  def bad(facts, kind) do
    with %{program: program} <- tool(kind),
         list when is_list(list) <- get_in(facts, ["acp", "bad", program]),
         do: list,
         else: (_ -> [])
  end

  @doc "The versions of a provider's tool a machine keeps, newest first."
  def versions(facts, kind) do
    with %{program: program} <- tool(kind),
         %{} = versions <- get_in(facts, ["acp", "versions", program]) do
      versions |> Map.keys() |> Enum.sort(&(Tools.compare(&1, &2) != :lt))
    else
      _ -> []
    end
  end

  @doc """
  The version of a provider's tool a start that asks for none runs on a
  machine: the newest it keeps that has not failed there, as the runner
  chooses it (`LoopyardRunner.Tools.find/2`). Nil when it keeps none.
  """
  def in_use(facts, kind) do
    bad = bad(facts, kind)
    Enum.find(versions(facts, kind), &(&1 not in bad))
  end

  @doc "When a machine last looked for a provider's newest release (unix seconds), or nil."
  def checked(facts, kind) do
    with %{program: program} <- tool(kind),
         at when is_integer(at) <- get_in(facts, ["acp", "checked", program]),
         do: at,
         else: (_ -> nil)
  end

  def valid?(spec) when is_binary(spec) do
    names = Enum.map(providers(), & &1.kind)

    case String.split(spec, "@", parts: 2) do
      [name] -> name in names
      [name, version] -> name in names and Tools.version?(version) == :ok
    end
  end

  def valid?(_), do: false

  @doc "Where installing `name` on a machine stands, or nil."
  def state(machine_id, name), do: GenServer.call(__MODULE__, {:state, machine_id, name})

  @doc "A runner said something about an install's process."
  def from_runner(machine_id, message),
    do: GenServer.cast(__MODULE__, {:runner, machine_id, message})

  @impl true
  def init(_opts), do: {:ok, %{installs: %{}, procs: %{}}}

  @impl true
  def handle_call({:state, machine_id, name}, _from, state),
    do: {:reply, state.installs[{machine_id, name}], state}

  def handle_call({:start, machine_id, name}, _from, state) do
    key = {machine_id, name}
    facts = Machines.facts(machine_id)

    cond do
      match?(%{phase: :running}, state.installs[key]) ->
        {:reply, :ok, state}

      not Machines.attached?(machine_id) ->
        {:reply, {:error, "That machine is offline."}, state}

      spec = spec(facts, name) ->
        proc = "#{@prefix}#{name}-#{Loopyard.new_id()}"
        Machines.send_to(machine_id, {:start, proc, spec})
        state = put(state, key, %{phase: :running, lines: [], proc: proc})
        {:reply, :ok, %{state | procs: Map.put(state.procs, proc, key)}}

      true ->
        {:reply,
         {:error,
          "This machine's Loopyard is too old to install agents. Run its install line again."},
         state}
    end
  end

  @impl true
  def handle_cast({:runner, machine_id, message}, state) do
    proc = elem(message, 1)

    case state.procs[proc] do
      {^machine_id, _name} = key -> {:noreply, heard(state, key, machine_id, message)}
      _ -> {:noreply, disown(state, machine_id, message)}
    end
  end

  defp heard(state, key, machine_id, {:output, proc, seq, line}) do
    Machines.send_to(machine_id, {:ack, proc, seq})
    install = state.installs[key]
    lines = Enum.take(install.lines ++ [line], -@keep_lines)
    put(state, key, %{install | lines: lines})
  end

  defp heard(state, {machine_id, name} = key, machine_id, {:exited, proc, seq, status, tail}) do
    Machines.send_to(machine_id, {:ack, proc, seq})
    install = state.installs[key]

    install =
      if status == 0 do
        learned(machine_id, name, install.lines)
        # An agent that was waiting for it starts now.
        Loopyard.Agents.machine_attached(machine_id, [])
        %{install | phase: :done}
      else
        lines =
          if tail != "", do: Enum.take(install.lines ++ [tail], -@keep_lines), else: install.lines

        failed(machine_id, name, lines)
        %{install | phase: :failed, lines: lines}
      end

    %{put(state, key, install) | procs: Map.delete(state.procs, proc)}
  end

  defp heard(state, {_, name} = key, machine_id, {:start_failed, proc, reason}) do
    install = state.installs[key]
    failed(machine_id, name, [reason])

    put(%{state | procs: Map.delete(state.procs, proc)}, key, %{
      install
      | phase: :failed,
        lines: [reason]
    })
  end

  defp heard(state, {_, name} = key, machine_id, {:gone, proc}) do
    install = state.installs[key]
    failed(machine_id, name, ["The install stopped."])

    put(%{state | procs: Map.delete(state.procs, proc)}, key, %{
      install
      | phase: :failed,
        lines: install.lines ++ ["The install stopped."]
    })
  end

  defp heard(state, _key, _machine_id, _message), do: state

  # An agent waiting for it hears, in the install's own last words.
  defp failed(machine_id, name, lines) do
    line =
      lines
      |> Enum.filter(&is_binary/1)
      |> Enum.flat_map(&String.split(&1, "\n"))
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))
      |> List.last()

    Loopyard.Agents.install_failed(machine_id, name, line)
  end

  # An install from before this server started: let it finish, and say nothing.
  defp disown(state, machine_id, {:output, proc, seq, _line}) do
    Machines.send_to(machine_id, {:ack, proc, seq})
    state
  end

  defp disown(state, machine_id, {:exited, proc, seq, _status, _tail}) do
    Machines.send_to(machine_id, {:ack, proc, seq})
    state
  end

  defp disown(state, _machine_id, _message), do: state

  # What the machine has now, until its runner next says so itself.
  defp learned(machine_id, spec, lines) do
    kind = hd(String.split(spec, "@", parts: 2))
    adapter = Loopyard.Inference.Providers.fetch(kind)
    tool = tool(kind)
    pattern = ~r/^#{Regex.escape(adapter.cli)} (\d\S*) is installed: (.+)$/
    found = Enum.find_value(lines, &Regex.run(pattern, &1, capture: :all_but_first))

    Machines.learned(machine_id, fn facts ->
      # The version the installer put on the PATH, as `--version` says it;
      # never only its name. (A version fetched by number is not the PATH's.)
      facts =
        case {tool.fact, found} do
          {fact, [version, _path]} when is_binary(fact) and kind == spec ->
            if Regex.match?(~r/\d+\.\d+\.\d+/, facts[fact] || ""),
              do: facts,
              else: Map.put(facts, fact, "#{version} (#{adapter.cli})")

          _ ->
            facts
        end

      # A look for the newest (no version asked for) is the machine's latest
      # check, whatever it found.
      facts =
        case facts["acp"] do
          %{} = acp when kind == spec ->
            checked = Map.put(acp["checked"] || %{}, tool.program, System.os_time(:second))
            Map.put(facts, "acp", Map.put(acp, "checked", checked))

          _ ->
            facts
        end

      case {facts["acp"], found} do
        {%{} = acp, [version, path]} ->
          versions =
            Map.update(
              acp["versions"] || %{},
              tool.program,
              %{version => path},
              &Map.put(&1, version, path)
            )

          Map.put(facts, "acp", Map.put(acp, "versions", versions))

        _ ->
          facts
      end
    end)
  end

  @doc """
  The process that installs `name` on a machine: the program its runner
  starts the ACP bridge with, asked to install instead. Nil for a runner
  that does not say how (one from before Loopyard installed agents).
  """
  def spec(%{"acp" => %{"command" => command, "args" => args} = acp} = facts, name) do
    base = Enum.take_while(args, &(&1 != "acp"))

    # The runner knows the tool by the name the registration gives it.
    [kind | version] = String.split(name, "@", parts: 2)
    runner_name = with(%{kind: tool_kind} <- tool(kind), do: tool_kind, else: (_ -> kind))
    name = Enum.join([runner_name | version], "@")

    %{
      cmd: command,
      args: base ++ ["install-agent", name],
      cwd: facts["home"] || "/",
      env: acp["env"] || %{}
    }
  end

  def spec(_facts, _name), do: nil

  defp put(state, key, install) do
    Loopyard.broadcast(@topic, {:install, key, Map.take(install, [:phase, :lines])})
    %{state | installs: Map.put(state.installs, key, install)}
  end
end
