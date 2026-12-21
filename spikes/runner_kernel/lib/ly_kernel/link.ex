defmodule LyKernel.Link do
  @moduledoc """
  The kernel contract, `"loopyard.kernel"` version 1, over Tether, and the
  state machine around the bundle.

      boot ── trial left over? ──> roll it back (the VM died mid-trial)
        │
        ├── mount good (verified on disk), else previous, else nothing
        │   (no server needed: a machine on a train still runs)
        └── dial ──up──> call {:hello, runtime, running, report}
                           ├─ :keep
                           └─ {:run, offer} ── refused before? / cannot run? ─> say why
                                 └─ fetch parts ─> verify ─> install ─> switch:
                                    trial saved, old unmounted, new mounted
                                    ├─ server casts {:good, hash} within T ─> good
                                    └─ mount fails / no {:good} in T ─> roll back,
                                       refuse that hash until the server says {:retry, hash}

  Messages, all plain data. Kernel to server: calls `{:hello, runtime,
  running, report}` and `{:part, hash, n}`, cast `{:status, map}`. Server to
  kernel: casts `{:good, hash}`, `:ask_again`, `{:retry, hash}`.
  """

  use GenServer
  require Logger
  alias LyKernel.{Loader, Store}

  @part_timeout 30_000

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "For a look from outside: the state machine's state."
  def info, do: GenServer.call(__MODULE__, :info)

  @impl true
  def init(opts) do
    gate = Keyword.get(opts, :gate_ms, String.to_integer(System.get_env("LYK_GATE_MS", "20000")))
    st = Store.state()

    {st, report} =
      case st.trial do
        nil ->
          {st, nil}

        %{hash: h} ->
          reason = "the machine stopped during the trial"

          {Store.put_state(%{st | trial: nil, refused: Map.put(st.refused, h, reason)}),
           %{"state" => "rolled_back", "from" => h, "reason" => reason}}
      end

    running = boot([st.good, st.previous], st)
    {:ok, peer} = connect()

    {:ok,
     %{
       st: st,
       running: running,
       report: report,
       gate_ms: gate,
       peer: peer,
       watch: Tether.watch(peer),
       fetching: nil
     }}
  end

  # The newest bundle that verifies and starts, without asking anyone.
  defp boot([], _st), do: nil
  defp boot([nil | rest], st), do: boot(rest, st)

  defp boot([hash | rest], st) do
    # Said before it starts, so the bundle's own hello can name itself.
    LyKernel.put_running(hash)

    with {:ok, manifest} <- Store.verify(hash, st.manifests[hash]),
         :ok <- Loader.mount(Store.dir(hash), manifest) do
      Logger.info("kernel: running bundle #{short(hash)} (#{manifest["name"]}) from disk")
      hash
    else
      {:error, why} ->
        LyKernel.put_running(nil)
        Logger.warning("kernel: bundle #{short(hash)} not run: #{why}")
        boot(rest, st)
    end
  end

  defp connect do
    {host, port} = LyKernel.server()

    Tether.connect(
      transport: :tls,
      host: host,
      port: port,
      anyone: true,
      socket: [certs_keys: LyKernel.Key.certs_keys()] ++ LyKernel.Key.held_to(),
      protocol: LyKernel.protocol(),
      versions: [LyKernel.contract()],
      handler: LyKernel.Link.Handler,
      hello: %{"machine" => LyKernel.machine(), "kernel" => LyKernel.contract()},
      assigns: %{link: self()},
      backoff_ms: {500, 5_000}
    )
  end

  @impl true
  def handle_call(:info, _from, s), do: {:reply, Map.take(s, [:st, :running, :report]), s}

  @impl true
  def handle_info({:tether, ref, :up}, %{watch: ref} = s), do: {:noreply, hello(s)}
  def handle_info({:tether, _ref, _}, s), do: {:noreply, s}

  def handle_info(:ask_again, s), do: {:noreply, hello(s)}

  def handle_info({:retry, hash}, s),
    do: {:noreply, hello(put_st(s, %{s.st | refused: Map.delete(s.st.refused, hash)}))}

  # Nothing a bundle does while it is switched in may take the kernel down.
  def handle_info({:fetched, hash, {:ok, mhash}}, s) do
    {:noreply, switch(%{s | fetching: nil}, hash, mhash)}
  rescue
    e -> {:noreply, rollback(%{s | fetching: nil, st: Store.state()}, Exception.message(e))}
  end

  def handle_info({:fetched, hash, {:error, why}}, s) do
    status(s, %{"state" => "fetch_failed", "bundle" => hash, "reason" => why})
    {:noreply, %{s | fetching: nil}}
  end

  def handle_info({:good, hash}, %{st: %{trial: %{hash: hash}}} = s) do
    st = s.st

    st = %{
      st
      | previous: st.good,
        good: hash,
        trial: nil,
        manifests: Map.take(st.manifests, [hash, st.good])
    }

    Store.keep(Enum.reject([hash, st.previous], &is_nil/1))
    s = put_st(s, st)

    Logger.info(
      "kernel: bundle #{short(hash)} acknowledged by the server; it is the good one now"
    )

    status(s, %{"state" => "good", "bundle" => hash})
    {:noreply, s}
  end

  def handle_info({:good, _}, s), do: {:noreply, s}

  def handle_info({:gate, hash}, %{st: %{trial: %{hash: hash}}} = s),
    do: {:noreply, rollback(s, "the server did not acknowledge it within #{s.gate_ms} ms")}

  def handle_info({:gate, _}, s), do: {:noreply, s}

  defp hello(s) do
    case Tether.call(s.peer, {:hello, LyKernel.runtime(), s.running, s.report}, 10_000) do
      {:ok, :keep} -> %{s | report: nil}
      {:ok, {:run, %{"hash" => h}}} when h == s.running -> %{s | report: nil}
      {:ok, {:run, offer}} when is_map(offer) -> offered(%{s | report: nil}, offer)
      other -> Logger.warning("kernel: hello not answered: #{inspect(other)}") && s
    end
  end

  defp offered(s, %{"hash" => hash, "size" => size, "part" => part, "needs" => needs})
       when is_binary(hash) and is_integer(size) and is_integer(part) and part > 0 do
    cond do
      why = s.st.refused[hash] ->
        status(s, %{"state" => "refusing", "bundle" => hash, "reason" => why})
        s

      why = LyKernel.cannot_run(needs) ->
        status(s, %{"state" => "cannot_run", "bundle" => hash, "reason" => why})
        s

      s.fetching == hash ->
        s

      true ->
        link = self()
        peer = s.peer

        Task.start(fn ->
          result =
            try do
              fetch(peer, hash, size, part)
            rescue
              e -> {:error, Exception.message(e)}
            end

          send(link, {:fetched, hash, result})
        end)

        status(s, %{"state" => "fetching", "bundle" => hash})
        %{s | fetching: hash}
    end
  end

  # Pulled a part at a time: the kernel asks for the next only when it has
  # the last, so it never holds more than one part in flight, and Tether's
  # 1 MB frame limit is never near. Parts are appended to a file named by
  # the hash, so a fetch cut off by a dropped connection goes on from the
  # last whole part when the server offers the same bundle again. The hash
  # over the whole is the check; a part is only bytes.
  defp fetch(peer, hash, size, part) do
    count = div(size + part - 1, part)
    file = Path.join([LyKernel.home(), "downloads", hash])
    File.mkdir_p!(Path.dirname(file))
    have = min(div(file_size(file), part), count)
    started = System.monotonic_time(:millisecond)
    {:ok, io} = File.open(file, [:read, :write, :binary])
    {:ok, _} = :file.position(io, have * part)
    :ok = :file.truncate(io)
    if have > 0, do: Logger.info("kernel: resuming #{short(hash)} at part #{have} of #{count}")

    result =
      Enum.reduce_while(have..(count - 1)//1, :ok, fn n, :ok ->
        case Tether.call(peer, {:part, hash, n}, @part_timeout) do
          {:ok, {:part, bin}} when is_binary(bin) -> {:cont, IO.binwrite(io, bin)}
          other -> {:halt, {:error, "part #{n} of #{count}: #{inspect(other)}"}}
        end
      end)

    File.close(io)

    with :ok <- result do
      ms = System.monotonic_time(:millisecond) - started
      installed = Store.install(hash, File.read!(file))
      File.rm(file)

      Logger.info(
        "kernel: fetched #{short(hash)}, #{size} bytes in #{count - have} parts, in #{ms} ms; " <>
          "hash checked and unpacked in #{System.monotonic_time(:millisecond) - started - ms} ms"
      )

      installed
    end
  end

  defp file_size(file) do
    case File.stat(file) do
      {:ok, %{size: size}} -> size
      _ -> 0
    end
  end

  # The trial is written down before anything changes, so a VM that dies
  # in it comes back to the bundle it had (see `init/1`).
  defp switch(s, hash, mhash) do
    st = %{
      s.st
      | trial: %{hash: hash, from: s.running},
        manifests: Map.put(s.st.manifests, hash, mhash)
    }

    s = put_st(s, st)
    old = s.running

    if old, do: Loader.unmount(Store.dir(old), manifest!(s, old))

    LyKernel.put_running(hash)

    with {:ok, manifest} <- Store.verify(hash, mhash),
         :ok <- Loader.mount(Store.dir(hash), manifest) do
      Process.send_after(self(), {:gate, hash}, s.gate_ms)
      Logger.info("kernel: trying bundle #{short(hash)} (#{manifest["name"]})")
      status(s, %{"state" => "trying", "bundle" => hash})
      %{s | running: hash}
    else
      {:error, why} -> rollback(%{s | running: hash}, why, mounted: false)
    end
  end

  defp rollback(s, why, opts \\ []) do
    %{hash: hash, from: from} = s.st.trial
    if Keyword.get(opts, :mounted, true), do: Loader.unmount(Store.dir(hash), manifest!(s, hash))

    st = %{s.st | trial: nil, refused: Map.put(s.st.refused, hash, why)}
    s = put_st(%{s | running: nil}, st)
    running = boot([from], st)
    LyKernel.put_running(running)
    Logger.warning("kernel: bundle #{short(hash)} rolled back to #{short(running)}: #{why}")

    status(s, %{
      "state" => "rolled_back",
      "from" => hash,
      "bundle" => running,
      "reason" => why
    })

    %{s | running: running}
  end

  defp manifest!(s, hash) do
    {:ok, manifest} = Store.verify(hash, s.st.manifests[hash])
    manifest
  end

  defp status(s, map), do: Tether.cast(s.peer, {:status, map})
  defp put_st(s, st), do: %{s | st: Store.put_state(st)}
  defp short(nil), do: "none"
  defp short(hash), do: binary_part(hash, 0, 12)
end

defmodule LyKernel.Link.Handler do
  @moduledoc false
  # What the server may say to a kernel. Everything else is not understood.
  @behaviour Tether.Handler

  @impl true
  def handle_cast({:good, hash}, peer) when is_binary(hash) and byte_size(hash) == 64,
    do: send(peer.assigns.link, {:good, hash})

  def handle_cast(:ask_again, peer), do: send(peer.assigns.link, :ask_again)

  def handle_cast({:retry, hash}, peer) when is_binary(hash) and byte_size(hash) == 64,
    do: send(peer.assigns.link, {:retry, hash})

  @impl true
  def handle_call(:ping, _peer), do: :pong
end
