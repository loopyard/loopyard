defmodule Loopyard.WireWatch do
  @moduledoc """
  The wire: each machine's two links to this server (the machine link its
  runner keeps, the kernel link its kernel keeps), how they are carried,
  what crosses them and how they are doing, now and over the last half
  hour, for the machine page's Wire section (`LoopyardWeb.MachineWireLive`).
  Kept in memory only, as `Loopyard.Vitals` is: a restart starts the
  history again, and a removed machine is forgotten (`forget/1`).

  Where each fact comes from, and what it costs:

    * **Up and down**, exactly: a runner welcomed on the machine link
      (`Loopyard.RunnerLink`) or a kernel checked in on the kernel link
      (`Loopyard.Kernels`) says so here (`up/4`), and this process monitors
      that connection's process, so its end is a down at once. A
      connection taking another's place (from the relay to direct) is a
      move, not a drop.
    * **Every ten seconds, this side's figures**: `Tether.info/1` on each
      connection, read from what the connection's process holds already:
      the far end's address and the TLS session's version and cipher,
      bytes each way, when the other side was last heard, casts not yet
      acknowledged against the window, the send queue, and Tether's own
      heartbeat ping (every 15 s, each side, whether anyone looks or not):
      its round trip, when one was last answered and how many wait for an
      answer. Nothing is sent for it.
    * **Every stream open on the machine link**, of any kind, from
      `Tether.streams/1` at the same moment: what it was opened with, its
      bytes each way, and how long a send on it has waited for credit.
    * **Messages handled here**, and **streams by kind** (open, and the
      bytes of those that ended), from Tether's telemetry
      (`LoopyardRunner.WireMeter`).
    * **The machine's side**: its runner adds a small `"link"` map to the
      vitals report it sends every ten seconds anyway (its round trip and
      pings, bytes, messages it handled, its streams and their waits, and
      the kernel link's last heartbeat figures), a few hundred bytes.

  Read with `get/2` and `machine/1`. Said on the "wire" topic as
  `{:wire, machine_id}` after each sample.
  """
  use GenServer
  use Loopyard.StateVersion, version: 1, keys: [:monitors]

  alias Loopyard.WireWatch.Link
  alias LoopyardRunner.WireMeter

  @topic "wire"
  @table :loopyard_wire_watch
  @every_ms 10_000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  def subscribe, do: Loopyard.subscribe(@topic)

  @doc """
  A connection of machine `id`'s `which` link (`:machine` or `:kernel`)
  was welcomed on `pid`, `via` `:local`, `:direct` or `:relayed`.
  """
  def up(id, which, pid, via) when which in [:machine, :kernel] and is_pid(pid),
    do: GenServer.cast(__MODULE__, {:up, id, which, pid, via, Loopyard.now()})

  @doc """
  A kernel's entry changed (`Keel.Mothership.Book`'s `on_change:`): its
  link is up when it says it is connected on a process.
  """
  def kernel(id, %{connected: true, pid: pid} = kernel) when is_pid(pid),
    do: up(id, :kernel, pid, kernel[:assigns][:via] || kernel[:via])

  def kernel(_id, _kernel), do: :ok

  @doc "What machine `id`'s runner said of its side of its links (its vitals report's `\"link\"`)."
  def remote(id, report) when is_map(report),
    do: GenServer.cast(__MODULE__, {:remote, id, report, Loopyard.now()})

  def remote(_id, _report), do: :ok

  @doc "Forget a removed machine's links and their history."
  def forget(id), do: GenServer.cast(__MODULE__, {:forget, id})

  @doc false
  # For tests: sample every link now, and wait until it is done.
  def sample, do: GenServer.call(__MODULE__, :sample)

  @doc "One link of a machine (`Loopyard.WireWatch.Link`), or nil when it has not been up since this server started."
  def get(id, which) do
    case :ets.lookup(@table, {id, which}) do
      [{_, link}] -> link
      [] -> nil
    end
  rescue
    ArgumentError -> nil
  end

  @doc "A machine's links: `%{machine: link | nil, kernel: link | nil}`."
  def machine(id), do: %{machine: get(id, :machine), kernel: get(id, :kernel)}

  @doc """
  The one line said of a machine's links, worst first: `{tone, words}`,
  the tone nil when nothing is wrong. `local?` for the machine this server
  runs on, which has no kernel link.
  """
  def health(%{machine: m, kernel: k}, local?, now \\ Loopyard.now()) do
    cond do
      m == nil ->
        {nil, "Not linked since Loopyard started"}

      m.state == :down ->
        {:bad, "The machine link is down. Last heard #{ago(m.heard_at, now)}"}

      m.state == :degraded ->
        {:warn, m.why}

      k != nil and k.state == :down and not local? ->
        {:warn, "The kernel link is down. Last heard #{ago(k.heard_at, now)}"}

      k != nil and k.state == :degraded ->
        {:warn, "Kernel link: " <> lower_first(k.why)}

      true ->
        {nil, "Healthy"}
    end
  end

  @doc """
  A word for the machine's row in the list of machines while a link is
  not well, or nil: nothing when it is healthy, and nothing while it is
  offline (the row says that already).
  """
  def word(id) do
    case machine(id) do
      %{machine: %{state: :degraded}} -> "link unsteady"
      %{machine: %{state: :up}, kernel: %{state: :degraded}} -> "link unsteady"
      _ -> nil
    end
  end

  defp ago(nil, _now), do: "a while ago"
  defp ago(at, now), do: Link.seconds(max(now - at, 0)) <> " ago"

  defp lower_first(<<first::utf8, rest::binary>>), do: String.downcase(<<first::utf8>>) <> rest
  defp lower_first(text), do: text

  # --- server ---

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :set, :protected, read_concurrency: true])
    schedule()
    {:ok, %{monitors: %{}}, {:continue, :find}}
  end

  # Connections already up (this process started again): taken as up now.
  @impl true
  def handle_continue(:find, state) do
    now = Loopyard.now()

    runner =
      for {listener, via} <- [
            {Loopyard.RunnerLink.listener(), :local},
            {Loopyard.RunnerLink.network(), :direct},
            {Loopyard.RunnerLink.relayed(), :relayed}
          ],
          listener != nil,
          {id, pid} <- Tether.peers(listener),
          is_binary(id),
          is_pid(pid),
          do: {id, :machine, pid, via}

    kernels =
      for {id, %{connected: true, pid: pid} = k} <- safe(&Loopyard.Kernels.all/0, %{}),
          is_pid(pid),
          do: {id, :kernel, pid, k[:via]}

    state =
      Enum.reduce(runner ++ kernels, state, fn {id, which, pid, via}, st ->
        took_up(st, id, which, pid, via, now)
      end)

    {:noreply, state}
  end

  @impl true
  def handle_cast({:up, id, which, pid, via, now}, state),
    do: {:noreply, took_up(state, id, which, pid, via, now)}

  def handle_cast({:remote, id, report, now}, state) do
    for {which, key} <- [machine: "machine", kernel: "kernel"], link = get(id, which) do
      part =
        case which do
          :machine -> Map.put(report[key] || %{}, "streams", report["streams"] || [])
          :kernel -> report[key]
        end

      if part, do: put(id, which, Link.remote(link, part, now))
    end

    {:noreply, state}
  end

  def handle_cast({:forget, id}, state) do
    {gone, monitors} =
      Enum.split_with(state.monitors, fn {_ref, {machine, _which, _pid}} -> machine == id end)

    for {ref, _} <- gone, do: Process.demonitor(ref, [:flush])
    :ets.match_delete(@table, {{id, :_}, :_})
    WireMeter.forget(id)
    Loopyard.broadcast(@topic, {:wire, id})
    {:noreply, %{state | monitors: Map.new(monitors)}}
  end

  @impl true
  def handle_call(:sample, _from, state) do
    take_samples()
    {:reply, :ok, state}
  end

  @impl true
  def handle_info(:tick, state) do
    schedule()
    take_samples()
    {:noreply, state}
  end

  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    case Map.pop(state.monitors, ref) do
      {{id, which, ^pid}, monitors} ->
        with %{} = link <- get(id, which),
             do: put(id, which, Link.down(link, pid, Loopyard.now()))

        Loopyard.broadcast(@topic, {:wire, id})
        {:noreply, %{state | monitors: monitors}}

      {_, _} ->
        {:noreply, state}
    end
  end

  def handle_info(_other, state), do: {:noreply, state}

  defp took_up(state, id, which, pid, via, now) do
    before = get(id, which)

    if match?(%{pid: ^pid}, before) and before.state != :down do
      state
    else
      # Machines gone from the store (removed while on their way in) are not kept.
      if Loopyard.Machines.get(id) do
        put(id, which, Link.up(before, which, pid, via, now))
        Loopyard.broadcast(@topic, {:wire, id})

        monitors =
          state.monitors
          |> Enum.reject(fn {ref, {m, w, _}} ->
            m == id and w == which and Process.demonitor(ref, [:flush])
          end)
          |> Map.new()

        %{state | monitors: Map.put(monitors, Process.monitor(pid), {id, which, pid})}
      else
        state
      end
    end
  end

  defp take_samples do
    now = Loopyard.now()

    for {{id, which}, link} <- :ets.tab2list(@table), link.state != :down do
      info =
        case safe(fn -> Tether.info(link.pid) end, {:error, :gone}) do
          {:ok, info} -> info
          _ -> nil
        end

      streams = if which == :machine, do: WireMeter.streams(link.pid), else: []

      messages = WireMeter.messages(:server, protocol(which), id)
      put(id, which, Link.sample(link, info, streams, messages, now))
      id
    end
    |> Enum.uniq()
    |> Enum.each(&Loopyard.broadcast(@topic, {:wire, &1}))
  end

  defp protocol(:machine), do: Loopyard.Wire.Shapes.protocol()
  defp protocol(:kernel), do: LoopyardKernel.protocol()

  defp put(id, which, link), do: :ets.insert(@table, {{id, which}, link})

  defp schedule,
    do:
      Process.send_after(self(), :tick, Application.get_env(:loopyard, :wire_every_ms, @every_ms))

  defp safe(fun, default) do
    fun.()
  rescue
    _ -> default
  catch
    :exit, _ -> default
  end
end
