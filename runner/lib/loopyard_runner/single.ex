defmodule LoopyardRunner.Single do
  @moduledoc """
  Makes sure one runner at most works out of a state directory.

  Two runners with the same join token would each replace the other's link to
  the mothership, forever, and what the mothership sends would reach whichever
  happened to be attached. The first runner listens on a socket file in the
  state directory; a second one finds it answering and stops.
  """
  use GenServer
  require Logger

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    dir = LoopyardRunner.state_dir()
    File.mkdir_p!(dir)
    path = Path.join(dir, "runner.sock")

    case claim(path) do
      {:ok, socket} ->
        {:ok, socket}

      :taken ->
        Logger.warning("runner: another runner is already working out of #{dir}; this one stops")
        System.stop(0)
        :ignore

      {:error, reason} ->
        # A path too long for a socket, a read-only directory: run unguarded
        # rather than not at all.
        Logger.warning(
          "runner: could not guard #{dir} against a second runner (#{inspect(reason)})"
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
        # Left behind by a runner that is gone.
        File.rm(path)
        :gen_tcp.listen(0, [:binary, ifaddr: {:local, path}, active: false])
    end
  end
end
