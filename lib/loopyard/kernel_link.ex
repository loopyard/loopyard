defmodule Loopyard.KernelLink do
  @moduledoc """
  The server's end of the kernel link: Loopyard's choices for a
  `Keel.Mothership`. A machine's kernel keeps this link to be told which
  bundle to run, to fetch it, and to say each step so the Machines pages
  can show it (`Loopyard.Kernels`).

  It is the machine link's twin (`Loopyard.RunnerLink`), with the same
  identity and the same checks: TLS 1.3 with this server's own key, a
  certificate from every kernel, the kernel holding the server to its pin
  inside the handshake (so a wrong server never sees the machine's
  certificate), and the machine's key looked up among the machines
  (`Machines.by_key/1`). Five seconds for TLS, hello and the key check.

    * **Directly**, one port above the machine link (`port/1`: the web
      port plus three). A Tether listener holds its own socket and speaks
      one protocol, and has no way to be handed a connection another
      accepted: sharing the machine link's port by ALPN would need a
      process splicing every runner's bytes through loopback, and every
      runner would then come from 127.0.0.1, losing the per-address bound.
    * **Through the relay** (`start_relayed/1`): the same listener on
      loopback, handed the connections whose TLS hello names
      `"loopyard.kernel"` by ALPN (`Loopyard.Remote`), exactly as the
      machine link is handed `"loopyard.wire"`. Nothing in the relay
      changes. Served only while remote access is paid for: asked at its
      hello, the kernel is refused and tries its direct way.

  What is offered: this server's bundle (`Loopyard.Bundle.current/0`), to
  every machine but the server's own (whose runner runs the bundle in the
  program, the same one), and to each only once its turn has come in the
  pass over the machines (`Loopyard.Updates.may_take?/1`): after a deploy
  the server's own machine takes the new runner code first and shows it
  works, then each machine in turn, so a bad bundle meets one machine.
  """

  use Loopyard.StateVersion, version: 1, keys: [:via], handler: true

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
      Keel.Mothership.listener(
        [
          transport: :tls,
          ip: ip,
          port: port,
          socket: keys(ServerKey.certfile()),
          anyone: true,
          max_peers_per_address: 16,
          handshake_timeout: @handshake_ms
        ],
        keel(:direct)
      )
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
      Keel.Mothership.listener(
        [
          transport: :tls,
          ip: {127, 0, 0, 1},
          port: 0,
          socket: keys(certfile) ++ [alpn_preferred_protocols: [LoopyardLink.protocol()]],
          anyone: true,
          max_peers: @relayed_peers,
          handshake_timeout: @handshake_ms
        ],
        keel(:relayed)
      )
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

  defp keel(via) do
    [
      protocol: LoopyardLink.protocol(),
      book: Kernels,
      authenticate: if(via == :direct, do: &__MODULE__.direct/2, else: &__MODULE__.relayed/2),
      # Only once the pass over the machines has reached this one
      # (`Loopyard.Updates.may_take?/1`): until then it keeps what it
      # runs, and is served no part.
      offer: &__MODULE__.offer/1,
      served?: &__MODULE__.served?/1
    ]
  end

  # As the machine link's (`Loopyard.RunnerLink`): every kernel shows a
  # certificate or is refused in the handshake; TLS proves it holds the
  # key, and `by_key/2` says whose it is.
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

  # Kept by Tether and Keel for as long as they listen, so they are named
  # (`Loopyard.RunnerLink`).
  @doc false
  def direct(_hello, identity), do: by_key(identity, :direct)
  @doc false
  def relayed(_hello, identity), do: by_key(identity, :relayed)
  @doc false
  def offer(peer), do: if(Loopyard.Updates.may_take?(peer.id), do: Bundle.current())

  defp by_key(%{certificate: certificate}, via) when is_binary(certificate) do
    case Machines.by_key(Loopyard.Pin.of_cert(certificate)) do
      %Machine{id: id, local: false} -> {:ok, id, %{via: via}}
      _ -> {:error, :unknown_machine}
    end
  rescue
    _ -> {:error, :unknown_machine}
  end

  defp by_key(_identity, _via), do: {:error, :unknown_machine}

  # Through the relay only while remote access is paid for; directly, always.
  @doc false
  def served?(%{assigns: %{via: :relayed}}) do
    if Loopyard.Remote.Paid.machines?(), do: true, else: {:refused, "remote access is off"}
  end

  def served?(_peer), do: true

  @doc """
  Offer a machine's kernel this server's bundle again, though it failed
  there before (Try again).
  """
  def retry(machine_id) do
    case Bundle.current() do
      %{hash: hash} -> Keel.Mothership.retry(Kernels, machine_id, hash)
      _ -> {:error, :no_bundle}
    end
  end

  @doc """
  Ask a machine's kernel to say hello again, to be offered what it may
  take now (its turn in the pass has come): it fetches it, and switches
  when nothing there would be cut.
  """
  def offer_again(machine_id), do: Keel.Mothership.ask_again(Kernels, machine_id)

  @doc """
  Have a machine's kernel run this server's bundle now, cutting what no
  keeper holds. One that has fetched it and waits is told to switch; one
  that has not is offered it first (a kernel does nothing with "now" for a
  bundle it does not have), and is told again once it waits
  (`Loopyard.Updates` looks).
  """
  def now(machine_id) do
    case {Bundle.current(), Kernels.get(machine_id)} do
      {%{hash: hash}, %{step: {:waiting, hash}}} ->
        Keel.Mothership.now(Kernels, machine_id, hash)

      {%{}, _} ->
        offer_again(machine_id)

      _ ->
        {:error, :no_bundle}
    end
  end
end
