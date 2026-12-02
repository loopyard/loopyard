defmodule LoopyardRunner.Single do
  @moduledoc """
  Makes sure one program at most works out of a folder, and gives a way to ask
  that program to stop.

  Two runners with the same join token would each replace the other's link to
  the mothership, forever, and what the mothership sends would reach whichever
  happened to be attached. Two servers on one home would write over each
  other's records. So the first one listens on a socket file in the folder; a
  second finds it answering and stops. `stop/1` asks over that same socket,
  which is how `loopyard server stop` works without knowing a process id.
  """
  use GenServer
  require Logger

  @doc "`path:` the socket file (default: the runner's own); `name:` for a second guard in one VM."
  def start_link(opts) do
    opts = List.wrap(opts)
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc "Whether a program is working behind the socket at `path`."
  def running?(path) do
    case :gen_tcp.connect({:local, path}, 0, [:binary, active: false], 1_000) do
      {:ok, socket} -> :gen_tcp.close(socket) == :ok
      {:error, _nobody} -> false
    end
  end

  @doc """
  Ask the program behind `path` to stop, and wait until it has. `:not_running`
  when nothing answers there.
  """
  def stop(path, wait_ms \\ 20_000) do
    with {:ok, socket} <- :gen_tcp.connect({:local, path}, 0, [:binary, active: false], 1_000),
         :ok <- :gen_tcp.send(socket, "stop\n") do
      gone(socket, System.monotonic_time(:millisecond) + wait_ms)
    else
      _ -> :not_running
    end
  end

  # The program holds the connection open until it ends, so the socket closing
  # is the moment it is gone.
  defp gone(socket, deadline) do
    left = deadline - System.monotonic_time(:millisecond)

    case left > 0 && :gen_tcp.recv(socket, 0, left) do
      {:ok, _} -> gone(socket, deadline)
      {:error, :closed} -> :ok
      _ -> {:error, :still_running}
    end
  end

  @impl true
  def init(opts) do
    path = opts[:path] || Path.join(LoopyardRunner.state_dir(), "runner.sock")
    File.mkdir_p!(Path.dirname(path))

    case claim(path) do
      {:ok, socket} ->
        spawn_link(fn -> listen(socket) end)
        {:ok, socket}

      :taken ->
        Logger.warning(
          "another one is already working out of #{Path.dirname(path)}; this one stops"
        )

        System.stop(0)
        :ignore

      {:error, reason} ->
        # A path too long for a socket, a read-only directory: run unguarded
        # rather than not at all.
        Logger.warning(
          "could not guard #{Path.dirname(path)} against a second start (#{inspect(reason)})"
        )

        :ignore
    end
  end

  @doc "Take the socket at `path`, unless something is listening on it."
  def claim(path) do
    case :gen_tcp.connect({:local, path}, 0, [:binary, active: false], 1_000) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        :taken

      {:error, _nobody} ->
        # Left behind by one that is gone.
        File.rm(path)
        :gen_tcp.listen(0, [:binary, ifaddr: {:local, path}, active: false])
    end
  end

  # Most callers only knock to see whether anyone is home. One that says
  # "stop" is kept on the line while everything shuts down in order.
  defp listen(socket) do
    case :gen_tcp.accept(socket) do
      {:ok, caller} ->
        case :gen_tcp.recv(caller, 0, 2_000) do
          {:ok, "stop" <> _} ->
            # Handed to a process that nothing shuts down, so the line stays
            # open until the VM itself is gone.
            :gen_tcp.controlling_process(caller, spawn(fn -> Process.sleep(:infinity) end))
            System.stop(0)

          _ ->
            :gen_tcp.close(caller)
        end

        listen(socket)

      {:error, _closed} ->
        :ok
    end
  end
end
