defmodule Loopyard.Machine do
  @moduledoc "A machine a runner runs on. `token_hash` is the hash of its join token."
  @derive Jason.Encoder
  defstruct [:id, :name, :token_hash, :created_at, local: false]
end

defmodule Loopyard.Machines do
  @moduledoc """
  The machines Loopyard knows and which of them have a runner attached now.

  A machine is whatever a runner runs on; this Mac is one like any other. Each
  has a join token, made here and shown once. A runner presents it when it
  dials in; only its hash is kept.
  """
  use GenServer

  alias Loopyard.{Machine, Store}

  @topic "machines"
  @local "local"

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  def subscribe, do: Loopyard.subscribe(@topic)

  def get(id), do: Store.get(Machine, id)

  @doc "Every machine with what is known about it right now."
  def list do
    for machine <- Store.all(Machine) do
      attached = live(machine.id)

      %{
        machine: machine,
        attached: attached != nil,
        # A runner that came with another version's vocabulary and was refused.
        outdated: attached == nil and live({:turned_away, machine.id}) != nil,
        facts: attached[:facts] || %{},
        vitals: attached[:vitals]
      }
    end
  end

  def attached?(id), do: live(id) != nil

  @doc "Add a machine. Returns it with its join token, which is not kept and cannot be shown again."
  def create(name) do
    case String.trim(name) do
      "" -> {:error, "Give the machine a name."}
      name -> {:ok, save(Loopyard.new_id(), name, false)}
    end
  end

  def remove(@local), do: {:error, "This machine cannot be removed."}

  def remove(id) do
    GenServer.call(__MODULE__, {:drop, id})
    Store.delete(Machine, id)
    Loopyard.broadcast(@topic, {:machines, :changed})
    :ok
  end

  @doc """
  The machine Loopyard itself runs on. Made on first use; its join token is
  kept in an owner-only file so the local runner can be started with it.
  """
  def local do
    case get(@local) do
      %Machine{} = machine ->
        machine

      nil ->
        {:ok, host} = :inet.gethostname()
        {machine, token} = save(@local, to_string(host), true)
        Loopyard.write_private!(local_token_file(), token)
        machine
    end
  end

  def local_token_file, do: Loopyard.path(["machines", "local.token"])

  defp save(id, name, local) do
    token = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

    machine = %Machine{
      id: id,
      name: name,
      token_hash: hash(token),
      created_at: Loopyard.now(),
      local: local
    }

    Store.put(machine)
    Loopyard.broadcast(@topic, {:machines, :changed})
    {machine, token}
  end

  @doc "Which machine a join token belongs to."
  def authenticate(token) when is_binary(token) and token != "" do
    hashed = hash(token)

    case Enum.find(Store.all(Machine), &Plug.Crypto.secure_compare(&1.token_hash, hashed)) do
      %Machine{} = machine -> {:ok, machine}
      nil -> :error
    end
  end

  def authenticate(_), do: :error

  defp hash(token), do: :sha256 |> :crypto.hash(token) |> Base.encode16(case: :lower)

  # --- the live side ---
  #
  # Which runners are attached is kept in a table anyone can read, so sending
  # to a machine never has to wait on this process (an agent may be sending
  # while this process is busy telling agents a machine attached).

  @live :loopyard_machines_live

  defp live(id) do
    case :ets.lookup(@live, id) do
      [{^id, attached}] -> attached
      [] -> nil
    end
  end

  @doc "A runner for `id` is attached through `pid` and said this about itself."
  def attach(id, pid, facts, procs),
    do: GenServer.call(__MODULE__, {:attach, id, pid, facts, procs})

  def vitals(id, report), do: GenServer.cast(__MODULE__, {:vitals, id, report})

  @doc "A runner for `id` spoke vocabulary version `wire`, not ours, and was refused."
  def turned_away(id, wire), do: GenServer.cast(__MODULE__, {:turned_away, id, wire})

  @doc "Send a term to a machine's runner. `:offline` when none is attached."
  def send_to(id, term) do
    case live(id) do
      %{pid: pid} ->
        send(pid, {:send, term})
        :ok

      nil ->
        :offline
    end
  end

  @impl true
  def init(nil) do
    :ets.new(@live, [:named_table, :set, :protected, read_concurrency: true])
    {:ok, nil}
  end

  @impl true
  def handle_call({:attach, id, pid, facts, procs}, _from, state) do
    # A second runner for the same machine replaces the first.
    with %{pid: old} when old != pid <- live(id), do: send(old, :close)
    :ets.insert(@live, {id, %{pid: pid, ref: Process.monitor(pid), facts: facts, vitals: nil}})
    :ets.delete(@live, {:turned_away, id})
    Loopyard.broadcast(@topic, {:machines, :changed})
    Loopyard.Agents.machine_attached(id, procs)
    {:reply, :ok, state}
  end

  def handle_call({:drop, id}, _from, state) do
    with %{pid: pid} <- live(id), do: send(pid, :close)
    :ets.delete(@live, id)
    :ets.delete(@live, {:turned_away, id})
    {:reply, :ok, state}
  end

  @impl true
  def handle_cast({:turned_away, id, wire}, state) do
    if live({:turned_away, id}) != wire do
      :ets.insert(@live, {{:turned_away, id}, wire})
      Loopyard.broadcast(@topic, {:machines, :changed})
    end

    {:noreply, state}
  end

  def handle_cast({:vitals, id, report}, state) do
    with %{} = attached <- live(id) do
      :ets.insert(@live, {id, %{attached | vitals: report}})
      Loopyard.broadcast(@topic, {:machines, :vitals})
    end

    {:noreply, state}
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    case :ets.match_object(@live, {:_, %{ref: ref}}) do
      [{id, _}] ->
        :ets.delete(@live, id)
        Loopyard.broadcast(@topic, {:machines, :changed})
        Loopyard.Agents.machine_detached(id)

      _ ->
        :ok
    end

    {:noreply, state}
  end
end
