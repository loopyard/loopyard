defmodule Loopyard.Machine do
  @moduledoc """
  A machine a runner runs on. `token_hash` is the hash of its join token.

  `roots` are the folders its runner said it may start agents in, and `home`
  its home folder, both as the runner last said when it attached; nil when it
  did not say (a runner from before roots were said).
  """
  @derive Jason.Encoder
  defstruct [:id, :name, :token_hash, :created_at, :roots, :home, local: false]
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

  @doc "What the runner attached as `id` said about itself; empty when none is."
  def facts(id), do: (live(id) || %{})[:facts] || %{}

  @doc """
  The folders a machine's runner may start agents in, as absolute paths, or
  nil when that is not known (no runner has said, or one from before roots
  were said attached last). Nil means unknown: do not restrict.

  Kept from the last attach, so it is known while the runner is away. It is
  where agents may START; Claude Code in an allowed folder can still reach
  the rest of the machine, subject to its own permission prompts.
  """
  @spec roots(String.t()) :: [String.t()] | nil
  def roots(machine_id) do
    case get(machine_id) do
      %Machine{roots: roots} when is_list(roots) -> roots
      _ -> nil
    end
  end

  @doc "Whether `folder` (absolute, or `~/...` on that machine) is inside one of `roots`."
  @spec allows?([String.t()] | nil, String.t(), String.t() | nil) :: boolean()
  def allows?(nil, _folder, _home), do: true

  def allows?(roots, folder, home) when is_list(roots) and is_binary(folder) do
    full = Loopyard.Inference.Context.expand(folder, home)

    Path.type(full) == :absolute and
      Enum.any?(roots, &LoopyardRunner.Roots.within?(Path.expand(full), &1))
  end

  @doc "Add a machine. Returns it with its join token, which is not kept and cannot be shown again."
  def create(name) do
    case String.trim(name) do
      "" -> {:error, "Give the machine a name."}
      name -> {:ok, save(Loopyard.new_id(), name, false)}
    end
  end

  @doc """
  A code that works once, for ten minutes, which a runner trades for the
  machine's token (`LoopyardRunner.Join`): what goes in the join line in
  place of a token to paste.
  """
  def join_code(%Machine{} = machine, token) do
    Loopyard.Links.mint("machine", %{machine_id: machine.id, token: token}, 10 * 60_000)
  end

  @doc "The token a join code stands for: `{:ok, token}` once, `:error` after."
  def redeem_join(code) do
    # Looked at before it is spent: a code of another kind (an invitation,
    # a device asking) posted here is left as it was.
    with {:ok, %{"kind" => "machine"}} <- Loopyard.Links.peek(code),
         {:ok, %{"kind" => "machine", "machine_id" => id, "token" => token}} <-
           Loopyard.Links.redeem(code),
         %Machine{} <- get(id) do
      {:ok, token}
    else
      _ -> :error
    end
  end

  @doc """
  Give a machine a new token, for joining it again. The token is not kept
  here, so the old one cannot be shown: this replaces it, and a runner still
  attached with the old one is let go at once and turned away after.
  """
  def rejoin(@local), do: {:error, "This machine is joined by Loopyard itself."}

  def rejoin(id) do
    case get(id) do
      %Machine{} = machine ->
        token = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
        machine = Store.put(%{machine | token_hash: hash(token)})
        # A runner attached with the old token is let go now, not whenever
        # it next connects.
        GenServer.call(__MODULE__, {:drop, id})
        Loopyard.broadcast(@topic, {:machines, :changed})
        {:ok, {machine, token}}

      nil ->
        {:error, "There is no such machine."}
    end
  end

  def remove(@local), do: {:error, "This machine cannot be removed."}

  def remove(id) do
    GenServer.call(__MODULE__, {:drop, id})
    Loopyard.Vitals.forget(id)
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

  @doc """
  The local machine's join token, as its runner reads it from
  `local_token_file/0`. A file that is gone or too short to be one (a home
  restored without it, a write cut short) is replaced by a new token, so
  the local runner can always be let in.
  """
  def local_token do
    machine = local()

    # Trimmed as the runner reads it (`--token-file`), so a file someone
    # ended with a newline is the same token on both sides.
    with {:ok, raw} <- File.read(local_token_file()),
         token = String.trim(raw),
         true <- byte_size(token) >= 32 do
      token
    else
      _ ->
        token = 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
        Store.put(%{machine | token_hash: hash(token)})
        Loopyard.write_private!(local_token_file(), token)
        token
    end
  end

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

  def vitals(id, report) do
    # The history of what it takes is kept apart (`Loopyard.Vitals`).
    Loopyard.Vitals.record(id, report)
    GenServer.cast(__MODULE__, {:vitals, id, report})
  end

  @doc """
  What changed about a machine since its runner said hello, as learned here
  (an agent installed on it): merged into its facts until it says hello again.
  """
  def learned(id, fun) when is_function(fun, 1),
    do: GenServer.cast(__MODULE__, {:learned, id, fun})

  @doc "A runner for `id` spoke vocabulary version `wire`, not ours, and was refused."
  def turned_away(id, wire), do: GenServer.cast(__MODULE__, {:turned_away, id, wire})

  @doc "The process holding the link to a machine's runner, or nil when none is attached."
  def runner(id) do
    case live(id) do
      %{pid: pid} -> pid
      nil -> nil
    end
  end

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
    facts = Loopyard.LocalRunner.with_bridge(id, facts, Loopyard.CLI.exe())
    # A second runner for the same machine replaces the first.
    with %{pid: old} when old != pid <- live(id), do: send(old, :close)
    :ets.insert(@live, {id, %{pid: pid, ref: Process.monitor(pid), facts: facts, vitals: nil}})
    remember(id, facts)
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

  def handle_cast({:learned, id, fun}, state) do
    with %{facts: facts} = attached <- live(id) do
      :ets.insert(@live, {id, %{attached | facts: fun.(facts)}})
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

  # What the runner said that matters while it is away: its folders and home.
  # A runner that does not say its roots leaves them unknown (nil), even if an
  # earlier one said them, since it does not hold to them.
  defp remember(id, facts) do
    roots =
      case facts["roots"] do
        [_ | _] = roots -> if Enum.all?(roots, &absolute?/1), do: roots
        _ -> nil
      end

    home = if is_binary(facts["home"]) and facts["home"] != "", do: facts["home"]

    with %Machine{roots: was, home: had} = machine when was != roots or had != home <- get(id) do
      Store.put(%{machine | roots: roots, home: home})
    end
  end

  defp absolute?(path), do: is_binary(path) and Path.type(path) == :absolute
end
