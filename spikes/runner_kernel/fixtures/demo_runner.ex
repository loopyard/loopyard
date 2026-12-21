# A stand-in for the runner, as a bundle. DEMO_MODE (read when compiled):
#   good   - starts, dials the server's runner contract ("demo.wire") with
#            the kernel's key and pin, and says which bundle it is
#   crash  - its application does not start
#   silent - starts but never reaches the server (a wire it cannot speak)
defmodule DemoRunner.Application do
  use Application
  @mode System.get_env("DEMO_MODE", "good")
  def mode, do: @mode

  @impl true
  def start(_type, _args) do
    if @mode == "crash", do: raise("this build cannot start")

    children =
      [DemoRunner.Agent] ++ if(@mode == "good", do: [DemoRunner.Link], else: [])

    Supervisor.start_link(children, strategy: :one_for_one, name: DemoRunner.Supervisor)
  end
end

# A struct of the bundle's own with derived and written impls, as
# `Tether.Options` derives Inspect to keep its secret out of logs.
defmodule DemoRunner.Secret do
  @derive {Inspect, except: [:token]}
  @derive {JSON.Encoder, only: [:name]}
  defstruct [:name, :token]
end

defimpl String.Chars, for: DemoRunner.Secret do
  def to_string(s), do: "secret named #{s.name}"
end

defmodule DemoRunner.Link do
  def child_spec(_), do: %{id: __MODULE__, start: {__MODULE__, :start_link, []}}

  def start_link do
    {host, port} = LyKernel.server()

    Tether.connect(
      transport: :tls,
      host: host,
      port: port + 1,
      anyone: true,
      socket: [certs_keys: LyKernel.Key.certs_keys()] ++ LyKernel.Key.held_to(),
      protocol: "demo.wire",
      versions: [1],
      handler: DemoRunner.Handler,
      hello: %{"machine" => LyKernel.machine(), "bundle" => LyKernel.running()},
      backoff_ms: {500, 5_000}
    )
  end
end

defmodule DemoRunner.Handler do
  @behaviour Tether.Handler
  @impl true
  def handle_call(:secret, _peer) do
    s = %DemoRunner.Secret{name: "x", token: "s3cr3t"}

    json =
      try do
        JSON.encode!(s)
      rescue
        e -> "raised " <> inspect(e.__struct__)
      end

    %{
      "inspect" => inspect(s),
      "to_string" =>
        try do
          to_string(s)
        rescue
          e -> "raised " <> inspect(e.__struct__)
        end,
      "json" => json
    }
  end
end

# An "agent": an OS process owned by a port, cleaned up as
# `LoopyardRunner.Proc` does when the runner stops.
defmodule DemoRunner.Agent do
  use GenServer
  def start_link(_), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)
  def os_pid, do: GenServer.call(__MODULE__, :os_pid)

  @impl true
  def init(nil) do
    Process.flag(:trap_exit, true)

    port =
      Port.open({:spawn_executable, ~c"/bin/sh"}, [
        :binary,
        :exit_status,
        args: ["-c", "exec sleep 600"]
      ])

    {:os_pid, pid} = Port.info(port, :os_pid)
    File.write!(Path.join(LyKernel.home(), "agent.pid"), Integer.to_string(pid))
    {:ok, %{port: port, pid: pid}}
  end

  @impl true
  def handle_call(:os_pid, _from, s), do: {:reply, s.pid, s}

  @impl true
  def handle_info(_msg, s), do: {:noreply, s}

  @impl true
  def terminate(_reason, s) do
    System.cmd("kill", ["-KILL", Integer.to_string(s.pid)])
    :ok
  end
end
