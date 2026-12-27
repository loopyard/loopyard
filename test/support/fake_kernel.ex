defmodule Loopyard.FakeKernel do
  @moduledoc """
  For tests: a machine's kernel reduced to its link, speaking the kernel
  contract (`Keel.Contract`) to the server's real listener
  (`Loopyard.KernelLink`) over TLS 1.3, held to the server's key and
  showing a machine's, as the real one does. What the server casts to it
  is sent to `owner` as `{:kernel, message}`.
  """
  @behaviour Tether.Handler

  alias Keel.Contract

  @doc "Dial `{host, port}` with `key` (`%{certificate:, key:}`): the peer, once it is up or refused."
  def dial({host, port}, key, opts \\ []) do
    {:ok, peer} =
      Tether.connect(
        transport: :tls,
        host: host,
        port: port,
        anyone: true,
        socket:
          [certs_keys: LoopyardLink.MachineKey.certs_keys(key)] ++
            Loopyard.Pin.held_to(Keyword.get(opts, :pin, Loopyard.ServerKey.pin())) ++
            Keyword.get(opts, :socket, []),
        protocol: LoopyardLink.protocol(),
        versions: Contract.versions(),
        handler: __MODULE__,
        hello: Keyword.get(opts, :hello, %{}),
        assigns: %{owner: Keyword.get(opts, :owner, self())},
        max_frame_bytes: Contract.max_frame_bytes(),
        backoff_ms: {100, 500}
      )

    peer
  end

  @doc "Wait for `peer` to be up: true, or false after `ms`."
  def up?(peer, ms \\ 10_000) do
    ref = Tether.watch(peer)

    receive_up(ref, System.monotonic_time(:millisecond) + ms)
    |> tap(fn _ -> Tether.unwatch(ref) end)
  end

  defp receive_up(ref, until) do
    receive do
      {:tether, ^ref, :up} -> true
      {:tether, ^ref, _} -> receive_up(ref, until)
    after
      max(until - System.monotonic_time(:millisecond), 0) -> false
    end
  end

  @doc "Say hello as a kernel would: its about, what it runs, how it got there."
  def hello(peer, running \\ nil, state \\ :first_boot),
    do: Tether.call(peer, {:hello, LoopyardKernel.about(), running, state}, 10_000)

  @doc "Fetch every part of the first layer of `offer`: the bytes."
  def fetch(peer, %{"layers" => [%{"hash" => hash, "parts" => parts} | _]}) do
    for n <- 0..(parts - 1), into: <<>> do
      {:ok, {:part, ^n, bin}} = Tether.call(peer, {:part, hash, n}, 10_000)
      bin
    end
  end

  @impl true
  def handle_cast(message, peer), do: send(peer.assigns.owner, {:kernel, message})
end
