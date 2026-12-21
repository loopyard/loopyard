defmodule Keel.Node do
  @moduledoc """
  The kernel's side: one link to the mothership (`Keel.Contract`), and the
  state machine around the bundle it runs.

      start ── a trial left over? ── refuse it, go back to where it came from
        │
        ├── run good from disk, else previous, else the one it was shipped
        │   with (no mothership needed: a kernel on a train still runs);
        │   with `seed_first:`, the one shipped with it first
        │
        └── dial ──up──> hello(about, running, state)
             │             ├─ keep
             │             └─ run H ── refused before? cannot run? ── say why
             │                  └─ fetch parts ─> verify ─> unpack ─> idle?
             │                     (or the mothership says now) ─> switch:
             │                     trial written down, old unmounted, H mounted
             │                     ├─ mothership says good H in time ──> good
             │                     └─ mount fails, or no good in time ──>
             │                        roll back to where it came from; H is
             │                        refused until the mothership says retry
             │
             └─ refused by the mothership's authenticate (not known there):
                said once, the link let go and dialed again only every
                `unknown_ms:`, the bundle running meanwhile; dialing as
                usual again the moment a dial is let in

  Started under the host's supervisor:

      {Keel.Node,
       store: "/var/lib/thing/keel",
       protocol: "thing.kernel",
       carried: Keel.carried(:thing_kernel, [:keel, :thing_kernel, :tether]),
       seed: "/opt/thing/priv/first.bundle",
       ways: fn _node -> [main: [transport: :tls, host: "hq", port: 7000, socket: [...]]] end,
       context: fn hash -> %{bundle: hash} end}

  Options:

    * `store:` (required) the folder for bundles and state (`Keel.Store`)
    * `protocol:` (required) the Tether protocol name both ends use
    * `carried:` what the kernel carries (`Keel.carried/2`), for its build
    * `ways:` `fn node -> [{name, tether_connect_options}]`, the ways to
      the mothership in the order to try them, each tried for
      `switch_ms:` before the next. The host's TLS options, its key and
      how it holds the mothership to its own go here; Keel adds the
      protocol, its versions, its handler, the hello and the frame bound.
      An empty list: the kernel runs what it has and dials nothing
    * `context:` `fn hash -> map`, what a bundle's entry is given
      (`enter/1`), besides `:bundle`
    * `seed:` a bundle file shipped with the kernel, run when the store
      has nothing it can run; trusted as the kernel's own program is
    * `seed_first:` run the seed before anything in the store (default
      false): for a kernel that dials nothing (`ways:` empty), whose
      program is replaced with its mothership's, so the bundle shipped in
      the program is always the newest it should run
    * `idle?:` `fn -> boolean`, whether a fetched bundle may be switched
      to now (default: the running bundle's entry's `idle?/0`, if it has
      one; else yes). Until then the kernel waits, looking again every
      five seconds, unless the mothership says now
    * `running_env:` an OS environment variable set to the hash running
      now, so a command this VM starts (`Keel.Local`) runs the same one
    * `gate_ms:` how long a bundle on trial has to be called good (60 s)
    * `switch_ms:` how long one way has to come up (15 s)
    * `unknown_ms:` how long a node the mothership does not know waits
      between dials (five minutes). A dial its `authenticate:` refused
      (Tether's `{:refused, :not_allowed}`) is the mothership saying who
      this node is not, which dialing again every few seconds does not
      change; a dial that fails on the way (nothing answers, the network
      is down, the handshake is cut) is not that, and is dialed again at
      the way's own backoff as before
    * `not_known:` `fn unknown_ms -> text`, what the log says, once, when
      the mothership does not know this node (a line naming the peer and
      the interval by default)
    * `on_event:` `fn event -> any`, every step as the contract says it
      (also sent to the mothership while linked)
    * `log:` the word its log lines start with (`"keel"`)
    * `peer:` what its log lines call the mothership (`"the mothership"`)
    * `name:` the process name (`Keel.Node`)
  """

  use GenServer
  require Logger

  alias Keel.{Contract, Loader, Store, Transfer}

  @switch_ms 15_000
  @gate_ms 60_000
  @hello_ms 15_000
  @part_ms 30_000
  @idle_ms 5_000
  @unknown_ms 5 * 60_000

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  def child_spec(opts),
    do: %{id: Keyword.get(opts, :name, __MODULE__), start: {__MODULE__, :start_link, [opts]}}

  @doc "Where the state machine stands, for a look from outside."
  def info(node \\ __MODULE__), do: GenServer.call(node, :info)

  @doc """
  For a host's key check that turned the other end away (its pin did not
  hold): said once in the log until the link is next up.
  """
  def not_the_mothership(node), do: send(node, :not_the_mothership)

  @doc "What this kernel says it is (`Keel.about/1`), once a node has started; else nil."
  def about, do: :persistent_term.get({__MODULE__, :about}, nil)

  @impl true
  def init(opts) do
    store = Keyword.fetch!(opts, :store)
    carried = Keyword.get_lazy(opts, :carried, fn -> Keel.carried(:keel, [:keel]) end)
    about = Keel.about(carried)
    :persistent_term.put({__MODULE__, :about}, about)
    # So `terminate/2` runs, and takes the bundle out: a node started again
    # in the same VM finds none still mounted.
    Process.flag(:trap_exit, true)
    Code.ensure_loaded!(Keel.Node.Handler)
    peer_name = Keyword.get(opts, :peer, "the mothership")

    s = %{
      store: store,
      protocol: Keyword.fetch!(opts, :protocol),
      about: about,
      ways: Keyword.get(opts, :ways, fn _ -> [] end),
      context: Keyword.get(opts, :context, fn _ -> %{} end),
      seed: Keyword.get(opts, :seed),
      seed_first: Keyword.get(opts, :seed_first, false),
      idle: Keyword.get(opts, :idle?),
      env: Keyword.get(opts, :running_env),
      on_event: Keyword.get(opts, :on_event, fn _ -> :ok end),
      log: Keyword.get(opts, :log, "keel"),
      peer_name: peer_name,
      gate_ms: Keyword.get(opts, :gate_ms, @gate_ms),
      switch_ms: Keyword.get(opts, :switch_ms, @switch_ms),
      unknown_ms: Keyword.get(opts, :unknown_ms, @unknown_ms),
      not_known: Keyword.get(opts, :not_known, &not_known_words(peer_name, &1)),
      # Not known to the mothership: false; `:waiting` while the link is
      # let go until the next ask; `:asking` while that dial is out.
      unknown: false,
      st: nil,
      running: nil,
      report: nil,
      gate: nil,
      fetching: nil,
      staged: nil,
      said_waiting: nil,
      peer: nil,
      watch: nil,
      up: false,
      way: nil,
      tried: [],
      since: now(),
      said: MapSet.new()
    }

    case Store.usable(store) do
      :ok ->
        {st, report} = Store.boot(store)
        s = %{s | st: st, report: report}
        if report, do: warn(s, words(report))
        # After `init/1` returns, never in it: starting a bundle's
        # applications needs the application controller, which is busy
        # starting the host's own until `init/1` returns.
        {:ok, s, {:continue, :boot}}

      {:error, text} ->
        {:stop, {:shutdown, text}}
    end
  end

  @impl true
  def handle_continue(:boot, s) do
    {s, seed} = seeded(s)
    stored = [s.st["good"], s.st["previous"]]
    order = if s.seed_first, do: [seed | stored], else: stored ++ [seed]
    s = %{s | running: run_from_disk(s, order)}
    s = took_seed(s, seed)
    send(self(), :dial)
    Process.send_after(self(), :tick, 1_000)
    {:noreply, s}
  end

  @impl true
  def handle_call(:info, _from, s),
    do:
      {:reply,
       Map.take(s, [:st, :running, :report, :up, :way, :fetching, :staged, :about, :unknown]), s}

  @impl true
  def handle_info(:dial, s), do: {:noreply, dial(s, nil)}

  # The wait of a node the mothership did not know is over: it asks again,
  # the way it was refused on.
  def handle_info({:knock, way}, %{unknown: :waiting, peer: nil} = s),
    do: {:noreply, dial(%{s | unknown: :asking}, way)}

  def handle_info({:knock, _way}, s), do: {:noreply, s}

  def handle_info({:tether, ref, :up}, %{watch: ref} = s) do
    Logger.info("#{s.log}: linked to #{s.peer_name} (#{s.way})")
    {:noreply, hello(%{s | up: true, unknown: false, said: MapSet.new()})}
  end

  def handle_info({:tether, ref, status}, %{watch: ref} = s) when status != :up,
    do: {:noreply, %{s | up: false, since: if(s.up, do: now(), else: s.since)}}

  def handle_info({:tether, _ref, _}, s), do: {:noreply, s}
  def handle_info({:EXIT, _pid, _reason}, s), do: {:noreply, s}

  def handle_info(:tick, s) do
    Process.send_after(self(), :tick, 1_000)
    {:noreply, s |> first_way() |> not_known() |> waiting() |> next_way()}
  end

  def handle_info(:not_the_mothership, s),
    do:
      {:noreply, say(s, "what answered is not #{s.peer_name}: its key is not the one held here")}

  def handle_info(:ask_again, s), do: {:noreply, hello(s)}

  def handle_info({:answer, peer, reply}, %{peer: peer} = s), do: {:noreply, answered(s, reply)}
  def handle_info({:answer, _old, _reply}, s), do: {:noreply, s}

  def handle_info({:fetched, hash, result}, %{fetching: hash} = s) do
    s = %{s | fetching: nil}

    case result do
      {:ok, mhash} ->
        s = put_st(s, %{s.st | "manifests" => Map.put(s.st["manifests"], hash, mhash)})
        {:noreply, gate_switch(%{s | staged: hash}, false)}

      {:error, kind, why} when kind in [:hash_mismatch, :bad_bundle] ->
        File.rm(Store.download(s.store, hash))
        s = put_st(s, Store.refuse(s.st, hash, why))
        {:noreply, refused(s, hash, :hash_mismatch, why)}

      {:error, why} ->
        warn(
          s,
          "fetching #{short(hash)} stopped: #{why}; it goes on from there when offered again"
        )

        {:noreply, s}
    end
  end

  def handle_info({:fetched, _, _}, s), do: {:noreply, s}

  def handle_info({:now, hash}, %{staged: hash} = s), do: {:noreply, gate_switch(s, true)}
  def handle_info({:now, _}, s), do: {:noreply, s}

  def handle_info(:idle_yet, %{staged: hash} = s) when is_binary(hash),
    do: {:noreply, gate_switch(s, false)}

  def handle_info(:idle_yet, s), do: {:noreply, s}

  def handle_info({:good, hash}, %{st: %{"trial" => %{"hash" => hash}}} = s),
    do: {:noreply, good(s, hash)}

  def handle_info({:good, _}, s), do: {:noreply, s}

  def handle_info({:gate, hash}, %{st: %{"trial" => %{"hash" => hash}}} = s),
    do: {:noreply, rollback(s, "it was not called good within #{div(s.gate_ms, 1000)} s", true)}

  def handle_info({:gate, _}, s), do: {:noreply, s}

  @impl true
  def terminate(_reason, s) do
    # A node that ends with the VM finds the application controller
    # stopping everything already, and asking it to stop the bundle then
    # exits: the VM takes the bundle with it either way.
    try do
      if s.running, do: unmount(s, s.running)
    catch
      :exit, _ -> :ok
    end

    Keel.put_running(nil)
  end

  # --- the bundle ---

  # The newest that verifies and starts, without asking anyone.
  defp run_from_disk(_s, []), do: nil
  defp run_from_disk(s, [nil | rest]), do: run_from_disk(s, rest)

  defp run_from_disk(s, [hash | rest]) do
    running(s, hash)

    with {:ok, manifest} <- Store.verify(s.store, hash, s.st["manifests"][hash]),
         nil <- Keel.cannot_run(manifest["needs"], s.about),
         :ok <- mount(s, hash, manifest) do
      Logger.info("#{s.log}: running #{manifest["name"]} (#{short(hash)}) from disk")
      hash
    else
      why ->
        why = with {:error, text} <- why, do: text
        running(s, nil)
        warn(s, "#{short(hash)} not run: #{why}")
        run_from_disk(s, rest)
    end
  end

  # The bundle shipped with the kernel, taken into the store (once) so it
  # can be run and gone back to like any: `{state, hash}`.
  defp seeded(%{seed: nil} = s), do: {s, nil}

  defp seeded(s) do
    case Store.seed(s.store, s.seed) do
      {:ok, hash, mhash} ->
        {put_st(s, %{s.st | "manifests" => Map.put(s.st["manifests"], hash, mhash)}), hash}

      {:error, why} ->
        warn(s, "the bundle shipped with this kernel cannot be used: #{why}")
        {s, nil}
    end
  end

  # Shipped with the kernel, the seed is as good as the kernel: the
  # kernel's own program is what is on trial, if anything is. Run, it is
  # the good one, so a restart runs it from the store.
  defp took_seed(s, seed) do
    if s.running != nil and s.running == seed and s.st["good"] != seed,
      do:
        put_st(s, %{
          s.st
          | "good" => seed,
            "previous" => s.st["good"] || s.st["previous"]
        }),
      else: s
  end

  # Fetched and checked: switched to once the host says it may, or the
  # mothership says now.
  defp gate_switch(%{staged: hash} = s, now?) do
    if now? or idle?(s) do
      switch(%{s | staged: nil}, hash)
    else
      if s.said_waiting != hash, do: progress(s, {:waiting, hash})
      Process.send_after(self(), :idle_yet, @idle_ms)
      %{s | said_waiting: hash}
    end
  end

  defp idle?(%{idle: idle}) when is_function(idle, 0), do: safely(idle)

  defp idle?(s) do
    with hash when is_binary(hash) <- s.running,
         {:ok, manifest} <- Store.verify(s.store, hash, s.st["manifests"][hash]),
         mod when mod != nil <- Loader.entry(manifest),
         true <- function_exported?(mod, :idle?, 0) do
      safely(&mod.idle?/0)
    else
      _ -> true
    end
  end

  defp safely(fun) do
    fun.() == true
  rescue
    _ -> true
  catch
    _, _ -> true
  end

  # The trial is written down before anything changes, so a VM that dies
  # in it comes back to the bundle it had (`Store.boot/1`).
  defp switch(s, hash) do
    s = put_st(s, %{s.st | "trial" => %{"hash" => hash, "from" => s.running}})
    progress(s, {:loading, hash})

    try do
      if s.running, do: unmount(s, s.running)
      running(s, hash)

      with {:ok, manifest} <- Store.verify(s.store, hash, s.st["manifests"][hash]),
           :ok <- mount(s, hash, manifest) do
        Logger.info("#{s.log}: trying #{manifest["name"]} (#{short(hash)})")
        progress(s, {:trial, hash})
        %{s | running: hash, gate: Process.send_after(self(), {:gate, hash}, s.gate_ms)}
      else
        {:error, why} -> rollback(%{s | running: hash}, why, false)
      end
    rescue
      e -> rollback(%{s | running: hash}, "loading it raised #{inspect(e.__struct__)}", true)
    end
  end

  defp good(s, hash) do
    if s.gate, do: Process.cancel_timer(s.gate)
    previous = if s.st["good"] != hash, do: s.st["good"], else: s.st["previous"]
    keep = Enum.reject([hash, previous], &is_nil/1)

    s =
      put_st(%{s | gate: nil}, %{
        s.st
        | "good" => hash,
          "previous" => previous,
          "trial" => nil,
          "manifests" => Map.take(s.st["manifests"], keep)
      })

    Store.keep(s.store, keep)
    Logger.info("#{s.log}: #{short(hash)} was called good; it is the good one now")
    progress(s, {:good, hash})
    s
  end

  defp rollback(s, why, mounted?) do
    %{"hash" => hash, "from" => from} = s.st["trial"]
    if s.gate, do: Process.cancel_timer(s.gate)

    if mounted? do
      try do
        unmount(s, hash)
      rescue
        _ -> :ok
      end
    end

    s = put_st(%{s | gate: nil}, %{Store.refuse(s.st, hash, why) | "trial" => nil})
    running(s, nil)
    running = run_from_disk(s, [from])
    warn(s, "#{short(hash)} went back to #{short(running)}: #{why}")
    progress(s, {:rolled_back, hash, running, cut(why)})
    %{s | running: running, report: {:rolled_back, hash, cut(why)}}
  end

  defp mount(s, hash, manifest) do
    context = Map.put(s.context.(hash), :bundle, hash)
    Loader.mount(Store.dir(s.store, hash), manifest, context)
  end

  defp unmount(s, hash) do
    case Store.verify(s.store, hash, s.st["manifests"][hash]) do
      {:ok, manifest} -> Loader.unmount(Store.dir(s.store, hash), manifest)
      _ -> :ok
    end
  end

  defp running(s, hash) do
    Keel.put_running(hash)

    if s.env do
      if hash, do: System.put_env(s.env, hash), else: System.delete_env(s.env)
    end
  end

  # --- the conversation ---

  defp hello(%{up: false} = s), do: s

  defp hello(s) do
    node = self()
    peer = s.peer
    message = {:hello, s.about, s.running, state(s)}
    Task.start(fn -> send(node, {:answer, peer, Tether.call(peer, message, @hello_ms)}) end)
    s
  end

  defp state(%{report: {:rolled_back, _, _} = report}), do: report
  defp state(%{st: %{"trial" => %{}}}), do: :trial
  defp state(%{running: nil}), do: :first_boot
  defp state(_s), do: :good

  defp answered(s, {:ok, :keep}), do: %{s | report: nil}

  defp answered(s, {:ok, {kind, offer}}) when kind in [:run, :retry] do
    if Contract.offer?(offer),
      do: offered(%{s | report: nil}, offer, kind == :retry),
      else: say(s, "#{s.peer_name} offered something this kernel cannot read")
  end

  defp answered(s, {:ok, {:refused, reason}}) do
    reason = if Contract.refusal?(reason), do: reason, else: "no reason it could read"
    s = say(s, "#{s.peer_name} serves this kernel nothing this way: #{reason}")
    if length(ways(s)) > 1, do: dial(s, next(s)), else: s
  end

  defp answered(s, _other) do
    warn(s, "hello not answered")
    s
  end

  defp offered(s, %{"hash" => hash} = offer, retry?) do
    refused = s.st["refused"][hash]

    cond do
      hash == s.running or s.fetching == hash or s.st["trial"] != nil ->
        s

      hash == s.staged ->
        gate_switch(s, false)

      refused && !retry? ->
        refused(s, hash, :already_failed, refused)

      why = Keel.cannot_run(offer["needs"], s.about) ->
        refused(s, hash, :wrong_runtime, why)

      true ->
        s =
          if retry?,
            do: put_st(s, %{s.st | "refused" => Map.delete(s.st["refused"], hash)}),
            else: s

        fetch(%{s | staged: nil}, offer)
    end
  end

  defp fetch(s, %{"hash" => hash, "size" => size, "name" => name}) do
    node = self()
    peer = s.peer
    store = s.store
    Logger.info("#{s.log}: getting #{name} (#{short(hash)}), #{size} bytes")
    Store.mkdir_private!(Path.join(store, "downloads"))
    file = Store.download(store, hash)

    Task.start(fn ->
      ask = fn n ->
        case Tether.call(peer, {:part, hash, n}, @part_ms) do
          {:ok, {:part, ^n, bin}} when is_binary(bin) -> {:ok, bin}
          {:ok, {:part, _, _}} -> {:ok, :not_the_part}
          {:ok, :no_such_part} -> {:error, :gone}
          {:ok, _} -> {:ok, :not_a_part}
          {:error, reason} -> {:error, reason}
        end
      end

      told = fn {have, of} -> Tether.cast(peer, {:progress, {:fetching, hash, have, of}}) end

      result =
        try do
          case Transfer.take(ask, size, file, resume: true, told: told) do
            :ok ->
              Tether.cast(peer, {:progress, {:verifying, hash}})
              installed = Store.install(store, hash, file)
              if match?({:ok, _}, installed), do: File.rm(file)
              installed

            {:error, :bad, text} ->
              File.rm(file)
              {:error, :bad_bundle, text}

            {:error, _kind, text} ->
              {:error, text}
          end
        rescue
          e -> {:error, "fetching raised #{inspect(e.__struct__)}"}
        end

      send(node, {:fetched, hash, result})
    end)

    %{s | fetching: hash}
  end

  defp refused(s, hash, why, reason) do
    warn(s, "not running #{short(hash)}: #{reason}")
    progress(s, {:refused, hash, why, cut(reason)})
    s
  end

  defp progress(s, event) do
    try do
      s.on_event.(event)
    rescue
      _ -> :ok
    end

    if s.up and s.peer, do: Tether.cast(s.peer, {:progress, event})
  end

  # --- the ways to the mothership ---

  defp ways(s) do
    s.ways.(self())
  rescue
    _ -> []
  end

  # The way after the one tried last, round again from the first.
  defp next(s) do
    names = Enum.map(ways(s), &elem(&1, 0))

    case Enum.drop_while(names, &(&1 != s.way)) do
      [_, next | _] -> next
      _ -> List.first(names)
    end
  end

  defp dial(s, name) do
    s = stop(s)
    ways = ways(s)
    name = name || (List.first(ways) && elem(List.first(ways), 0))

    case List.keyfind(ways, name, 0) do
      nil ->
        if ways == [] and s.st != nil,
          do: s,
          else: say(%{s | since: now()}, "there is no way to #{s.peer_name}")

      {^name, opts} ->
        case connect(s, opts) do
          {:ok, peer} ->
            %{s | peer: peer, watch: Tether.watch(peer), way: name, up: false, since: now()}

          {:error, what} ->
            say(
              %{s | way: name, since: now()},
              "could not dial #{s.peer_name} (#{name}): #{what}"
            )
        end
    end
  end

  # A host's key goes into `socket:`, so nothing here may crash with its
  # options in a report: a bad option once printed a key's bytes. A
  # failure is said by its kind alone.
  defp connect(s, opts) do
    Tether.connect(
      opts ++
        [
          protocol: s.protocol,
          versions: Contract.versions(),
          handler: Keel.Node.Handler,
          hello: %{},
          assigns: %{node: self()},
          max_frame_bytes: Contract.max_frame_bytes()
        ]
    )
  rescue
    e -> {:error, inspect(e.__struct__)}
  catch
    kind, _ -> {:error, inspect(kind)}
  end

  defp stop(%{peer: nil} = s), do: s

  defp stop(s) do
    Tether.unwatch(s.watch)
    Process.unlink(s.peer)
    Process.exit(s.peer, :shutdown)
    %{s | peer: nil, watch: nil, up: false}
  end

  # The host gave no way yet (its node is not one of the mothership's
  # yet): nothing is waited for until it does, and then it is dialed at
  # once.
  defp first_way(%{peer: nil, way: nil} = s) do
    if ways(s) == [], do: %{s | since: now()}, else: dial(s, nil)
  end

  defp first_way(s), do: s

  # Refused by the mothership's authenticate: it does not know this node.
  # Tether keeps a dial's failure in `dial_error` until one succeeds, and
  # tells this refusal (`{:refused, :not_allowed}`, said by the far end in
  # the handshake) from a dial that failed on the way (a connection
  # refused or cut, a timeout, a TLS alert: anything that is not the
  # mothership's answer). Only the first is waited out: said once, the
  # link let go, and asked again after `unknown_ms`, on the same way.
  defp not_known(%{peer: peer, up: false} = s) when peer != nil do
    case Tether.info(peer) do
      {:ok, %{dial_error: {:refused, :not_allowed}}} ->
        if s.unknown == false, do: warn(s, safely_said(s))
        Process.send_after(self(), {:knock, s.way}, s.unknown_ms)
        %{stop(s) | unknown: :waiting, since: now()}

      _ ->
        s
    end
  end

  # A host that takes its ways away meanwhile (its node being made one of
  # the mothership's again) is dialed as soon as it gives one, as at first
  # (`first_way/1`), not when the wait is over.
  defp not_known(%{unknown: :waiting, peer: nil} = s) do
    if ways(s) == [], do: %{s | unknown: :asking, way: nil}, else: s
  end

  defp not_known(s), do: s

  defp safely_said(s) do
    case s.not_known.(s.unknown_ms) do
      text when is_binary(text) -> text
      _ -> not_known_words(s.peer_name, s.unknown_ms)
    end
  rescue
    _ -> not_known_words(s.peer_name, s.unknown_ms)
  end

  defp not_known_words(peer, ms),
    do: "#{peer} does not know this node, so it is not let in; asking again every #{every(ms)}"

  defp every(ms) when ms >= 60_000 and rem(ms, 60_000) == 0,
    do: if(ms == 60_000, do: "minute", else: "#{div(ms, 60_000)} minutes")

  defp every(ms) when ms >= 1_000, do: "#{div(ms, 1_000)} s"
  defp every(ms), do: "#{ms} ms"

  # Not up on one way for long enough: the next, if there is one. Not while
  # it waits to ask again as one not known.
  defp next_way(%{unknown: :waiting} = s), do: s

  defp next_way(%{up: false} = s) do
    if now() - s.since > s.switch_ms and ways(s) != [],
      do: dial(%{s | since: now()}, if(s.peer, do: next(s), else: s.way)),
      else: s
  end

  defp next_way(s), do: s

  defp waiting(%{unknown: :waiting} = s), do: s

  defp waiting(%{up: false} = s) do
    if now() - s.since > s.switch_ms and ways(s) != [],
      do: say(s, "waiting to hear from #{s.peer_name}; running #{short(s.running)} meanwhile"),
      else: s
  end

  defp waiting(s), do: s

  # Said once until the link is next up.
  defp say(s, text) do
    if MapSet.member?(s.said, text) do
      s
    else
      warn(s, text)
      %{s | said: MapSet.put(s.said, text)}
    end
  end

  defp warn(s, text), do: Logger.warning("#{s.log}: " <> text)

  defp put_st(s, st), do: %{s | st: Store.put_state(s.store, st)}
  defp words({:rolled_back, hash, why}), do: "went back from #{short(hash)}: #{why}"

  # A reason as the contract bounds it: text, at most 1 KB.
  defp cut(text) do
    text = if String.valid?(text), do: String.slice(text, 0, 200), else: "(not text)"
    if byte_size(text) <= 1_024, do: text, else: "(too long to say)"
  end

  defp short(nil), do: "nothing"
  defp short(hash), do: binary_part(hash, 0, 12)
  defp now, do: System.monotonic_time(:millisecond)
end

defmodule Keel.Node.Handler do
  @moduledoc false
  # What a mothership may say to a kernel (`Keel.Contract`). Anything else
  # is not understood, and dropped.
  @behaviour Tether.Handler
  import Keel.Contract, only: [hash: 1]

  @impl true
  def handle_cast({kind, hash}, peer) when kind in [:good, :now] and hash(hash) do
    if Keel.Contract.hash?(hash), do: send(peer.assigns.node, {kind, hash})
  end

  def handle_cast(:ask_again, peer), do: send(peer.assigns.node, :ask_again)
end
