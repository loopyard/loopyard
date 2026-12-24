defmodule Keel.Stack do
  @moduledoc """
  The boot layer at work: which stack of layers this node runs, trying a
  new one, and going back. It needs nothing but the disk; a layer (the
  link, `Keel.Link`) brings it other stacks and tells it which is good.

      start ── a trial left over? ── put its state back, refuse it
        │
        ├── run good from disk, else previous, else older, else the one
        │   the program was shipped with (`seed_first:`, that one first)
        │
      consider(offer) ── refused before? cannot run? ── say why
        │   └─ layers missing ─> {:fetch, hashes} ─> take/3 each ─> again
        │
        └─ all here ── anything it would cut off? ── wait, and say what
             └─ switch: trial written down; the layers that differ taken
                out from the top; state copied aside and migrated; the new
                ones mounted and entered
                  ├─ good/2 in time, and still up
                  │  `settle_ms:` after it started ──> good
                  └─ one does not start, stops, or no good in `gate_ms:`
                     ──> taken out, state put back, the old ones mounted
                         again; refused until the mothership says retry

  The clock of a trial is here, in the boot layer, and every layer is
  entered in a process of its own with an end (`start_ms:`), so nothing a
  layer does or fails to do keeps the node from going back. Were a layer
  impossible to take out, the VM ends (`stopped:`), and the next start
  finds the trial written down.

  ## Starting over and over

  Good is said the moment a stack answers, so it counts only once the stack
  has run for `settle_ms:`; until then what it replaced is kept, its state
  too. One that is good and later cannot stay up is gone back from as well:
  each start from disk is counted (`starts` in the store) until the stack
  has run that long or the node is stopped on purpose, and after
  #{3} starts in a row that did not, the one before it is run. A program
  that ends the VM itself, for a reason of its own, says so (`leaving/0`).

  Only what differs is swapped: layers two stacks have in common, from the
  lowest up, stay as they are, running.

  ## The program's own stack

  A program carries a stack (`seed:`), as good as the program is. It runs
  when nothing in the store can. When a new program's stack has to migrate
  state, the program itself may be what is on trial (its host's launcher
  goes back to the program before), so the copy of the state from before is
  kept (`undo` in the ledger) until that stack is called good; a boot layer
  of another build that finds it puts the state back first.

  ## Options

    * `store:` (required) the folder for layers and the ledger (`Keel.Store`)
    * `carried:` what the boot layer carries (`Keel.carried/3`)
    * `seed:` the files of the stack shipped with the program, lowest first
    * `seed_name:` what people call it
    * `seed_first:` run the shipped stack before anything in the store
      (default false): for a node nothing offers stacks to, whose program
      is always the newest
    * `context:` `fn stack -> map`, what each layer's `enter/1` is given,
      besides `:stack` (the stack's hash) and `:state_dir`
    * `state_dir:` the folder layers keep their state in (`Keel.State`)
    * `running_env:` an OS environment variable set to the stack running
      now, so a command this VM starts (`Keel.Local`) runs the same one
    * `gate_ms:` how long a stack on trial has to be called good (60 s)
    * `settle_ms:` how long a stack must have run to be taken for good
      (`config :keel, settle_ms:`, 30 s)
    * `start_ms:` how long one layer has to start or migrate (45 s)
    * `idle_ms:` how often it looks again whether it may switch (5 s)
    * `stopped:` `fn why -> any`, when an application of the stack has
      stopped, or a layer cannot be taken out (default: the VM ends with 1,
      for whatever keeps it to start it again)
    * `log:` the word its log lines start with (`"keel"`)
    * `name:` the process name (`Keel.Stack`)

  ## What a layer's entry may have

    * `enter/1`: called with the context once its applications started
    * `waits/0`: what switching now would cut off, in words, or nil. While
      any layer of the running stack says something, a new stack waits
    * `run/1`: a one-shot command (`Keel.Local`), of the highest layer

  ## Events

  Every step goes to `subscribe/1`'s process as `{Keel.Stack, event}`
  (`Keel.Contract` lists them); with nobody subscribed the last twenty are
  kept for whoever comes, since the link itself may be what is swapped.
  """

  use GenServer

  alias Keel.{Loader, State, Store}

  @gate_ms 60_000
  @start_ms 45_000
  @idle_ms 5_000
  @again_ms 60_000
  @settle_ms 30_000
  # This many starts in a row that did not last, and the one before is run.
  @starts 3

  def start_link(opts),
    do: GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))

  def child_spec(opts),
    do: %{id: Keyword.get(opts, :name, __MODULE__), start: {__MODULE__, :start_link, [opts]}}

  @doc "Where it stands, for a look from outside."
  def info(stack \\ __MODULE__), do: GenServer.call(stack, :info, 30_000)

  @doc "What this node says it is (`Keel.about/1`), once a stack has started; else nil."
  def about, do: :persistent_term.get({__MODULE__, :about}, nil)

  @doc """
  The one thing to say of it now, without asking the process (it may be
  busy switching): `%{"what", "stack", "name", "why", "at"}`, or nil. `what`
  is `"running"`, `"waiting"`, `"loading"`, `"trying"`, `"went back"`,
  `"refused"` or `"nothing"`.
  """
  def standing, do: :persistent_term.get({__MODULE__, :standing}, nil)

  @doc "Hear every step from now, and the ones nobody heard: `{Keel.Stack, event}`."
  def subscribe(stack \\ __MODULE__), do: GenServer.cast(stack, {:subscribe, self()})

  @doc """
  What to do about a stack offered (`%{"hash", "name", "layers" =>
  [%{"hash", "needs"}, ...]}`), `how` being `:run` or `:retry` (though it
  failed here before): `:nothing` (it runs, waits or was refused, and an
  event says so), `:later` (one is on trial: ask again when that is over),
  or `{:fetch, hashes}`, the layers to `take/3` before asking again.
  """
  def consider(stack \\ __MODULE__, offer, how),
    do: GenServer.call(stack, {:consider, offer, how}, 30_000)

  @doc """
  Take a layer fetched into `file`, whose hash must be `hash`: `:ok`, or
  `{:error, text}`. Unpacked by the caller, not by the stack's process.
  """
  def take(stack \\ __MODULE__, store, hash, file) do
    case Store.install(store, hash, file) do
      {:ok, mhash} -> GenServer.call(stack, {:took, hash, mhash}, 30_000)
      {:error, _kind, text} -> {:error, text}
    end
  end

  @doc "A layer of stack `id` could not be had whole (`why` it was not): refused until told to retry."
  def refuse(stack \\ __MODULE__, id, why), do: GenServer.cast(stack, {:refuse, id, why})

  @doc "Stack `id` was called good."
  def good(stack \\ __MODULE__, id), do: GenServer.cast(stack, {:good, id})

  @doc "Switch to stack `id`, which waits, now, whatever it cuts off."
  def now(stack \\ __MODULE__, id), do: GenServer.cast(stack, {:now, id})

  @doc """
  The VM is about to be ended on purpose (`System.halt/1`, which stops
  nothing in order): this start does not count as one that did not last.
  """
  def leaving do
    if store = :persistent_term.get({__MODULE__, :store}, nil), do: Store.started(store, nil)
    :ok
  end

  @doc "The mothership heard how this node came to run what it runs."
  def reported(stack \\ __MODULE__), do: GenServer.cast(stack, :reported)

  @impl true
  def init(opts) do
    store = Keyword.fetch!(opts, :store)
    carried = Keyword.get_lazy(opts, :carried, fn -> Keel.carried(:keel, [:keel]) end)
    about = Keel.about(carried)
    :persistent_term.put({__MODULE__, :about}, about)
    # So `terminate/2` runs and takes the stack out: started again in the
    # same VM it finds none still mounted.
    Process.flag(:trap_exit, true)

    s = %{
      store: store,
      about: about,
      lent: carried.runtime,
      seed: Keyword.get(opts, :seed) || [],
      seed_name: Keyword.get(opts, :seed_name, "the program's own"),
      seed_first: Keyword.get(opts, :seed_first, false),
      seed_id: nil,
      context: Keyword.get(opts, :context, fn _ -> %{} end),
      state_dir: Keyword.get(opts, :state_dir),
      env: Keyword.get(opts, :running_env),
      gate_ms: Keyword.get(opts, :gate_ms, @gate_ms),
      settle_ms:
        Keyword.get_lazy(opts, :settle_ms, fn ->
          Application.get_env(:keel, :settle_ms, @settle_ms)
        end),
      start_ms: Keyword.get(opts, :start_ms, @start_ms),
      idle_ms: Keyword.get(opts, :idle_ms, @idle_ms),
      stopped: Keyword.get(opts, :stopped, fn _ -> System.stop(1) end),
      log: Keyword.get(opts, :log, "keel"),
      st: nil,
      running: nil,
      # The layers mounted now, lowest first: `{hash, manifest}`.
      mounted: [],
      report: nil,
      gate: nil,
      # When the stack that runs was started; one called good before it had
      # run long enough; whether an application of it ended by itself.
      since: nil,
      settling: nil,
      fell: false,
      staged: nil,
      waiting: nil,
      fetching: [],
      listener: nil,
      unheard: []
    }

    case Store.usable(store) do
      :ok ->
        :persistent_term.put({__MODULE__, :store}, store)

        # The rest after `init/1` returns: starting a layer's applications
        # needs the application controller, which is busy starting the
        # host's own until then.
        {:ok, %{s | st: Store.state(store)}, {:continue, :boot}}

      {:error, text} ->
        {:stop, {:shutdown, text}}
    end
  end

  @impl true
  def handle_continue(:boot, s) do
    s = s |> recover() |> seeded() |> boot()
    Process.send_after(self(), :tick, 1_000)
    {:noreply, s}
  end

  @impl true
  def handle_call(:info, _from, s) do
    {:reply,
     s
     |> Map.take([:st, :running, :report, :staged, :waiting, :about, :store])
     |> Map.merge(%{
       layers: Enum.map(s.mounted, &elem(&1, 0)),
       state: how(s),
       numbers: numbers(s)
     }), s}
  end

  def handle_call({:consider, offer, how}, _from, s), do: considered(s, offer, how)

  def handle_call({:took, hash, mhash}, _from, s),
    do: {:reply, :ok, put_st(s, put_in(s.st, ["manifests", hash], mhash))}

  @impl true
  def handle_cast({:subscribe, pid}, s) do
    Process.monitor(pid)
    for event <- Enum.reverse(s.unheard), do: send(pid, {__MODULE__, event})
    {:noreply, %{s | listener: pid, unheard: []}}
  end

  def handle_cast({:refuse, id, why}, s) do
    s = put_st(s, Store.refuse(s.st, id, why))
    {:noreply, prune(refused(%{s | fetching: []}, id, :hash_mismatch, why))}
  end

  def handle_cast({:good, id}, %{st: %{"trial" => %{"stack" => id}}} = s),
    do: {:noreply, settle(s, id)}

  def handle_cast({:good, id}, %{st: %{"undo" => %{"stack" => id}}, running: id} = s),
    do: {:noreply, settle(s, id)}

  def handle_cast({:good, _}, s), do: {:noreply, s}

  def handle_cast({:now, id}, %{staged: id} = s) when is_binary(id),
    do: {:noreply, switch_when_idle(s, true)}

  def handle_cast({:now, _}, s), do: {:noreply, s}
  def handle_cast(:reported, s), do: {:noreply, %{s | report: nil}}

  @impl true
  def handle_info(:tick, s) do
    Process.send_after(self(), :tick, 1_000)
    {:noreply, still_there(s)}
  end

  def handle_info(:idle_yet, %{staged: id} = s) when is_binary(id),
    do: {:noreply, switch_when_idle(s, false)}

  def handle_info(:idle_yet, s), do: {:noreply, s}

  def handle_info({:gate, id}, %{settling: id} = s), do: {:noreply, s}

  def handle_info({:gate, id}, %{st: %{"trial" => %{"stack" => id}}} = s),
    do: {:noreply, go_back(s, "it did not prove itself within #{div(s.gate_ms, 1000)} s")}

  def handle_info({:gate, _}, s), do: {:noreply, s}

  def handle_info({:settled, id}, %{settling: id} = s), do: {:noreply, called_good(s, id)}
  def handle_info({:settled, _}, s), do: {:noreply, s}

  def handle_info({:lasted, id}, %{running: id} = s) do
    Store.started(s.store, nil)
    {:noreply, s}
  end

  def handle_info({:lasted, _}, s), do: {:noreply, s}

  def handle_info(:boot_again, %{running: nil} = s), do: {:noreply, boot(s)}
  def handle_info(:boot_again, s), do: {:noreply, s}

  def handle_info({:DOWN, _ref, :process, pid, _}, %{listener: pid} = s),
    do: {:noreply, %{s | listener: nil}}

  def handle_info(_, s), do: {:noreply, s}

  @impl true
  def terminate(_reason, s) do
    # A node that ends with the VM finds the application controller
    # stopping everything already; asking it to stop a layer then exits.
    # The VM takes the layers with it either way.
    for {hash, manifest} <- Enum.reverse(s.mounted) do
      try do
        Loader.unmount(Store.dir(s.store, hash), manifest)
      catch
        _, _ -> :ok
      end
    end

    # Stopped in order, and not because the stack fell: it could have gone on.
    if not s.fell, do: Store.started(s.store, nil)
    Keel.put_running(nil)
    :persistent_term.erase({__MODULE__, :standing})
  end

  # --- starting ---

  # What a VM that died left half done. A trial: that stack is refused, its
  # state put back. A migration of a program's own stack: put back when it
  # was cut short, or when that program is gone (this one is another build).
  defp recover(%{st: %{"trial" => %{"stack" => id} = trial}} = s) do
    why = "it stopped while it was on trial"
    s = undone(s, id, trial["state"])
    s = put_st(s, %{Store.refuse(s.st, id, why) | "trial" => nil})
    warn(s, "went back from #{label(s, id)}: #{why}")
    # Said in words of its own at hello (`how/1`), and as a step.
    s = said(s, {:rolled_back, id, usable_id(s, trial["from"]), why})
    %{s | report: {:rolled_back, id, why}}
  end

  defp recover(%{st: %{"undo" => %{"stack" => id} = undo}} = s) do
    if undo["done"] == true and undo["build"] == s.about["build"] do
      s
    else
      s = undone(s, id, undo["state"])
      put_st(s, %{s.st | "undo" => nil, "good" => undo["from"]})
    end
  end

  defp recover(s) do
    State.forget(s.store)
    s
  end

  defp usable_id(s, id), do: if(is_map_key(s.st["stacks"], id), do: id)

  # The stack shipped with the program, taken into the store (once) so it
  # can be run and gone back to like any.
  defp seeded(%{seed: []} = s), do: s

  defp seeded(s) do
    taken =
      Enum.reduce_while(s.seed, [], fn file, taken ->
        case Store.seed(s.store, file) do
          {:ok, hash, mhash} -> {:cont, [{hash, mhash} | taken]}
          {:error, why} -> {:halt, {:error, why}}
        end
      end)

    case taken do
      {:error, why} ->
        warn(s, "the stack shipped with this program cannot be used: #{why}")
        s

      taken ->
        taken = Enum.reverse(taken)
        id = Keel.stack_id(Enum.map(taken, &elem(&1, 0)))
        entry = %{"name" => s.seed_name, "layers" => Enum.map(taken, &elem(&1, 0))}

        st = %{
          s.st
          | "stacks" => Map.put_new(s.st["stacks"], id, entry),
            "manifests" => Map.merge(s.st["manifests"], Map.new(taken))
        }

        %{put_st(s, st) | seed_id: id}
    end
  end

  # The newest that checks and starts, without asking anyone.
  defp boot(s) do
    stored = [s.st["good"], s.st["previous"], s.st["older"]]
    order = if s.seed_first, do: [s.seed_id | stored], else: stored ++ [s.seed_id]
    order = order |> Enum.reject(&is_nil/1) |> Enum.uniq()
    {n, order, weak} = again(s, order)
    if order != [], do: Store.started(s.store, {hd(order), n})
    s = run_first(s, order)

    if s.running do
      Process.send_after(self(), {:lasted, s.running}, s.settle_ms)
      if weak not in [nil, s.running], do: given_up(s, weak), else: took_seed(s)
    else
      if s.seed != [] or stored != [nil, nil, nil] do
        warn(s, "nothing here could be run; trying again in a minute")
        Process.send_after(self(), :boot_again, @again_ms)
      end

      stand(s, "nothing", nil, nil)
    end
  end

  # The one to run first may be one that did not last, start after start:
  # then it is the last to be tried, not the first.
  defp again(s, [first | rest] = order) do
    case Store.started(s.store) do
      {^first, n} when n >= @starts and rest != [] -> {1, rest ++ [first], first}
      {^first, n} -> {n + 1, order, nil}
      _ -> {1, order, nil}
    end
  end

  defp again(_s, []), do: {1, [], nil}

  # What runs instead is the good one now, and `id` one that failed here.
  defp given_up(s, id) do
    why = "it ended #{@starts} times in a row soon after it started"
    warn(s, "went back from #{label(s, id)} to #{label(s, s.running)}: #{why}")
    st = Store.refuse(now_good(s.st, s.running), id, why)
    st = %{st | "previous" => but(st["previous"], id), "older" => but(st["older"], id)}

    %{put_st(s, st) | report: {:rolled_back, id, why}}
    |> said({:rolled_back, id, s.running, why})
    |> said_numbers()
    |> stand("went back", id, why)
  end

  defp but(id, id), do: nil
  defp but(other, _id), do: other

  defp run_first(s, []), do: s

  defp run_first(s, [id | rest]) do
    with {:ok, layers} <- ready(s, id),
         s = take_out(s, Enum.map(layers, &elem(&1, 0))),
         {:ok, s} <- mount(s, id, layers, :boot) do
      info(s, "running #{label(s, id)} from disk")
      stand(s, "running", id, nil)
    else
      {:error, why} ->
        warn(s, "#{label(s, id)} not run: #{why}")
        run_first(s, rest)

      {:error, why, s} ->
        warn(s, "#{label(s, id)} not run: #{why}")
        s |> take_out([]) |> undo_seed() |> run_first(rest)
    end
  end

  # Shipped with the program, it is as good as the program: run, it is the
  # good one, so a restart runs it from the store.
  defp took_seed(%{running: id, seed_id: id} = s) when id != nil do
    if s.st["good"] == id, do: s, else: put_st(s, now_good(s.st, id))
  end

  defp took_seed(s), do: s

  # The good one, the good one before it, and one more.
  defp now_good(st, id) do
    before = Enum.reject([st["good"], st["previous"], st["older"]], &(&1 in [nil, id]))
    %{st | "good" => id, "previous" => Enum.at(before, 0), "older" => Enum.at(before, 1)}
  end

  # --- what is offered ---

  defp considered(s, %{"hash" => id, "name" => name, "layers" => layers}, how) do
    why = s.st["refused"][id]
    hashes = Enum.map(layers, & &1["hash"])

    cond do
      id == s.running or Keel.stack_id(hashes) != id ->
        {:reply, :nothing, s}

      s.st["trial"] != nil ->
        {:reply, :later, s}

      why != nil and how != :retry ->
        {:reply, :nothing, refused(s, id, :already_failed, why)}

      cannot = cannot_run(layers, s.about) ->
        {:reply, :nothing, refused(s, id, :wrong_runtime, cannot)}

      true ->
        st = %{
          s.st
          | "refused" => Map.delete(s.st["refused"], id),
            "stacks" => Map.put(s.st["stacks"], id, %{"name" => name, "layers" => hashes})
        }

        missing =
          Enum.reject(hashes, &Store.have?(s.store, &1, s.st["manifests"][&1]))

        superseded? = s.staged not in [nil, id]
        s = %{put_st(s, st) | fetching: hashes}

        cond do
          missing != [] ->
            s = %{s | staged: nil, waiting: nil}
            {:reply, {:fetch, missing}, if(superseded?, do: prune(s), else: s)}

          s.staged == id ->
            {:reply, :nothing, s}

          true ->
            s = %{s | staged: id, waiting: nil}
            send(self(), :idle_yet)
            {:reply, :nothing, if(superseded?, do: prune(s), else: s)}
        end
    end
  end

  # Each layer against this boot layer and the layers under it.
  defp cannot_run(layers, about) do
    layers
    |> Enum.reduce_while([], fn layer, below ->
      case Keel.cannot_run(layer["needs"], about, Keel.stack_id(Enum.reverse(below))) do
        nil -> {:cont, [layer["hash"] | below]}
        why -> {:halt, {:no, why}}
      end
    end)
    |> case do
      {:no, why} -> why
      _ -> nil
    end
  end

  # --- switching ---

  defp switch_when_idle(%{staged: id} = s, now?) do
    waits = if now?, do: nil, else: waits(s)

    if waits == nil do
      switch(%{s | staged: nil, waiting: nil, fetching: []}, id)
    else
      Process.send_after(self(), :idle_yet, s.idle_ms)

      # Said again only when the reason changed.
      if s.waiting == waits,
        do: s,
        else:
          %{s | waiting: waits}
          |> said({:waiting, id})
          |> said({:waiting, id, cut(waits)})
          |> stand("waiting", id, waits)
    end
  end

  # What switching now would cut off, as the running layers say it.
  defp waits(s) do
    Enum.find_value(s.mounted, fn {_hash, manifest} ->
      mod = Loader.entry(manifest)

      if mod != nil and function_exported?(mod, :waits, 0) do
        try do
          case mod.waits() do
            text when is_binary(text) and text != "" -> text
            _ -> nil
          end
        rescue
          _ -> nil
        catch
          _, _ -> nil
        end
      end
    end)
  end

  # Everything that can be found wrong before anything is touched is; then
  # the trial is written down, so a VM that dies in it comes back to the
  # stack it had.
  defp switch(s, id) do
    from = s.running

    case ready(s, id) do
      {:error, why} ->
        s = put_st(s, Store.refuse(s.st, id, why))
        prune(refused(s, id, :hash_mismatch, why))

      {:ok, layers} ->
        State.forget(s.store)
        # A VM that ends from here on is the trial's to explain.
        Store.started(s.store, nil)

        s =
          put_st(%{s | settling: nil}, %{
            s.st
            | "undo" => nil,
              "trial" => %{
                "stack" => id,
                "from" => from,
                "state" => s.st["state"],
                "build" => s.about["build"]
              }
          })

        s = s |> said({:loading, id}) |> stand("loading", id, nil)
        s = take_out(s, Enum.map(layers, &elem(&1, 0)))

        case mount(s, id, layers, :trial) do
          {:ok, s} ->
            info(s, "trying #{label(s, id)}")
            gate = Process.send_after(self(), {:gate, id}, s.gate_ms)
            %{s | gate: gate} |> said({:trial, id}) |> stand("trying", id, nil)

          {:error, why, s} ->
            go_back(s, why)
        end
    end
  end

  # A stack's layers from disk, each checked, against this node and each
  # other: `{:ok, [{hash, manifest}]}` or `{:error, why}`.
  defp ready(s, id) do
    with %{"layers" => [_ | _] = hashes} <- s.st["stacks"][id] || {:error, "it is not here"},
         true <- Keel.stack_id(hashes) == id || {:error, "its list of layers changed"} do
      Enum.reduce_while(hashes, {:ok, []}, fn hash, {:ok, below} ->
        on = Keel.stack_id(Enum.map(below, &elem(&1, 0)))

        with {:ok, manifest} <- Store.verify(s.store, hash, s.st["manifests"][hash]),
             nil <- Keel.cannot_run(manifest["needs"], s.about, on) do
          {:cont, {:ok, below ++ [{hash, manifest}]}}
        else
          {:error, why} -> {:halt, {:error, why}}
          why -> {:halt, {:error, why}}
        end
      end)
    end
  end

  # Mount what of `layers` is not mounted already (the lowest ones may be).
  defp mount(s, id, layers, why) do
    running(s, id)

    layers
    |> Enum.drop(length(s.mounted))
    |> Enum.reduce_while({:ok, s}, fn {hash, manifest}, {:ok, s} ->
      case mount_one(s, id, hash, manifest, why) do
        {:ok, s} -> {:cont, {:ok, s}}
        {:error, text, s} -> {:halt, {:error, name_it(s, manifest, text), s}}
      end
    end)
    |> case do
      {:ok, s} ->
        st = s.st

        st =
          if st["undo"]["stack"] == id, do: put_in(st, ["undo", "done"], true), else: st

        {:ok, %{put_st(s, st) | running: id, since: now()}}

      {:error, text, s} ->
        {:error, text, s}
    end
  end

  # Which layer it was, when there are more than one.
  defp name_it(_s, %{"name" => name}, text) when is_binary(name), do: "#{name}: #{text}"
  defp name_it(_s, _manifest, text), do: text

  defp mount_one(s, id, hash, manifest, why) do
    with needs when needs == :nothing or elem(needs, 0) == :migrate <-
           State.needs(manifest["state"], s.st["state"]) do
      s = if needs == :nothing, do: s, else: undo_kept(s, id, why)
      context = context(s, id)

      opts = [runtime: s.lent, before_start: fn -> migrate(s, needs, context) end]
      dir = Store.dir(s.store, hash)

      case within(s.start_ms, fn -> Loader.mount(dir, manifest, context, opts) end) do
        :ok ->
          {:ok, migrated(%{s | mounted: s.mounted ++ [{hash, manifest}]}, id, needs)}

        {:error, text} ->
          {:error, text, s}

        # Killed as it started: some of it is still in the VM.
        {:cut, text} ->
          {:error, text, take_out_one(s, hash, manifest)}
      end
    else
      {:error, text} -> {:error, text, s}
    end
  end

  # A migration outside a trial (the program's own stack) is written down
  # before it begins, to be undone if it is cut short or that program goes.
  defp undo_kept(s, _id, :trial), do: s
  defp undo_kept(%{st: %{"undo" => %{"stack" => id}}} = s, id, :boot), do: s

  defp undo_kept(s, id, :boot) do
    State.forget(s.store)

    put_st(s, %{
      s.st
      | "undo" => %{
          "stack" => id,
          "from" => s.st["good"],
          "state" => s.st["state"],
          "build" => s.about["build"],
          "done" => false
        }
    })
  end

  defp migrate(_s, :nothing, _context), do: :ok

  defp migrate(s, {:migrate, name, from, _to, module}, context),
    do: State.migrate(s.store, name, from, module, context)

  # The number moves once the layer has started on the new format; a crash
  # before this finds the trial (or the undo) and puts everything back.
  defp migrated(s, _id, :nothing), do: s

  defp migrated(s, id, {:migrate, name, from, to, _module}) do
    info(s, "#{label(s, id)} changed the #{name} state from format #{from} to #{to}")
    s = put_st(s, put_in(s.st, ["state", name], to))
    said(s, {:migrated, id, "#{name} #{from} to #{to}"})
  end

  # Called good: it is, once it has run long enough.
  defp settle(%{settling: id} = s, id), do: s

  defp settle(s, id) do
    case s.since + s.settle_ms - now() do
      left when left > 0 ->
        Process.send_after(self(), {:settled, id}, left)
        %{s | settling: id}

      _ ->
        called_good(s, id)
    end
  end

  defp now, do: System.monotonic_time(:millisecond)

  # The program's own stack, which had migrated state: that is final now.
  defp called_good(%{st: %{"trial" => nil, "undo" => %{"stack" => id}}} = s, id) do
    s = put_st(%{s | settling: nil}, %{s.st | "undo" => nil})
    State.forget(s.store)
    said(s, {:good, id})
  end

  defp called_good(s, id) do
    if s.gate, do: Process.cancel_timer(s.gate)
    s = put_st(%{s | gate: nil, settling: nil}, %{now_good(s.st, id) | "trial" => nil})
    State.forget(s.store)
    info(s, "#{label(s, id)} was called good; it is the good one now")
    s |> prune() |> said({:good, id}) |> said_numbers() |> stand("running", id, nil)
  end

  defp go_back(%{st: %{"trial" => %{"stack" => id, "from" => from} = trial}} = s, why) do
    if s.gate, do: Process.cancel_timer(s.gate)
    warn(s, "going back from #{label(s, id)}: #{why}")

    shared =
      with {:ok, layers} <- ready(s, from), do: Enum.map(layers, &elem(&1, 0)), else: (_ -> [])

    s = take_out(%{s | gate: nil, settling: nil}, shared)
    s = undone(s, id, trial["state"])
    s = put_st(s, %{Store.refuse(s.st, id, why) | "trial" => nil})

    order = [from, s.st["good"], s.st["previous"], s.st["older"], s.seed_id]
    s = run_first(s, order |> Enum.reject(&(&1 in [nil, id])) |> Enum.uniq())
    warn(s, "went back from #{label(s, id)} to #{label(s, s.running)}: #{why}")

    if s.running == nil, do: Process.send_after(self(), :boot_again, @again_ms)

    %{s | report: {:rolled_back, id, cut(why)}}
    |> said({:rolled_back, id, s.running, cut(why)})
    |> said_numbers()
    |> stand("went back", id, why)
    |> prune()
  end

  # The format of the state each running layer keeps, in words, or nil.
  defp numbers(s) do
    for({_, %{"state" => %{"name" => name}}} <- s.mounted, do: {name, s.st["state"][name] || 1})
    |> Map.new()
    |> State.words()
  end

  defp said_numbers(s), do: if(text = numbers(s), do: said(s, {:state, text}), else: s)

  # The state from before a trial's migration, back, and its numbers.
  defp undone(s, id, numbers) do
    case State.restore(s.store) do
      [] ->
        put_st(s, %{s.st | "state" => numbers || %{}})

      names when is_list(names) ->
        s = put_st(s, %{s.st | "state" => numbers || %{}})
        info(s, "the #{Enum.join(names, " and ")} state from before #{label(s, id)} is back")
        said(s, {:undone, id, cut(State.words(s.st["state"]) || Enum.join(names, ", ") <> " 1")})

      {:error, why} ->
        warn(s, why)
        s
    end
  end

  defp undo_seed(%{st: %{"undo" => %{"stack" => id} = undo}} = s) do
    s = undone(s, id, undo["state"])
    put_st(s, %{s.st | "undo" => nil})
  end

  defp undo_seed(s), do: s

  # --- taking layers out ---

  # Every layer mounted, from the top, down to those `keep` begins with.
  defp take_out(s, keep) do
    same =
      s.mounted
      |> Enum.map(&elem(&1, 0))
      |> Enum.zip(keep)
      |> Enum.take_while(fn {a, b} -> a == b end)
      |> length()

    {stay, go} = Enum.split(s.mounted, same)

    s = Enum.reduce(Enum.reverse(go), s, fn {hash, m}, s -> take_out_one(s, hash, m) end)
    if go != [] or same == 0, do: running(s, nil)
    %{s | mounted: stay, running: nil}
  end

  defp take_out_one(s, hash, manifest) do
    dir = Store.dir(s.store, hash)

    case within(s.start_ms, fn -> Loader.unmount(dir, manifest) end) do
      :ok ->
        s

      _ ->
        why = "#{manifest["name"]} could not be taken out"
        warn(s, why)
        s.stopped.(why)
        s
    end
  end

  # An application of the stack that stopped by itself: on trial, that is
  # the end of the trial; otherwise the node starts again whole.
  # (A node that is being stopped stops them too: that is not a fall.)
  defp still_there(%{running: id} = s) when is_binary(id) do
    if match?({:stopping, _}, :init.get_status()), do: s, else: still_there(s, id)
  end

  defp still_there(s), do: s

  defp still_there(s, _id) do
    started = for {app, _, _} <- Application.started_applications(), do: Atom.to_string(app)

    gone =
      for {_, manifest} <- s.mounted, app <- manifest["start"] || [], app not in started, do: app

    cond do
      gone == [] ->
        s

      s.st["trial"] != nil ->
        go_back(s, "#{hd(gone)} stopped")

      true ->
        why = "#{hd(gone)} stopped"
        warn(s, "#{why}; starting again")
        s = %{s | fell: true}
        s.stopped.(why)
        s
    end
  end

  # In a process of its own, with an end: a layer that never returns from
  # starting does not take the boot layer's clock with it.
  defp within(ms, fun) do
    ref = make_ref()
    me = self()
    leader = Process.group_leader()

    {pid, monitor} =
      spawn_monitor(fn ->
        Process.group_leader(self(), leader)
        send(me, {ref, fun.()})
      end)

    receive do
      {^ref, result} ->
        Process.demonitor(monitor, [:flush])
        result

      {:DOWN, ^monitor, _, _, _} ->
        {:cut, "it ended as it started"}
    after
      ms ->
        Process.exit(pid, :kill)
        receive do: ({:DOWN, ^monitor, _, _, _} -> :ok)
        # It may have finished as it was ended.
        receive do
          {^ref, result} -> result
        after
          0 -> {:cut, "it did not start within #{div(ms, 1000)} s"}
        end
    end
  end

  # --- what is kept ---

  # The stack that runs, what it would go back to, the one before that, the
  # program's own, and one on its way in. Called once a stack was called
  # good, or for one that was refused or passed over: never on the way.
  defp prune(s) do
    st = s.st
    trial = st["trial"] || %{}

    stacks =
      [s.running, st["good"], st["previous"], st["older"], s.seed_id, s.staged] ++
        [trial["stack"], trial["from"], st["undo"]["from"]]

    kept = Map.take(st["stacks"], Enum.reject(stacks, &is_nil/1))
    layers = Enum.uniq(Enum.flat_map(kept, fn {_, e} -> e["layers"] end) ++ s.fetching)

    Store.prune(s.store, layers, s.fetching)
    # Names of what was refused stay, for a line that says what it was.
    named = Map.take(st["stacks"], Map.keys(st["refused"]))

    put_st(s, %{
      st
      | "stacks" => Map.merge(named, kept),
        "manifests" => Map.take(st["manifests"], layers)
    })
  end

  # --- saying it ---

  defp how(%{report: {:rolled_back, _, _} = report}), do: report
  defp how(%{st: %{"trial" => %{}}}), do: :trial
  defp how(%{st: %{"undo" => %{}}}), do: :trial
  defp how(%{running: nil}), do: :first_boot
  defp how(_s), do: :good

  defp refused(s, id, why, reason) do
    warn(s, "not running #{label(s, id)}: #{reason}")
    s |> said({:refused, id, why, cut(reason)}) |> stand("refused", id, reason)
  end

  # Kept for the next listener when there is none, or it went with the
  # link that was just taken out (its end is not read here yet).
  defp said(s, event) do
    if s.listener != nil and Process.alive?(s.listener) do
      send(s.listener, {__MODULE__, event})
      s
    else
      %{s | listener: nil, unheard: Enum.take([event | s.unheard], 20)}
    end
  end

  defp stand(s, what, id, why) do
    :persistent_term.put({__MODULE__, :standing}, %{
      "what" => what,
      "stack" => id,
      "name" => id && s.st["stacks"][id]["name"],
      "why" => why && cut(why),
      "at" => System.os_time(:second)
    })

    s
  end

  defp context(s, id),
    do: id |> s.context.() |> Map.merge(%{stack: id, state_dir: s.state_dir})

  defp running(s, id) do
    Keel.put_running(id)

    if s.env do
      if id, do: System.put_env(s.env, id), else: System.delete_env(s.env)
    end
  end

  # A stack by its name, when it has one.
  defp label(_s, nil), do: "nothing"

  defp label(s, id) do
    case s.st["stacks"][id] do
      %{"name" => name} when is_binary(name) -> "#{name} (#{Keel.short(id)})"
      _ -> Keel.short(id)
    end
  end

  # Without Logger's macros: they put the line they are on into the beam,
  # and a comment would make another boot layer.
  defp info(s, text), do: :logger.log(:info, "~ts", ["#{s.log}: #{text}"])
  defp warn(s, text), do: :logger.log(:warning, "~ts", ["#{s.log}: #{text}"])

  defp put_st(s, st), do: %{s | st: Store.put_state(s.store, st)}

  # A reason as the contract bounds it: text, at most 1 KB.
  defp cut(text) do
    text = if String.valid?(text), do: String.slice(text, 0, 200), else: "(not text)"
    if byte_size(text) <= 1_024, do: text, else: "(too long to say)"
  end
end
