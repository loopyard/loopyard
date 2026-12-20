defmodule LoopyardKernel.TestServer do
  @moduledoc false
  # A stand-in for the server's end of the kernel contract, on TLS 1.3 with
  # a key of its own: it answers hello as the test says (`answer/1`), serves
  # the parts of the bundle file it offers, and tells the test every
  # message a kernel sends (`{:hello, pid, ...}`, `{:part, n}`,
  # `{:progress, pid, event}`). One at a time: the tests are not async.
  @behaviour Tether.Handler

  alias LoopyardKernel.Contract

  @doc "Start it for `owner`: `%{listener:, port:, pin:}`."
  def start(owner) do
    root = Tether.Authority.new("test server")
    id = Tether.Authority.issue(root, "test server", :server, days: :never)
    :persistent_term.put({__MODULE__, :owner}, owner)
    answer(:keep)

    {:ok, listener} =
      Tether.Listener.start_link(
        transport: :tls,
        ip: {127, 0, 0, 1},
        port: 0,
        socket: [
          certs_keys: [%{cert: id.certificate, key: {:ECPrivateKey, id.key}}],
          verify: :verify_peer,
          fail_if_no_peer_cert: true,
          cacerts: [],
          verify_fun: {fn _, _, s -> {:valid, s} end, nil}
        ],
        anyone: true,
        authenticate: fn hello, %{certificate: c} ->
          if Contract.hello?(hello), do: {:ok, Loopyard.Pin.of_cert(c)}, else: {:error, :no}
        end,
        protocol: Contract.protocol(),
        versions: Contract.versions(),
        handler: __MODULE__,
        max_frame_bytes: Contract.max_frame_bytes()
      )

    Process.unlink(listener)

    %{
      listener: listener,
      port: Tether.Listener.port(listener),
      pin: Loopyard.Pin.of_cert(id.certificate)
    }
  end

  @doc "What hello is answered: `:keep`, or `{:run | :retry, offer, file}`."
  def answer(answer), do: :persistent_term.put({__MODULE__, :answer}, answer)

  @impl true
  def handle_call({:hello, about, running, state}, peer) do
    send(owner(), {:hello, peer.pid, about, running, state})

    case :persistent_term.get({__MODULE__, :answer}) do
      {kind, offer, _file} -> {kind, offer}
      other -> other
    end
  end

  def handle_call({:part, hash, n}, _peer) do
    send(owner(), {:part, n})

    with {_kind, %{"hash" => ^hash}, file} <- :persistent_term.get({__MODULE__, :answer}),
         {:ok, io} <- File.open(file, [:read, :binary]),
         {:ok, bin} <- :file.pread(io, n * Contract.part_bytes(), Contract.part_bytes()) do
      File.close(io)
      {:part, n, bin}
    else
      _ -> :no_such_part
    end
  end

  @impl true
  def handle_cast({:progress, event}, peer), do: send(owner(), {:progress, peer.pid, event})

  defp owner, do: :persistent_term.get({__MODULE__, :owner})
end
