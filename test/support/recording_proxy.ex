defmodule Loopyard.RecordingProxy do
  @moduledoc """
  For tests: a TCP proxy on loopback in front of a listener, which copies
  every byte both ways and keeps them, so a test can read exactly what
  crossed the wire. It never reads or changes what it carries.
  """
  use GenServer

  @doc "Start one in front of `{host, port}`: `{:ok, proxy}`."
  def start_link({host, port}), do: GenServer.start_link(__MODULE__, {host, port})

  @doc "Where to dial it: `{\"127.0.0.1\", port}`."
  def address(proxy), do: GenServer.call(proxy, :address)

  @doc "Every byte carried so far: `%{up: client_to_server, down: server_to_client}`."
  def bytes(proxy), do: GenServer.call(proxy, :bytes)

  @doc "The first bytes each connection's client sent, in order."
  def openings(proxy), do: GenServer.call(proxy, :openings)

  @impl true
  def init({host, port}) do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, mine} = :inet.port(listen)
    me = self()
    spawn_link(fn -> accepting(listen, {host, port}, me) end)
    {:ok, %{port: mine, up: [], down: [], openings: []}}
  end

  @impl true
  def handle_call(:address, _from, state), do: {:reply, {"127.0.0.1", state.port}, state}

  def handle_call(:bytes, _from, state) do
    {:reply,
     %{
       up: state.up |> Enum.reverse() |> IO.iodata_to_binary(),
       down: state.down |> Enum.reverse() |> IO.iodata_to_binary()
     }, state}
  end

  def handle_call(:openings, _from, state), do: {:reply, Enum.reverse(state.openings), state}

  @impl true
  def handle_cast({:opening, data}, state),
    do: {:noreply, %{state | openings: [data | state.openings]}}

  def handle_cast({:up, data}, state), do: {:noreply, %{state | up: [data | state.up]}}
  def handle_cast({:down, data}, state), do: {:noreply, %{state | down: [data | state.down]}}

  defp accepting(listen, {host, port} = far, me) do
    with {:ok, near} <- :gen_tcp.accept(listen) do
      case :gen_tcp.connect(String.to_charlist(host), port, [:binary, active: false]) do
        {:ok, socket} ->
          pid = spawn(fn -> carry(near, socket, me) end)
          :ok = :gen_tcp.controlling_process(near, pid)
          :ok = :gen_tcp.controlling_process(socket, pid)
          send(pid, :go)

        _ ->
          :gen_tcp.close(near)
      end

      accepting(listen, far, me)
    end
  end

  defp carry(near, far, me) do
    receive do
      :go -> :ok
    end

    :inet.setopts(near, active: true)
    :inet.setopts(far, active: true)
    loop(near, far, me, true)
  end

  defp loop(near, far, me, first?) do
    receive do
      {:tcp, ^near, data} ->
        if first?, do: GenServer.cast(me, {:opening, data})
        GenServer.cast(me, {:up, data})
        :gen_tcp.send(far, data)
        loop(near, far, me, false)

      {:tcp, ^far, data} ->
        GenServer.cast(me, {:down, data})
        :gen_tcp.send(near, data)
        loop(near, far, me, first?)

      {closed, _} when closed in [:tcp_closed, :tcp_error] ->
        :gen_tcp.close(near)
        :gen_tcp.close(far)
    end
  end
end
