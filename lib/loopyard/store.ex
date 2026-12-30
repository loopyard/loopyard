defmodule Loopyard.Store do
  @moduledoc """
  The records Loopyard keeps: accounts, machines and agents. One small JSON
  file each, under `Loopyard.home/0`, read into memory at start.

  A database would be more than this needs: one owner, a handful of accounts
  and machines, tens of agents. Files can be read, copied and fixed by hand.

      accounts/<id>.json     machines/<id>.json     agents/<id>/agent.json
      machine_requests/<id>.json  (a machine asking to join, until it is answered and a while after)
  """
  use GenServer
  use Loopyard.StateVersion, version: 1, keys: [], tables: [__MODULE__]

  alias Loopyard.{Account, Agent, Device, Machine, MachineRequest, Person}

  @table __MODULE__
  @kinds %{
    Account => :accounts,
    Machine => :machines,
    MachineRequest => :machine_requests,
    Agent => :agents,
    Person => :people,
    Device => :devices
  }

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Every record of a kind, oldest first."
  def all(module) do
    @table
    |> :ets.match_object({{module, :_}, :_})
    |> Enum.map(&elem(&1, 1))
    |> Enum.sort_by(&{&1.created_at, &1.id})
  end

  def get(module, id) do
    case :ets.lookup(@table, {module, id}) do
      [{_, record}] -> record
      [] -> nil
    end
  end

  @doc """
  Every record of a kind as it stands on disk, without the server: for a
  command that runs beside a server that is already going
  (`loopyard open` or `loopyard server link`).
  """
  def on_disk(module) when is_map_key(@kinds, module),
    do: module |> load() |> Enum.sort_by(&{&1.created_at, &1.id})

  @doc "Save a record (create or replace)."
  def put(%module{id: id} = record) when is_map_key(@kinds, module) and is_binary(id),
    do: kept(GenServer.call(__MODULE__, {:put, record}))

  @doc """
  Change a record that is still there: `fun` is given it as it stands now
  and returns what to keep. Returns the new record, or nil when it has gone
  in the meantime, so something read a moment ago cannot bring back what
  was removed since.
  """
  def update(module, id, fun) when is_map_key(@kinds, module) and is_function(fun, 1),
    do: kept(GenServer.call(__MODULE__, {:update, module, id, fun}))

  # What could not be kept (the disk is full) is the caller's to know of,
  # and only the caller's: everything else stands on this process.
  defp kept({:raised, error, stacktrace}), do: reraise(error, stacktrace)
  defp kept(record), do: record

  @doc "Forget a record. Its file is removed; anything else in its folder stays."
  def delete(module, id), do: GenServer.call(__MODULE__, {:delete, module, id})

  @doc "Where a record's file lives."
  def file(Agent, id), do: Loopyard.path(["agents", id, "agent.json"])
  def file(module, id), do: Loopyard.path([Atom.to_string(@kinds[module]), id <> ".json"])

  # --- server ---

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :set, :protected, read_concurrency: true])

    for module <- Map.keys(@kinds),
        record <- load(module),
        do: :ets.insert(@table, {{module, record.id}, record})

    {:ok, nil}
  end

  @impl true
  def handle_call({:put, record}, _from, state),
    do: {:reply, attempt(fn -> keep(record) end), state}

  def handle_call({:update, module, id, fun}, _from, state) do
    case :ets.lookup(@table, {module, id}) do
      [{_, record}] -> {:reply, attempt(fn -> keep(fun.(record)) end), state}
      [] -> {:reply, nil, state}
    end
  end

  def handle_call({:delete, module, id}, _from, state) do
    File.rm(file(module, id))
    :ets.delete(@table, {module, id})
    {:reply, :ok, state}
  end

  defp attempt(fun) do
    fun.()
  rescue
    error -> {:raised, error, __STACKTRACE__}
  end

  defp keep(%module{id: id} = record) do
    Loopyard.write_private!(
      file(module, id),
      Jason.encode_to_iodata!(Map.from_struct(record), pretty: true)
    )

    :ets.insert(@table, {{module, id}, record})
    record
  end

  defp load(Agent) do
    for dir <- list(Loopyard.path("agents")),
        record <- read(Agent, Path.join(dir, "agent.json")),
        do: record
  end

  defp load(module) do
    for path <- list(Loopyard.path(Atom.to_string(@kinds[module]))),
        Path.extname(path) == ".json",
        record <- read(module, path),
        do: record
  end

  defp list(dir) do
    case File.ls(dir) do
      {:ok, names} -> Enum.map(names, &Path.join(dir, &1))
      _ -> []
    end
  end

  # A file that cannot be read is skipped, not fatal: one bad record must not
  # keep the whole thing from starting.
  defp read(module, path) do
    with {:ok, json} <- File.read(path),
         {:ok, %{"id" => id} = map} when is_binary(id) <- Jason.decode(json) do
      fields = module.__struct__() |> Map.keys() |> Map.new(&{Atom.to_string(&1), &1})
      [struct(module, for({key, value} <- map, field = fields[key], do: {field, value}))]
    else
      _ -> []
    end
  end
end
