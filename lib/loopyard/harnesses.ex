defmodule Loopyard.Harnesses do
  @moduledoc """
  The mothership's side of keeping every machine on the same harness
  versions (`Loopyard.AgentVersions.fleet/1`).

    * **Looking for releases.** Once a day, and when an owner presses
      Check for updates (`check/0`), the server asks each piece's maker for
      its newest release, as the machines' own installers would
      (`release/0` of each `LoopyardRunner.Tools.Installer`: Anthropic's
      release server, the npm registry, nodejs.org), and keeps the answer
      (`Loopyard.AgentVersions.released/2`). The server fetches nothing
      but those few bytes; each machine fetches the build itself, checked
      against its checksum as before.
    * **Telling machines.** When a version for every machine changes, each
      attached machine is told (`tell/1`), and a machine is told as it
      attaches (`attached/1`). A runner that follows (its tools report says
      "follows") gets `{:harness, versions}` and fetches exactly those
      itself. One from before is asked to start `install-agent
      NAME@VERSION` (`Loopyard.Installs`) for each piece it has but lacks
      that version of; its agents start on the named version all the same
      (`Loopyard.Agents.Server`).

  A machine that lacks the version, or could not fetch it, is said on the
  Machines page (`standing/2`).
  """
  use GenServer
  use Loopyard.StateVersion, version: 1, keys: [:every, :checking]
  require Logger

  alias Loopyard.{AgentVersions, Installs, Machines}

  @topic "harnesses"
  @day_s 24 * 60 * 60

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  def subscribe, do: Loopyard.subscribe(@topic)

  @doc "Look for every piece's newest release now (Check for updates)."
  def check, do: GenServer.cast(__MODULE__, :check)

  @doc "Whether a look for releases is going on now."
  def checking?, do: GenServer.call(__MODULE__, :checking?)

  @doc "Machine `id` attached: tell it the versions every machine runs."
  def attached(id), do: GenServer.cast(__MODULE__, {:tell, id})

  @doc """
  The version every machine runs, by what its runner calls it: program
  (`claude`, `codex-acp`) or `node`, to version. Only what is known.
  """
  def versions do
    pieces =
      for kind <- AgentVersions.kinds(),
          %{program: program} <- [Installs.tool(kind)],
          do: {program, AgentVersions.fleet(kind)}

    for {name, v} when is_binary(v) <- [{"node", AgentVersions.fleet("node")} | pieces],
        into: %{},
        do: {name, v}
  end

  @doc """
  How machine `m` (a row of `Loopyard.Machines.list/0`) stands on `kind`
  against the version every machine runs: `:on` (it has it), `{:fetching,
  have}`, `{:failed, reason}`, `:none` (it has no version of this agent, so
  none is fetched for it), `:unknown` (its runner does not say what it
  has), `:offline`, or `nil` when no version is named yet.
  """
  def standing(m, kind) do
    with v when is_binary(v) <- AgentVersions.fleet(kind) do
      facts = m.facts
      have = Installs.versions(facts, kind)
      program = with(%{program: p} <- Installs.tool(kind), do: p, else: (_ -> nil))

      install =
        if m.attached, do: Installs.state(m.machine.id, "#{kind}@#{v}")

      failed = get_in(facts, ["acp", "failed", program || ""]) || %{}

      cond do
        not m.attached -> :offline
        not is_map(facts["acp"]) -> :unknown
        v in have -> :on
        have == [] -> :none
        match?(%{phase: :failed}, install) -> {:failed, last_line(install.lines)}
        failed["version"] == v -> {:failed, failed["reason"]}
        true -> {:fetching, hd(have)}
      end
    end
  end

  @doc """
  Whether the machine whose facts these are says version `v` of `kind`
  runs there (its runner's `"runs"` report, `LoopyardRunner.Tools.runs/0`):
  true, false, `:unsaid` (it says so for this agent, and has not yet for
  this version) or nil when it never says (a runner from before it did, or
  an agent with no version command).
  """
  def runs(facts, kind, v) do
    with %{program: program} <- Installs.tool(kind),
         %{} = versions <- get_in(facts, ["acp", "runs", program]) do
      case versions[v] do
        ran when is_boolean(ran) -> ran
        _ -> :unsaid
      end
    else
      _ -> nil
    end
  end

  defp last_line(lines) do
    lines
    |> Enum.filter(&is_binary/1)
    |> Enum.flat_map(&String.split(&1, "\n"))
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> List.last()
  end

  # --- server ---

  @impl true
  def init(opts) do
    AgentVersions.subscribe()

    every =
      Keyword.get(
        opts,
        :every_ms,
        Application.get_env(:loopyard, :harness_every_ms, :timer.hours(1))
      )

    first = Keyword.get(opts, :first_ms, Application.get_env(:loopyard, :harness_first_ms))
    if every, do: Process.send_after(self(), :tick, first || :timer.minutes(2))
    {:ok, %{every: every, checking: nil}}
  end

  @impl true
  def handle_call(:checking?, _from, state), do: {:reply, state.checking != nil, state}

  @impl true
  def handle_cast(:check, state), do: {:noreply, start_check(state)}

  def handle_cast({:tell, id}, state) do
    tell(id)
    {:noreply, state}
  end

  @impl true
  # Hourly: a look when the last was a day ago or more, so a server that
  # slept through the hour catches up soon after.
  def handle_info(:tick, state) do
    Process.send_after(self(), :tick, state.every)
    {:noreply, if(due?(), do: start_check(state), else: state)}
  end

  def handle_info({ref, results}, %{checking: %{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])

    for {piece, result} <- results do
      AgentVersions.released(piece, result)

      with {:error, text} <- result,
           do: Logger.info("harnesses: could not look for #{piece}'s newest release: #{text}")
    end

    Loopyard.broadcast(@topic, {:harnesses, :checked})
    tell_all()
    {:noreply, %{state | checking: nil}}
  end

  def handle_info({:DOWN, ref, :process, _, reason}, %{checking: %{ref: ref}} = state) do
    Logger.warning("harnesses: the look for releases stopped: #{inspect(reason)}")
    Loopyard.broadcast(@topic, {:harnesses, :checked})
    {:noreply, %{state | checking: nil}}
  end

  # The version for every machine changed (a release, a hold, a pin).
  def handle_info({:fleet, _kind}, state) do
    tell_all()
    {:noreply, state}
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp start_check(%{checking: %{}} = state), do: state

  defp start_check(state) do
    look = Application.get_env(:loopyard, :harness_releases, &releases/0)
    task = Task.Supervisor.async_nolink(Loopyard.Harnesses.Tasks, look)
    Loopyard.broadcast(@topic, {:harnesses, :checking})
    %{state | checking: task}
  end

  defp due? do
    Enum.any?(AgentVersions.pieces(), fn piece ->
      case AgentVersions.info(piece).checked do
        at when is_integer(at) -> System.os_time(:second) - at >= @day_s
        _ -> true
      end
    end)
  end

  @doc false
  # Each piece's newest release, as its maker says it: `[{piece, result}]`.
  def releases do
    kinds =
      for kind <- AgentVersions.kinds(),
          %{installer: installer} <- [Installs.tool(kind)],
          do: {kind, release(installer)}

    [{"node", LoopyardRunner.Tools.Codex.node_release()} | kinds]
  end

  defp release(installer) do
    Code.ensure_loaded(installer)

    cond do
      function_exported?(installer, :release, 0) -> installer.release()
      function_exported?(installer, :latest, 0) -> installer.latest()
      true -> {:error, "#{installer.title()} says no newest release."}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp tell_all do
    for %{attached: true, machine: %{id: id}} <- Machines.list(), do: tell(id)
    :ok
  end

  # A runner that follows is told the versions; one from before has each
  # piece it has but lacks fetched for it.
  defp tell(id) do
    facts = Machines.facts(id)
    versions = versions()

    cond do
      versions == %{} ->
        :ok

      match?(%{"acp" => %{"follows" => true}}, facts) ->
        Machines.send_to(id, {:harness, versions})

      Installs.spec(facts, "claude") != nil ->
        for kind <- AgentVersions.kinds(),
            v = AgentVersions.fleet(kind),
            is_binary(v),
            have = Installs.versions(facts, kind),
            have != [] and v not in have,
            do: Installs.start(id, "#{kind}@#{v}")

        :ok

      true ->
        :ok
    end
  end
end
