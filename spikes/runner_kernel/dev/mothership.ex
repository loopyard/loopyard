defmodule LyKernel.Dev.Mothership do
  @moduledoc """
  A throwaway server for the spike: the kernel contract on `port`, the
  demo runner's contract ("demo.wire") on `port + 1`, both Tether over
  TLS 1.3 with a self-signed key the kernel holds to its pin.

  Its folder (`MS_HOME`) holds `server.pem`, `pin`, `bundles/` and `wanted`
  (the bundle hash it offers; edit it to offer another), and `ack` (write
  `off` to stop acknowledging bundles, for the gate's timeout).
  """

  def main do
    home = System.fetch_env!("MS_HOME")
    port = String.to_integer(System.get_env("MS_PORT", "5711"))
    id = identity(home)
    File.write!(Path.join(home, "pin"), LyKernel.Key.of_cert(id.certificate))
    :persistent_term.put(:ms_home, home)

    socket = [
      certs_keys: [%{cert: id.certificate, key: {:ECPrivateKey, id.key}}],
      verify: :verify_peer,
      fail_if_no_peer_cert: true,
      cacerts: [],
      verify_fun: {fn _, _, s -> {:valid, s} end, nil}
    ]

    auth = fn
      %{"machine" => m}, %{certificate: c} when is_binary(m) and byte_size(m) < 64 ->
        log("#{m} came in with key #{LyKernel.Key.of_cert(c) |> String.slice(-8, 8)}")
        {:ok, m}

      _, _ ->
        {:error, :unknown_machine}
    end

    common = [transport: :tls, ip: {127, 0, 0, 1}, socket: socket, anyone: true]

    {:ok, _} =
      Tether.Listener.start_link(
        common ++
          [
            name: :kernels,
            authenticate: auth,
            port: port,
            protocol: "loopyard.kernel",
            versions: [1],
            handler: __MODULE__.Kernels
          ]
      )

    {:ok, _} =
      Tether.Listener.start_link(
        common ++
          [
            name: :runners,
            port: port + 1,
            protocol: "demo.wire",
            versions: [1],
            handler: __MODULE__.Wire,
            authenticate: fn hello, identity ->
              with {:ok, m} <- auth.(hello, identity) do
                spawn(fn ->
                  Process.sleep(300)
                  __MODULE__.Wire.attached(m, hello["bundle"])
                end)

                {:ok, m}
              end
            end
          ]
      )

    log("listening on #{port} (kernel) and #{port + 1} (runner)")
    watch_wanted(read("wanted") || :none)
  end

  # A new `wanted` is said to every kernel, which asks again (`:ask_again`).
  defp watch_wanted(last) do
    now = read("wanted") || :none

    if now != last do
      log("now offering #{now}")
      Tether.broadcast(:kernels, :ask_again)
    end

    Process.sleep(500)
    watch_wanted(now)
  end

  def log(text) do
    line = "#{Time.utc_now() |> Time.truncate(:millisecond)} mothership: #{text}"
    IO.puts(line)
    File.write!(Path.join(home(), "events.log"), line <> "\n", [:append])
  end

  def home, do: :persistent_term.get(:ms_home)

  def read(name),
    do:
      File.read(Path.join(home(), name))
      |> then(fn
        {:ok, t} -> String.trim(t)
        _ -> nil
      end)

  def bundle(hash), do: Path.join([home(), "bundles", hash <> ".bundle"])

  defp identity(home) do
    file = Path.join(home, "server.pem")

    case File.read(file) do
      {:ok, pem} ->
        {:ok, id} = Tether.Authority.from_pem(pem)
        id

      _ ->
        root = Tether.Authority.new("spike mothership")
        id = Tether.Authority.issue(root, "spike mothership", :server, days: :never)
        File.write!(file, Tether.Authority.to_pem(id))
        id
    end
  end

  defmodule Kernels do
    @moduledoc false
    # The server's side of the kernel contract. It checks every field, as
    # `Loopyard.RunnerLink` does for the runner's contract.
    @behaviour Tether.Handler
    alias LyKernel.Dev.Mothership, as: M
    @part 262_144

    @impl true
    def handle_call({:hello, runtime, running, report}, peer)
        when is_map(runtime) and (is_nil(running) or byte_size(running) == 64) do
      M.log(
        "#{peer.id} hello: running #{short(running)} on OTP #{runtime["otp"]}, Elixir #{runtime["elixir"]}, report #{inspect(report)}"
      )

      case M.read("wanted") do
        nil -> :keep
        ^running -> :keep
        hash -> offer(hash)
      end
    end

    def handle_call({:part, hash, n}, _peer)
        when byte_size(hash) == 64 and is_integer(n) and n >= 0 do
      # A slow link, for cutting a transfer in the middle.
      if d = System.get_env("MS_PART_DELAY_MS"), do: Process.sleep(String.to_integer(d))

      with true <- String.match?(hash, ~r/^[0-9a-f]{64}$/),
           {:ok, f} <- File.open(M.bundle(hash), [:read, :binary]),
           {:ok, bin} <- :file.pread(f, n * @part, @part) do
        File.close(f)
        {:part, bin}
      else
        _ -> :no_such_part
      end
    end

    defp offer(hash) do
      bin = File.read!(M.bundle(hash))
      {:ok, files} = :erl_tar.extract({:binary, bin}, [:memory, :compressed])
      manifest = JSON.decode!(List.keyfind(files, ~c"manifest.json", 0) |> elem(1))

      {:run,
       %{
         "hash" => hash,
         "size" => byte_size(bin),
         "part" => @part,
         "name" => manifest["name"],
         "needs" => manifest["needs"]
       }}
    end

    @impl true
    def handle_cast({:status, map}, peer) when is_map(map),
      do: M.log("#{peer.id} status: #{inspect(map)}")

    defp short(nil), do: "nothing"
    defp short(h), do: binary_part(h, 0, 12)
  end

  defmodule Wire do
    @moduledoc false
    # The runner's contract. A bundle that attached and said hello is
    # acknowledged to the kernel of the same machine: the health gate.
    @behaviour Tether.Handler
    alias LyKernel.Dev.Mothership, as: M

    @impl true
    def handle_cast(_msg, _peer), do: :ok

    @impl true
    def handle_call(_msg, _peer), do: :ok

    def attached(id, hash) do
      M.log("#{id} runner attached, bundle #{inspect(hash && binary_part(hash, 0, 12))}")

      secret = Tether.call({:via, Tether.Listener, {:runners, id}}, :secret)
      M.log("#{id} the bundle inspects its secret struct as #{inspect(secret)}")

      if M.read("ack") != "off" and is_binary(hash),
        do: Tether.cast({:via, Tether.Listener, {:kernels, id}}, {:good, hash})
    end
  end
end
