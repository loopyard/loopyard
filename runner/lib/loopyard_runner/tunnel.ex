defmodule LoopyardRunner.Tunnel do
  @moduledoc """
  One TCP connection carried over the link, at either end.

  At the mothership it holds the connection someone made to Loopyard's port;
  at the runner, the one it made to the dev server on the machine's loopback.
  What arrives on the socket goes over the link as `tcp_data`; what comes over
  the link is written to the socket and answered with `tcp_ack`. Either end
  closing closes the other (`tcp_close`).

  Backpressure is a window: a socket is read again only while fewer than
  eight pieces it sent wait for their `tcp_ack`. A slow reader at one end
  makes the far end stop reading its socket, so nothing piles up without
  bound in between.

  Each tunnel registers itself as `{:tunnel, conn}` in the registry it is
  given, with `owner` as the value, before it is handed anything. The owner
  is what may speak for it: the machine at the mothership.
  """

  @window 8
  @chunk 65_536

  @doc """
  Start a tunnel, linked to the caller, and wait until it can be reached by
  its id. A caller that must outlive its tunnels traps exits. Options:

    * `:id` (the conn number), `:registry`, `:send` (a function given each
      wire term to say to the far end)
    * `:socket` (an accepted socket; the caller hands it over with
      `give/2`) or `:connect` (`{host, port}` tries, in order, to dial)
    * `:owner` (registry value), `:watch` (a pid whose end ends the tunnel)
  """
  def start(opts) do
    caller = self()
    ref = make_ref()

    pid =
      spawn_link(fn ->
        {:ok, _} = Registry.register(opts[:registry], {:tunnel, opts[:id]}, opts[:owner])
        send(caller, {ref, :ready})
        run(opts)
      end)

    receive do
      {^ref, :ready} -> {:ok, pid}
    after
      5_000 -> {:error, :timeout}
    end
  end

  @doc "Hand an accepted socket to the tunnel that is to carry it."
  def give(pid, socket) do
    with :ok <- :gen_tcp.controlling_process(socket, pid) do
      send(pid, {:socket, socket})
      :ok
    end
  end

  @doc """
  Something the far end said about connection `id`: `{:data, bytes}`,
  `:ack` or `:close`. `:none` when there is no such tunnel here, or it is not
  `owner`'s.
  """
  def deliver(registry, id, owner, message) do
    case Registry.lookup(registry, {:tunnel, id}) do
      [{pid, ^owner}] ->
        send(pid, {:tunnel, message})
        :ok

      _ ->
        :none
    end
  end

  @doc "A wire term from the far end, as the message `deliver/4` takes."
  def message({:tcp_data, _conn, data}), do: {:data, data}
  def message({:tcp_ack, _conn}), do: :ack
  def message({:tcp_close, _conn}), do: :close

  # --- the tunnel ---

  defp run(opts) do
    if opts[:watch], do: Process.monitor(opts[:watch])
    state = %{id: opts[:id], send: opts[:send], socket: nil, inflight: 0}

    case socket(opts) do
      {:ok, socket} ->
        :inet.setopts(socket, active: :once)
        loop(%{state | socket: socket})

      :error ->
        state.send.({:tcp_close, state.id})
    end
  end

  defp socket(opts) do
    case opts[:connect] do
      nil ->
        receive do
          {:socket, socket} -> {:ok, socket}
        after
          5_000 -> :error
        end

      tries ->
        Enum.find_value(tries, :error, fn {host, port} ->
          case :gen_tcp.connect(host, port, options(host), 5_000) do
            {:ok, socket} -> {:ok, socket}
            {:error, _} -> nil
          end
        end)
    end
  end

  @doc false
  def options(host) do
    family = if is_tuple(host) and tuple_size(host) == 8, do: [:inet6], else: []
    family ++ [:binary, active: false, buffer: @chunk, nodelay: true]
  end

  defp loop(state) do
    receive do
      {:tcp, socket, data} when socket == state.socket ->
        state.send.({:tcp_data, state.id, data})
        inflight = state.inflight + 1
        if inflight < @window, do: :inet.setopts(socket, active: :once)
        loop(%{state | inflight: inflight})

      {:tunnel, :ack} ->
        if state.inflight == @window, do: :inet.setopts(state.socket, active: :once)
        loop(%{state | inflight: max(state.inflight - 1, 0)})

      {:tunnel, {:data, data}} ->
        case :gen_tcp.send(state.socket, data) do
          :ok ->
            state.send.({:tcp_ack, state.id})
            loop(state)

          {:error, _} ->
            close(state)
        end

      {:tunnel, :close} ->
        :gen_tcp.close(state.socket)

      {:tcp_closed, socket} when socket == state.socket ->
        state.send.({:tcp_close, state.id})

      {:tcp_error, socket, _reason} when socket == state.socket ->
        close(state)

      {:DOWN, _ref, :process, _pid, _reason} ->
        :gen_tcp.close(state.socket)

      _other ->
        loop(state)
    end
  end

  defp close(state) do
    :gen_tcp.close(state.socket)
    state.send.({:tcp_close, state.id})
  end
end
