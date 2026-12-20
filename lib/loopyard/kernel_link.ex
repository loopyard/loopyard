defmodule Loopyard.KernelLink do
  @moduledoc """
  The server's end of the kernel contract (`LoopyardKernel.Contract`): the
  link a machine's kernel keeps, to be told which bundle to run, to fetch
  it, and to say each step so the Machines pages can show it
  (`Loopyard.Kernels`).

  It is the machine link's twin (`Loopyard.RunnerLink`), with the same
  identity and the same checks: TLS 1.3 with this server's own key, a
  certificate from every kernel, the kernel holding the server to its pin
  inside the handshake (so a wrong server never sees the machine's
  certificate), and the machine's key looked up among the machines
  (`Machines.by_key/1`). Five seconds for TLS, hello and the key check.

    * **Directly**, one port above the machine link (`port/1`: the web
      port plus three). A Tether listener speaks one protocol, so the
      kernel's is a listener of its own; one port shared by ALPN would put
      a splicer in front of the machine link for every runner, and take
      away the per-address bound Tether keeps. Derived, as the machine
      link's is, so a server is still one number to remember.
    * **Through the relay** (`start_relayed/1`): the same listener on
      loopback, handed the connections whose TLS hello names
      `"loopyard.kernel"` by ALPN (`Loopyard.Remote`), exactly as the
      machine link is handed `"loopyard.wire"`. Nothing in the relay
      changes: it carries any sealed name by the hello. Let in only while
      remote access is paid for: asked at its hello, the kernel is told
      `{:refused, :needs_remote_access}` and served nothing.

  The runner a kernel runs opens its own link to the machine link, as
  every runner does; whether it reached this server is the kernel's
  health check (`Loopyard.Kernels`).
  """
  @behaviour Tether.Handler

  import LoopyardKernel.Contract

  alias Loopyard.{Bundle, Kernels, Machine, Machines, ServerKey}

  @handshake_ms 5_000
  @relayed_peers 64

  @doc "The kernel link's port for a server on `web_port`: one above the machine link."
  def port(web_port), do: Loopyard.RunnerLink.network_port(web_port) + 1

  @doc "Where the kernel link is listening on this server, or nil."
  def kernel_port, do: Application.get_env(:loopyard, :kernel_port)

  def child_spec({:network, ip, port}),
    do: %{id: __MODULE__, start: {__MODULE__, :start_network, [ip, port]}, type: :supervisor}

  @doc "The kernel link at `ip` and `port`, for kernels on other machines."
  def start_network(ip, port) do
    :ok = ServerKey.ensure!()

    Tether.Listener.start_link(
      [
        transport: :tls,
        ip: ip,
        port: port,
        socket: keys(ServerKey.certfile()),
        anyone: true,
        authenticate: fn hello, identity -> by_key(hello, identity, :direct) end,
        max_peers_per_address: 16,
        handshake_timeout: @handshake_ms
      ] ++ shared()
    )
    |> tap(fn
      {:ok, pid} -> Process.register(pid, __MODULE__.Network)
      _ -> :ok
    end)
  end

  @doc """
  The kernel link through the relay: on loopback, at a port of the
  system's choosing, for `Loopyard.Remote` to hand relayed kernels to.
  `certfile` is as for `Loopyard.RunnerLink.start_relayed/1`.
  """
  def start_relayed(certfile) do
    Tether.Listener.start_link(
      [
        transport: :tls,
        ip: {127, 0, 0, 1},
        port: 0,
        socket: keys(certfile) ++ [alpn_preferred_protocols: [protocol()]],
        anyone: true,
        authenticate: fn hello, identity -> by_key(hello, identity, :relayed) end,
        max_peers: @relayed_peers,
        handshake_timeout: @handshake_ms
      ] ++ shared()
    )
    |> tap(fn
      {:ok, pid} -> Process.register(pid, __MODULE__.Relayed)
      _ -> :ok
    end)
  end

  @doc "The direct listener, or nil."
  def network, do: Process.whereis(__MODULE__.Network)

  @doc "The relayed listener, or nil."
  def relayed, do: Process.whereis(__MODULE__.Relayed)

  # As the machine link's (`Loopyard.RunnerLink`): every kernel shows a
  # certificate or is refused in the handshake; TLS proves it holds the
  # key, and `by_key/3` says whose it is.
  defp keys(certfile) do
    [
      certfile: certfile,
      keyfile: ServerKey.keyfile(),
      verify: :verify_peer,
      fail_if_no_peer_cert: true,
      cacerts: [],
      verify_fun: {&Loopyard.RunnerLink.any_key/3, nil}
    ]
  end

  defp shared do
    [
      protocol: protocol(),
      versions: versions(),
      handler: __MODULE__,
      max_frame_bytes: max_frame_bytes()
    ]
  end

  defp by_key(hello, %{certificate: certificate}, via) when is_binary(certificate) do
    with true <- hello?(hello),
         %Machine{id: id, local: false} <- Machines.by_key(Loopyard.Pin.of_cert(certificate)) do
      {:ok, id, %{via: via}}
    else
      _ -> {:error, :unknown_machine}
    end
  rescue
    _ -> {:error, :unknown_machine}
  end

  defp by_key(_hello, _identity, _via), do: {:error, :unknown_machine}

  @doc """
  Tell a machine's kernel to run this server's bundle again, though it
  failed there before (`{:retry, offer}` at its next hello, asked now).
  """
  def retry(machine_id) do
    with %{hash: hash} <- Bundle.current(),
         %{pid: pid} when is_pid(pid) <- Kernels.get(machine_id) do
      :persistent_term.put({__MODULE__, :retry, machine_id}, hash)
      Tether.cast(pid, :ask_again)
    else
      _ -> {:error, :not_linked}
    end
  end

  # --- what a kernel says (`Tether.Handler`) ---

  @impl true
  def handle_call({:hello, about, running, state}, peer) when maybe_hash(running) do
    if about?(about) and state?(state) and (running == nil or hash?(running)),
      do: hello(peer, about, running, state),
      else: :not_understood
  end

  def handle_call({:part, hash, n}, peer) when hash(hash) and part(n) do
    with true <- served?(peer),
         %{hash: ^hash} = bundle <- Bundle.current(),
         bin when is_binary(bin) <- Bundle.part(bundle, n) do
      {:part, n, bin}
    else
      _ -> :no_such_part
    end
  end

  @impl true
  def handle_cast({:progress, event}, peer) do
    if event?(event), do: Kernels.progress(peer.id, event)
    :ok
  end

  defp hello(peer, about, running, state) do
    id = peer.id
    Kernels.checked_in(id, peer.pid, peer.assigns.via, about, running, state)
    bundle = Bundle.current()

    cond do
      not served?(peer) -> {:refused, :needs_remote_access}
      bundle == nil or bundle.hash == running -> :keep
      retried?(id, bundle.hash) -> {:retry, Bundle.offer(bundle)}
      true -> {:run, Bundle.offer(bundle)}
    end
  end

  # Through the relay only while remote access is paid for; directly, always.
  defp served?(%{assigns: %{via: :relayed}}), do: Loopyard.Remote.Paid.machines?()
  defp served?(_peer), do: true

  defp retried?(id, hash) do
    case :persistent_term.get({__MODULE__, :retry, id}, nil) do
      ^hash -> :persistent_term.erase({__MODULE__, :retry, id})
      _ -> false
    end
  end
end
