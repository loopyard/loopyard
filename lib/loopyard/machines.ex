defmodule Loopyard.Machine do
  @moduledoc """
  A machine a runner runs on.

  `key` is the pin (`Loopyard.Pin`) of the machine's own key, which its
  runner proves it holds on the machine link, directly or through the
  relay (`Loopyard.RunnerLink`): set when it joins with a code
  (`Loopyard.Machines.join/3`). This server's own machine has none: its
  runner proves the join token kept in an owner-only file
  (`Loopyard.Machines.local_token/0`) through the socket file.

  `roots` are the folders its runner said it may start agents in, and `home`
  its home folder, both as the runner last said when it attached; nil when it
  did not say (a runner from before roots were said).
  """
  @derive Jason.Encoder
  defstruct [:id, :name, :key, :created_at, :roots, :home, local: false]
end

defmodule Loopyard.Machines do
  @moduledoc """
  The machines Loopyard knows and which of them have a runner attached now.

  A machine is whatever a runner runs on; this Mac is one like any other.

  Another machine joins with a code that works once, for an hour
  (`invite/0`), in the line the Add a machine page gives. Its runner posts
  the code with the machine's name and the certificate of a key it made
  for itself (`join/3`); from then on the machine is that key, and its
  runner proves it holds it each time it links. Besides the code, the line
  carries only what is not secret: the server's addresses and its key's
  pin. The code is spent by the join, and a newer line made for the same
  purpose cancels it first (`invite/2`).

  Removing a machine, or giving its key to another, cuts the link of the
  runner holding it at once (`drop/1`), and its agents are told it went.
  """
  use GenServer

  alias Loopyard.{Machine, Store}

  @topic "machines"
  @local "local"
  # How long a join line works.
  @invite_ms 60 * 60_000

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
        # Why its runner was last turned away at the door while none is
        # attached: `:needs_remote_access` (through the relay, unpaid).
        refused: if(attached == nil, do: live({:refused, machine.id})),
        # How its runner is linked now: `:local` (the socket file on this
        # machine), `:direct` (the machine link) or `:relayed` (the machine
        # link through the relay); nil when none is attached.
        via: attached[:via],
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

  @doc """
  A code another machine joins with: it works once, for an hour. Given a
  machine, the code joins that one again (set up afresh, or moved to new
  hardware): the key it joins with replaces the one it had.

  `replacing` is the code the same page made before, if it did: one made
  for the same purpose (a new machine, or this machine again) and not yet
  used is cancelled, so one line at a time works for it. A code for
  anything else is left alone.
  """
  def invite(id \\ nil, replacing \\ nil)

  def invite(@local, _replacing), do: {:error, "This machine is joined by Loopyard itself."}

  def invite(id, replacing) do
    meant = id && get(id)

    if id != nil and meant == nil do
      {:error, "There is no such machine."}
    else
      with {:ok, ^meant} <- invitation(replacing), do: Loopyard.Links.cancel(replacing)
      attrs = if meant, do: %{machine_id: meant.id}, else: %{}
      Loopyard.Links.mint("machine", attrs, @invite_ms)
    end
  end

  @doc "How long a join line works, in milliseconds."
  def invite_ms, do: @invite_ms

  @doc """
  What a join code is for, without using it: `{:ok, machine | nil}` (nil
  for a new machine), or `:error` when it is unknown, spent or run out.
  """
  def invitation(code) do
    # A code of another kind (an invitation, a device asking) is no join code.
    case Loopyard.Links.peek(code) do
      {:ok, %{"kind" => "machine"} = record} ->
        case record["machine_id"] do
          nil -> {:ok, nil}
          id -> if machine = get(id), do: {:ok, machine}, else: :error
        end

      _ ->
        :error
    end
  end

  @doc """
  A runner joining with a code: the machine's `name` (its host's) and the
  certificate (DER) of its own key. Spends the code. `{:ok, machine}` or
  `{:error, text}`.

  A new machine is made with that name. A machine that joined with this
  key before is the same machine again, whatever the code was made for,
  so running the line twice is harmless. A code made for a machine gives
  it this key, and a runner linked with the old one is let go at once.
  """
  def join(code, name, certificate) do
    with {:ok, pin} <- key_pin(certificate),
         {:ok, name} <- machine_name(name),
         {:ok, meant} <- invitation(code),
         {:ok, %{"kind" => "machine"}} <- Loopyard.Links.redeem(code) do
      machine = GenServer.call(__MODULE__, {:join, meant, name, pin})
      Loopyard.broadcast(@topic, {:machines, {:joined, code, machine.id}})
      {:ok, machine}
    else
      {:error, text} -> {:error, text}
      _ -> {:error, "That join code does not work: it works once, for an hour."}
    end
  end

  defp key_pin(certificate) when is_binary(certificate) and byte_size(certificate) <= 16_384 do
    {:ok, Loopyard.Pin.of_cert(certificate)}
  rescue
    _ -> {:error, "That is not a certificate."}
  end

  defp key_pin(_), do: {:error, "That is not a certificate."}

  defp machine_name(name) when is_binary(name) do
    name = name |> String.trim() |> String.slice(0, 80)

    if name == "" or not String.valid?(name),
      do: {:error, "Give the machine a name."},
      else: {:ok, name}
  end

  defp machine_name(_), do: {:error, "Give the machine a name."}

  @doc "The machine a key's pin belongs to, or nil."
  def by_key(pin) when is_binary(pin) do
    Enum.find(Store.all(Machine), fn
      %Machine{key: key} when is_binary(key) -> Plug.Crypto.secure_compare(key, pin)
      _ -> false
    end)
  end

  def by_key(_), do: nil

  @doc "Call a machine something else."
  def rename(id, name) do
    with {:ok, name} <- machine_name(name),
         %Machine{} = machine <- get(id) || {:error, "There is no such machine."} do
      Store.put(%{machine | name: name})
      Loopyard.broadcast(@topic, {:machines, :changed})
      :ok
    end
  end

  def remove(@local), do: {:error, "This machine cannot be removed."}

  def remove(id) do
    GenServer.call(__MODULE__, {:remove, id})
    Loopyard.Vitals.forget(id)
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

        machine = %Machine{
          id: @local,
          name: to_string(host),
          created_at: Loopyard.now(),
          local: true
        }

        Store.put(machine)
        Loopyard.write_private!(local_token_file(), new_token())
        Loopyard.broadcast(@topic, {:machines, :changed})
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
    local()

    # Trimmed as the runner reads it (`--token-file`), so a file someone
    # ended with a newline is the same token on both sides.
    with {:ok, raw} <- File.read(local_token_file()),
         token = String.trim(raw),
         true <- byte_size(token) >= 32 do
      token
    else
      _ ->
        token = new_token()
        Loopyard.write_private!(local_token_file(), token)
        token
    end
  end

  defp new_token, do: 32 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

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

  @doc """
  A runner for `id` is attached through `pid`, linked `via` `:local`,
  `:direct` or `:relayed`, and said this about itself.
  """
  def attach(id, pid, facts, procs, via) when via in [:local, :direct, :relayed],
    do: GenServer.call(__MODULE__, {:attach, id, pid, facts, procs, via})

  @doc """
  A runner for `id` was turned away at the door for `reason`
  (`:needs_remote_access`): said on the Machines page until one attaches.
  """
  def refused(id, reason), do: GenServer.cast(__MODULE__, {:refused, id, reason})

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

  @doc """
  Let go of every runner linked `via` (`:relayed`): each meets the door
  again as it links back. For when remote access stops covering machines
  (`Loopyard.Remote.Shop`).
  """
  def cut(via) when via in [:local, :direct, :relayed],
    do: GenServer.call(__MODULE__, {:cut, via})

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
    Loopyard.Remote.subscribe()
    {:ok, %{relay: Loopyard.Remote.address()}}
  end

  @impl true
  # A machine removed while its runner was on its way in is let go, not
  # attached.
  def handle_call({:attach, id, pid, facts, procs, via}, _from, state) do
    if get(id),
      do: attach_now(id, pid, facts, procs, via, state),
      else: send(pid, :close)

    {:reply, :ok, state}
  end

  # One at a time, so two runners joining with one key at once make one machine.
  def handle_call({:join, meant, name, pin}, _from, state) do
    known = by_key(pin)

    machine =
      cond do
        # The same machine again: its key, its place.
        known != nil and (meant == nil or meant.id == known.id) ->
          known

        # Given to a machine already here: the key is that machine's now.
        # The runner that held its old key is let go, and so is one linked
        # with this key as another machine, which no longer is that one.
        meant != nil ->
          if known do
            Store.put(%{known | key: nil})
            drop(known.id)
          end

          drop(meant.id)
          Store.put(%{get(meant.id) | key: pin})

        true ->
          Store.put(%Machine{
            id: Loopyard.new_id(),
            name: name,
            key: pin,
            created_at: Loopyard.now()
          })
      end

    Loopyard.broadcast(@topic, {:machines, :changed})
    {:reply, machine, state}
  end

  # Its key goes first, so the runner let go is not let back in.
  def handle_call({:remove, id}, _from, state) do
    Store.delete(Machine, id)
    drop(id)
    {:reply, :ok, state}
  end

  def handle_call({:cut, via}, _from, state) do
    for {id, %{via: ^via}} <- :ets.tab2list(@live), do: drop(id)
    {:reply, :ok, state}
  end

  @impl true
  def handle_cast({:refused, id, reason}, state) do
    if live({:refused, id}) != reason do
      :ets.insert(@live, {{:refused, id}, reason})
      Loopyard.broadcast(@topic, {:machines, :changed})
    end

    {:noreply, state}
  end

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

  # Remote access changed: every runner elsewhere hears where the relay
  # is now, or that there is none.
  @impl true
  def handle_info(:remote, state) do
    case Loopyard.Remote.address() do
      same when same == state.relay ->
        {:noreply, state}

      relay ->
        for {id, %{pid: pid, via: via}} <- :ets.tab2list(@live),
            is_binary(id),
            via != :local,
            do: send(pid, {:send, {:relay_at, relay}})

        {:noreply, %{state | relay: relay}}
    end
  end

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

  defp attach_now(id, pid, facts, procs, via, state) do
    facts = Loopyard.LocalRunner.with_bridge(id, facts, Loopyard.CLI.exe())
    # A second runner for the same machine replaces the first.
    with %{pid: old} when old != pid <- live(id), do: send(old, :close)

    :ets.insert(
      @live,
      {id, %{pid: pid, ref: Process.monitor(pid), facts: facts, vitals: nil, via: via}}
    )

    remember(id, facts)
    :ets.delete(@live, {:turned_away, id})
    :ets.delete(@live, {:refused, id})
    # A runner elsewhere is told where it finds this server through the
    # relay, to fall back to when it cannot reach it directly.
    if via != :local, do: send(pid, {:send, {:relay_at, state.relay}})
    Loopyard.broadcast(@topic, {:machines, :changed})
    Loopyard.Agents.machine_attached(id, procs)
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

  # A machine's runner let go now, not when its link's end is noticed:
  # the row goes with its monitor, so its agents are told here (the
  # `:DOWN` that would have told them no longer finds it).
  defp drop(id) do
    case live(id) do
      %{pid: pid, ref: ref} ->
        Process.demonitor(ref, [:flush])
        send(pid, :close)
        :ets.delete(@live, id)
        Loopyard.broadcast(@topic, {:machines, :changed})
        Loopyard.Agents.machine_detached(id)

      nil ->
        :ok
    end

    :ets.delete(@live, {:turned_away, id})
    :ets.delete(@live, {:refused, id})
  end
end
