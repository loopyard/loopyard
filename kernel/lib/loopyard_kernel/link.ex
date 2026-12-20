defmodule LoopyardKernel.Link do
  @moduledoc """
  The kernel's link to its server (`LoopyardKernel.Contract`), and the
  state machine around the bundle it runs.

      start ── a trial left over? ── refuse it, go back to where it came from
        │
        ├── run good from disk, else previous, else nothing
        │   (no server needed: a machine on a train still runs)
        │
        └── dial ──up──> hello(about, running, state)
                           ├─ keep
                           └─ run H ── refused before? cannot run? ── say why
                                └─ fetch parts ─> verify ─> unpack ─> switch:
                                   trial written down, old unmounted, H mounted
                                   ├─ server says good H in time ──> good
                                   └─ mount fails, or no good in time ──>
                                      roll back to where it came from; H is
                                      refused until the server says retry

  It dials the server's kernel link directly (`LoopyardKernel.beside/1`)
  and through the relay when that does not come up, as the runner does,
  and says each step as it goes (`{:progress, event}`) so the server can
  show it. Nothing a bundle does while it is switched in may take the
  kernel down: what the kernel does with a bundle is caught and becomes a
  roll back.
  """

  use GenServer
  require Logger

  alias LoopyardKernel.{Contract, Loader, MachineKey, Store, Transfer}

  # How long one way to the server has to come up before the other is tried.
  @switch_ms 15_000
  # How long a bundle on trial has to reach the server before it is rolled back.
  @gate_ms 60_000
  @hello_ms 15_000
  @part_ms 30_000

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "The state machine's state, for a look from outside."
  def info, do: GenServer.call(__MODULE__, :info)

  @impl true
  def init(opts) do
    gate_ms =
      Keyword.get(opts, :gate_ms, Application.get_env(:loopyard_kernel, :gate_ms, @gate_ms))

    switch_ms = Keyword.get(opts, :switch_ms, @switch_ms)
    # So `terminate/2` runs, and takes the bundle out: a kernel link
    # started again in the same VM finds none still mounted.
    Process.flag(:trap_exit, true)
    {st, report} = Store.boot()
    if report, do: Logger.warning("kernel: #{words(report)}")

    s = %{
      st: st,
      running: nil,
      report: report,
      gate_ms: gate_ms,
      switch_ms: switch_ms,
      gate: nil,
      fetching: nil,
      peer: nil,
      watch: nil,
      up: false,
      way: nil,
      since: now(),
      said: MapSet.new()
    }

    # After `init/1` returns, never in it: starting the bundle's
    # applications needs the application controller, which is busy
    # starting the kernel's own until `init/1` returns (2026-12-20: the
    # kernel hung at its first start with a bundle on disk).
    {:ok, s, {:continue, :boot}}
  end

  @impl true
  def handle_continue(:boot, s) do
    s = %{s | running: run_from_disk(s, [s.st["good"], s.st["previous"]])}
    send(self(), :dial)
    Process.send_after(self(), :tick, 1_000)
    {:noreply, s}
  end

  @impl true
  def handle_call(:info, _from, s),
    do: {:reply, Map.take(s, [:st, :running, :report, :up, :way, :fetching]), s}

  @impl true
  def handle_info(:dial, s), do: {:noreply, dial(s, first_way(settings()))}

  def handle_info({:tether, ref, :up}, %{watch: ref} = s) do
    Logger.info(
      "kernel: linked to #{settings().server}#{if s.way == :relayed, do: " through the relay", else: ""}"
    )

    {:noreply, hello(%{s | up: true, said: MapSet.new()})}
  end

  def handle_info({:tether, ref, status}, %{watch: ref} = s) when status != :up,
    do: {:noreply, %{s | up: false, since: if(s.up, do: now(), else: s.since)}}

  def handle_info({:tether, _ref, _}, s), do: {:noreply, s}
  def handle_info({:EXIT, _pid, _reason}, s), do: {:noreply, s}

  def handle_info(:tick, s) do
    Process.send_after(self(), :tick, 1_000)
    {:noreply, s |> waiting() |> switch_way()}
  end

  def handle_info(:not_the_server, s),
    do:
      {:noreply,
       say(
         s,
         "what answered is not #{settings().server}: its key is not the one this machine holds"
       )}

  def handle_info(:ask_again, s), do: {:noreply, hello(s)}

  def handle_info({:answer, peer, reply}, %{peer: peer} = s), do: {:noreply, answered(s, reply)}
  def handle_info({:answer, _old, _reply}, s), do: {:noreply, s}

  def handle_info({:fetched, hash, result}, %{fetching: hash} = s) do
    s = %{s | fetching: nil}

    case result do
      {:ok, mhash} ->
        {:noreply, switch(s, hash, mhash)}

      {:error, kind, why} when kind in [:hash_mismatch, :bad_bundle] ->
        File.rm(Store.download(hash))
        s = put_st(s, Store.refuse(s.st, hash, why))
        {:noreply, refused(s, hash, :hash_mismatch, why)}

      {:error, why} ->
        Logger.warning(
          "kernel: fetching #{short(hash)} stopped: #{why}; it goes on from there when offered again"
        )

        {:noreply, s}
    end
  end

  def handle_info({:fetched, _, _}, s), do: {:noreply, s}

  def handle_info({:good, hash}, %{st: %{"trial" => %{"hash" => hash}}} = s),
    do: {:noreply, good(s, hash)}

  def handle_info({:good, _}, s), do: {:noreply, s}

  def handle_info({:gate, hash}, %{st: %{"trial" => %{"hash" => hash}}} = s),
    do:
      {:noreply,
       rollback(s, "it did not reach #{settings().server} within #{div(s.gate_ms, 1000)} s", true)}

  def handle_info({:gate, _}, s), do: {:noreply, s}

  @impl true
  def terminate(_reason, s) do
    if s.running, do: unmount(s, s.running)
    LoopyardKernel.put_running(nil)
  end

  # --- the bundle ---

  # The newest that verifies and starts, without asking anyone.
  defp run_from_disk(_s, []), do: nil
  defp run_from_disk(s, [nil | rest]), do: run_from_disk(s, rest)

  defp run_from_disk(s, [hash | rest]) do
    LoopyardKernel.put_running(hash)

    with {:ok, manifest} <- Store.verify(hash, s.st["manifests"][hash]),
         nil <- LoopyardKernel.cannot_run(manifest["needs"] || %{}),
         :ok <- mount(hash, manifest) do
      Logger.info("kernel: running #{manifest["name"]} (#{short(hash)}) from disk")
      hash
    else
      why ->
        why = with {:error, text} <- why, do: text
        LoopyardKernel.put_running(nil)
        Logger.warning("kernel: #{short(hash)} not run: #{why}")
        run_from_disk(s, rest)
    end
  end

  # The trial is written down before anything changes, so a VM that dies
  # in it comes back to the bundle it had (`Store.boot/0`).
  defp switch(s, hash, mhash) do
    trial = %{"hash" => hash, "from" => s.running}

    s =
      put_st(s, %{s.st | "trial" => trial, "manifests" => Map.put(s.st["manifests"], hash, mhash)})

    progress(s, {:loading, hash})

    try do
      if s.running, do: unmount(s, s.running)
      LoopyardKernel.put_running(hash)

      with {:ok, manifest} <- Store.verify(hash, mhash),
           :ok <- mount(hash, manifest) do
        Logger.info("kernel: trying #{manifest["name"]} (#{short(hash)})")
        progress(s, {:trial, hash})
        %{s | running: hash, gate: Process.send_after(self(), {:gate, hash}, s.gate_ms)}
      else
        {:error, why} -> rollback(%{s | running: hash}, why, false)
      end
    rescue
      e -> rollback(%{s | running: hash}, Exception.message(e), true)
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

    Store.keep(keep)
    Logger.info("kernel: #{short(hash)} reached #{settings().server}; it is the good one now")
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
    LoopyardKernel.put_running(nil)
    running = run_from_disk(s, [from])
    report = {:rolled_back, hash, why}
    Logger.warning("kernel: #{short(hash)} went back to #{short(running)}: #{why}")
    progress(s, {:rolled_back, hash, running, cut(why)})
    %{s | running: running, report: report}
  end

  defp mount(hash, manifest), do: Loader.mount(Store.dir(hash), manifest, context(hash))

  defp unmount(s, hash) do
    case Store.verify(hash, s.st["manifests"][hash]) do
      {:ok, manifest} -> Loader.unmount(Store.dir(hash), manifest)
      _ -> :ok
    end
  end

  # What a bundle is given as it enters: everything it needs to link to
  # the server as this machine, and nothing it must keep.
  defp context(hash) do
    set = settings()

    %{
      home: LoopyardKernel.home(),
      bundle: hash,
      machine: set.machine,
      server: set.server,
      pin: set.pin,
      key: MachineKey.ensure(LoopyardKernel.home()),
      link: set.link,
      relay: set.relay
    }
  end

  # --- the conversation ---

  defp hello(%{up: false} = s), do: s

  defp hello(s) do
    link = self()
    peer = s.peer
    message = {:hello, LoopyardKernel.about(), s.running, state(s)}
    Task.start(fn -> send(link, {:answer, peer, Tether.call(peer, message, @hello_ms)}) end)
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
      else: say(s, "#{settings().server} offered something this kernel cannot read")
  end

  defp answered(s, {:ok, {:refused, :needs_remote_access}}) do
    s = say(s, "#{settings().server} needs remote access for a machine through the relay")
    if s.way == :relayed and settings().link, do: dial(s, :direct), else: s
  end

  defp answered(s, other) do
    Logger.warning("kernel: hello not answered: #{inspect(other, limit: 4)}")
    s
  end

  defp offered(s, %{"hash" => hash} = offer, retry?) do
    refused = s.st["refused"][hash]

    cond do
      hash == s.running or s.fetching == hash or s.st["trial"] != nil ->
        s

      refused && !retry? ->
        refused(s, hash, :already_failed, refused)

      why = LoopyardKernel.cannot_run(offer["needs"]) ->
        refused(s, hash, :wrong_runtime, why)

      true ->
        s =
          if retry?,
            do: put_st(s, %{s.st | "refused" => Map.delete(s.st["refused"], hash)}),
            else: s

        fetch(s, offer)
    end
  end

  defp fetch(s, %{"hash" => hash, "size" => size, "name" => name}) do
    link = self()
    peer = s.peer
    Logger.info("kernel: getting #{name} (#{short(hash)}), #{size} bytes")

    Task.start(fn ->
      ask = &Tether.call(peer, {:part, hash, &1}, @part_ms)
      told = fn {have, of} -> Tether.cast(peer, {:progress, {:fetching, hash, have, of}}) end

      result =
        try do
          with :ok <- Transfer.fetch(ask, size, Store.download(hash), told) do
            Tether.cast(peer, {:progress, {:verifying, hash}})
            installed = Store.install(hash, Store.download(hash))
            if match?({:ok, _}, installed), do: File.rm(Store.download(hash))
            installed
          end
        rescue
          e -> {:error, Exception.message(e)}
        end

      send(link, {:fetched, hash, result})
    end)

    %{s | fetching: hash}
  end

  defp refused(s, hash, why, reason) do
    Logger.warning("kernel: not running #{short(hash)}: #{reason}")
    progress(s, {:refused, hash, why, cut(reason)})
    s
  end

  defp progress(%{up: true, peer: peer}, event), do: Tether.cast(peer, {:progress, event})
  defp progress(_s, _event), do: :ok

  # --- the way to the server ---

  defp settings, do: LoopyardKernel.settings()

  defp first_way(%{link: nil, relay: relay}) when relay != nil, do: :relayed
  defp first_way(_), do: :direct

  defp dial(s, way) do
    s = stop(s)
    set = settings()

    address =
      case way do
        :direct -> set.link && LoopyardKernel.beside(set.link)
        :relayed -> set.relay
      end

    cond do
      set.pin == nil ->
        say(s, "this machine holds no key for its server (#{LoopyardKernel.home()}/server-key)")

      address == nil ->
        say(
          s,
          "this machine has no address for its server (#{LoopyardKernel.home()}/kernel.json)"
        )

      true ->
        case connect(set, address, way) do
          {:ok, peer} ->
            %{s | peer: peer, watch: Tether.watch(peer), way: way, up: false, since: now()}

          {:error, what} ->
            say(%{s | since: now()}, "could not dial #{set.server}: #{what}")
        end
    end
  end

  # The machine's private key goes into `socket:`, so nothing here may
  # crash with its arguments in a report: a bad option once printed the
  # key's bytes in the spike, and again on the first real start of this
  # kernel (2026-12-20, a scratch key). A failure is said by its kind alone.
  defp connect(set, {host, port}, way) do
    link = self()
    alpn = if way == :relayed, do: [alpn_advertised_protocols: [Contract.protocol()]], else: []

    Tether.connect(
      transport: :tls,
      host: host,
      port: port,
      # Both ends' keys are checked where Tether cannot see: the server's
      # pin here, inside the handshake; this machine's key by the server.
      anyone: true,
      socket:
        [certs_keys: MachineKey.certs_keys(MachineKey.ensure(LoopyardKernel.home()))] ++
          Loopyard.Pin.held_to(set.pin, fn -> send(link, :not_the_server) end) ++ alpn,
      protocol: Contract.protocol(),
      versions: Contract.versions(),
      handler: LoopyardKernel.Link.Handler,
      hello: %{},
      assigns: %{link: link},
      max_frame_bytes: Contract.max_frame_bytes(),
      backoff_ms: {500, 5_000}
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

  # Not up on one way for long enough: the other, if there is one.
  defp switch_way(%{up: false, peer: peer} = s) when peer != nil do
    set = settings()

    if now() - s.since > s.switch_ms and set.link != nil and set.relay != nil,
      do: dial(s, if(s.way == :direct, do: :relayed, else: :direct)),
      else: s
  end

  defp switch_way(%{peer: nil} = s) do
    if now() - s.since > s.switch_ms,
      do: dial(%{s | since: now()}, first_way(settings())),
      else: s
  end

  defp switch_way(s), do: s

  defp waiting(%{up: false} = s) do
    if now() - s.since > s.switch_ms,
      do:
        say(s, "waiting to hear from #{settings().server}; running #{short(s.running)} meanwhile"),
      else: s
  end

  defp waiting(s), do: s

  # Said once until the link is next up.
  defp say(s, text) do
    if MapSet.member?(s.said, text) do
      s
    else
      Logger.warning("kernel: " <> text)
      %{s | said: MapSet.put(s.said, text)}
    end
  end

  defp put_st(s, st), do: %{s | st: Store.put_state(st)}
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

defmodule LoopyardKernel.Link.Handler do
  @moduledoc false
  # What a server may say to a kernel (`LoopyardKernel.Contract`). Anything
  # else is not understood, and dropped.
  @behaviour Tether.Handler
  import LoopyardKernel.Contract, only: [hash: 1]

  @impl true
  def handle_cast({:good, hash}, peer) when hash(hash) do
    if LoopyardKernel.Contract.hash?(hash), do: send(peer.assigns.link, {:good, hash})
  end

  def handle_cast(:ask_again, peer), do: send(peer.assigns.link, :ask_again)
end
