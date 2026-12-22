defmodule LoopyardRunner.Awake do
  @moduledoc """
  Keeps this machine awake while its runner runs, so it does not sleep
  when nobody is at it, drop off the network and leave its agents out of
  reach. The `"awake"` ability (`LoopyardRunner.Abilities`), composed per
  system like the others (`LoopyardRunner.Systems`, `{:hold, way}`):

    * macOS: `/usr/bin/caffeinate -i -s -w <the runner's pid>`
      (`LoopyardRunner.Awake.Caffeinate`): idle sleep held off, system
      sleep held off on mains power; the display may still sleep. No
      privileges needed.
    * Linux: `systemd-inhibit` holding off idle and sleep around a
      `tail --pid` of the runner (`LoopyardRunner.Awake.SystemdInhibit`),
      where systemd is; otherwise unsupported. Not run on Linux yet.
    * Windows: unsupported.

  One child at most, held by this process while the runner runs, and
  started again (after a pause that grows while it keeps ending) if it
  ends. Each way watches the runner's own OS process too (`-w`,
  `--pid`), so nothing is left behind if the VM dies however it dies.
  A runner started again in the same VM (a bundle switch) ends the one
  before it first (`terminate/2`, and a last look at the one it noted
  in case that did not run).

  On by default. An owner turns it off on the machine's page, and the
  server says so (`{:set_awake, on}`): off ends the child at once, on
  starts it. The last word is kept (a file in the runner's folder), so a
  runner started again while it cannot reach the server keeps to it.
  `--no-awake` on this machine refuses it whatever the server says.
  """
  use GenServer
  require Logger

  @doc "Whether this system can do it here now."
  @callback available?() :: boolean()

  @doc "The program and arguments that hold it while OS process `watch` lives."
  @callback command(watch :: String.t()) :: {Path.t(), [String.t()]}

  # The pause before starting a child that ended, doubling up to the most
  # while it keeps ending; back to the least once one held a while.
  @least_ms 1_000
  @most_ms 60_000

  @doc """
  Options, for tests: `:name`, `:way` (else this system's), `:watch` (the
  OS pid to watch, else this VM's), `:on` (else the kept word),
  `:remember` (keep the server's word on disk, default true),
  `:least_ms`.
  """
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  The server's switch: `true` holds the machine awake, `false` lets go
  at once. Nothing when no runner runs here (used as a library).
  """
  def set(on, server \\ __MODULE__) when is_boolean(on) do
    if GenServer.whereis(server), do: GenServer.call(server, {:set, on}), else: :ok
  end

  @doc "The OS pid of the child holding it now, or nil."
  def holding(server \\ __MODULE__) do
    if GenServer.whereis(server), do: GenServer.call(server, :holding)
  end

  @doc "Let go now, before the program stops (`LoopyardRunner.Program.gone/2`)."
  def let_go(server \\ __MODULE__) do
    if GenServer.whereis(server), do: GenServer.call(server, :let_go), else: :ok
  end

  @doc "This system's way, or nil."
  def way do
    case LoopyardRunner.Systems.current().abilities()["awake"] do
      {:hold, way} -> way
      _ -> nil
    end
  end

  defp off_file, do: Path.join(LoopyardRunner.state_dir(), "awake-off")

  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    name = Keyword.get(opts, :name, __MODULE__)
    remember = Keyword.get(opts, :remember, true)

    state = %{
      key: {__MODULE__, name},
      way: Keyword.get(opts, :way) || way(),
      watch: Keyword.get(opts, :watch) || System.pid(),
      refused: "awake" in LoopyardRunner.Abilities.refused(),
      on: Keyword.get_lazy(opts, :on, fn -> not (remember and File.exists?(off_file())) end),
      remember: remember,
      least: Keyword.get(opts, :least_ms, @least_ms),
      port: nil,
      os_pid: nil,
      since: nil,
      pause: nil,
      timer: nil
    }

    end_noted(state.key)
    {:ok, hold(%{state | pause: state.least})}
  end

  @impl true
  def handle_call({:set, on}, _from, state) do
    if state.remember, do: keep(on)
    state = %{state | on: on}
    {:reply, :ok, if(on, do: hold(%{state | pause: state.least}), else: release(state))}
  end

  def handle_call(:holding, _from, state), do: {:reply, state.os_pid, state}
  def handle_call(:let_go, _from, state), do: {:reply, :ok, release(%{state | on: false})}

  @impl true
  def handle_info({port, {:exit_status, status}}, %{port: port} = state) do
    :persistent_term.erase(state.key)
    held = System.monotonic_time(:millisecond) - state.since
    pause = if held > @most_ms, do: state.least, else: state.pause

    Logger.warning(
      "runner: what keeps this machine awake ended (status #{status}); starting it again"
    )

    timer = Process.send_after(self(), :again, pause)

    {:noreply, %{state | port: nil, os_pid: nil, timer: timer, pause: min(pause * 2, @most_ms)}}
  end

  def handle_info(:again, state), do: {:noreply, hold(%{state | timer: nil})}
  def handle_info({_port, {:data, _}}, state), do: {:noreply, state}
  def handle_info({:EXIT, _port, _reason}, state), do: {:noreply, state}
  def handle_info(_other, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state), do: release(state)

  defp wanted?(state),
    do: state.on and not state.refused and state.way != nil and state.way.available?()

  # Start the child, if it is wanted and none runs or waits to.
  defp hold(%{port: nil, timer: nil} = state) do
    if wanted?(state) do
      {exe, args} = state.way.command(to_string(state.watch))

      try do
        port = Port.open({:spawn_executable, exe}, [:binary, :exit_status, args: args])
        {:os_pid, os_pid} = Port.info(port, :os_pid)
        :persistent_term.put(state.key, {os_pid, exe})
        %{state | port: port, os_pid: os_pid, since: System.monotonic_time(:millisecond)}
      rescue
        error ->
          Logger.warning("runner: could not keep this machine awake: #{Exception.message(error)}")
          state
      end
    else
      state
    end
  end

  defp hold(state), do: state

  # End the child now, and wait to hear it ended.
  defp release(state) do
    if state.timer, do: Process.cancel_timer(state.timer)

    if state.port do
      port = state.port

      receive do
        {^port, {:exit_status, _}} -> :ok
      after
        0 ->
          kill(state.os_pid)

          receive do
            {^port, {:exit_status, _}} -> :ok
          after
            2_000 -> Port.close(port)
          end
      end

      :persistent_term.erase(state.key)
    end

    %{state | port: nil, os_pid: nil, timer: nil}
  end

  defp kill(os_pid),
    do: System.cmd("/bin/kill", ["-TERM", to_string(os_pid)], stderr_to_stdout: true)

  # A child an earlier holder in this VM noted and did not end (killed
  # before its `terminate/2`): ended, if that pid is still the program it
  # started.
  defp end_noted(key) do
    case :persistent_term.get(key, nil) do
      {os_pid, exe} ->
        :persistent_term.erase(key)

        case System.cmd("/bin/ps", ["-o", "args=", "-p", to_string(os_pid)],
               stderr_to_stdout: true
             ) do
          {args, 0} -> if String.starts_with?(String.trim(args), exe), do: kill(os_pid)
          _ -> :ok
        end

      nil ->
        :ok
    end
  rescue
    _ -> :ok
  end

  defp keep(true), do: File.rm(off_file())

  defp keep(false) do
    File.mkdir_p(Path.dirname(off_file()))
    File.write(off_file(), "")
  end

  defmodule Caffeinate do
    @moduledoc """
    macOS: `caffeinate`, which comes with it. `-i` holds off idle sleep,
    `-s` system sleep on mains power, and `-w` ends it with the runner.
    The display may still sleep.
    """
    @behaviour LoopyardRunner.Awake
    @exe "/usr/bin/caffeinate"

    @impl true
    def available?, do: File.exists?(@exe)

    @impl true
    def command(watch), do: {@exe, ["-i", "-s", "-w", watch]}
  end

  defmodule SystemdInhibit do
    @moduledoc """
    Linux with systemd: an inhibitor lock on idle and sleep, held by
    `systemd-inhibit` while `tail --pid` waits for the runner to end.
    Shaped from the manual pages; not run on Linux yet.
    """
    @behaviour LoopyardRunner.Awake

    @impl true
    def available?,
      do:
        System.find_executable("systemd-inhibit") != nil and System.find_executable("tail") != nil

    @impl true
    def command(watch) do
      {System.find_executable("systemd-inhibit"),
       [
         "--what=idle:sleep",
         "--who=Loopyard",
         "--why=Agents run on this machine",
         "--mode=block",
         System.find_executable("tail"),
         "--pid=" <> watch,
         "-f",
         "/dev/null"
       ]}
    end
  end
end
