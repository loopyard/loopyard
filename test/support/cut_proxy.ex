defmodule Loopyard.CutProxy do
  @moduledoc """
  For tests: a TCP proxy on loopback in front of a listener, whose
  connections can be cut: at once (`cut/1`), or once so many more bytes
  have been carried (`cut_after/2`, which tells the caller `{:cut, proxy}`).
  While it is cut nothing gets through and new connections are closed,
  until `mend/1`, after which nothing more is cut either.
  """
  use GenServer

  def start_link({host, port}), do: GenServer.start_link(__MODULE__, {host, port})

  @doc "Where to dial it: `{\"127.0.0.1\", port}`."
  def address(proxy), do: GenServer.call(proxy, :address)
  def cut(proxy), do: GenServer.call(proxy, :cut)
  def cut_after(proxy, bytes), do: GenServer.call(proxy, {:cut_after, bytes, self()})
  def mend(proxy), do: GenServer.call(proxy, :mend)

  @doc "What comes takes `ms` to get through from here on, each way."
  def far(proxy, ms), do: GenServer.call(proxy, {:far, ms})

  @doc "What the listener sends comes at `bytes` a second from here on."
  def pace(proxy, bytes), do: GenServer.call(proxy, {:pace, bytes})

  @impl true
  def init({host, port}) do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, mine} = :inet.port(listen)
    me = self()
    spawn_link(fn -> accepting(listen, {String.to_charlist(host), port}, me) end)
    {:ok, %{port: mine, open?: true, left: nil, carriers: [], far: 0, pace: nil, free: nil}}
  end

  @impl true
  def handle_call(:address, _from, s), do: {:reply, {"127.0.0.1", s.port}, s}
  def handle_call(:cut, _from, s), do: {:reply, :ok, cut_now(s)}
  def handle_call(:mend, _from, s), do: {:reply, :ok, %{s | open?: true, left: nil}}
  def handle_call({:far, ms}, _from, s), do: {:reply, :ok, %{s | far: ms}}
  def handle_call({:cut_after, n, pid}, _from, s), do: {:reply, :ok, %{s | left: {n, pid}}}

  def handle_call({:carrier, pid}, _from, %{open?: true} = s),
    do: {:reply, :go, %{s | carriers: [pid | s.carriers]}}

  def handle_call({:carrier, _pid}, _from, s), do: {:reply, :shut, s}

  # Asked before each piece goes on, so what is cut is cut there.
  def handle_call({:carried, _n}, _from, %{open?: false} = s), do: {:reply, :shut, s}

  def handle_call({:carried, n}, _from, %{left: {left, pid}} = s) when n >= left do
    send(pid, {:cut, self()})
    {:reply, :shut, cut_now(s)}
  end

  def handle_call({:carried, n}, _from, %{left: {left, pid}} = s),
    do: {:reply, :go, %{s | left: {left - n, pid}}}

  def handle_call({:carried, _n}, _from, s), do: {:reply, :go, s}

  def handle_call({:due, n, :down}, _from, %{pace: pace} = s) when is_integer(pace) do
    free = max(s.free || now(), now()) + div(n * 1_000, pace)
    {:reply, free + s.far, %{s | free: free}}
  end

  def handle_call({:due, _n, _way}, _from, s), do: {:reply, now() + s.far, s}
  def handle_call({:pace, bytes}, _from, s), do: {:reply, :ok, %{s | pace: bytes}}

  defp now, do: System.monotonic_time(:millisecond)

  defp cut_now(s) do
    # A port goes with its process.
    for pid <- s.carriers, do: Process.exit(pid, :kill)
    %{s | open?: false, left: nil, carriers: []}
  end

  defp accepting(listen, {host, port} = far, me) do
    with {:ok, near} <- :gen_tcp.accept(listen),
         {:ok, socket} <- :gen_tcp.connect(host, port, [:binary, active: false]) do
      pid = spawn(fn -> carry(near, socket, me) end)
      :ok = :gen_tcp.controlling_process(near, pid)
      :ok = :gen_tcp.controlling_process(socket, pid)
      send(pid, :go)
    end

    accepting(listen, far, me)
  end

  defp carry(near, far, me) do
    receive do
      :go -> :ok
    end

    if GenServer.call(me, {:carrier, self()}) == :go do
      on = %{near => spawn_link(fn -> late(far) end), far => spawn_link(fn -> late(near) end)}
      loop(near, far, me, on)
      # What is on its way goes with it.
      exit(:shutdown)
    end
  end

  # One way of the link: what comes, in its order, once it is due.
  defp late(to) do
    receive do
      {due, data} ->
        Process.sleep(max(due - System.monotonic_time(:millisecond), 0))
        :gen_tcp.send(to, data)
        late(to)
    end
  end

  defp loop(near, far, me, on) do
    :inet.setopts(near, active: :once)
    :inet.setopts(far, active: :once)

    receive do
      {:tcp, from, data} ->
        if GenServer.call(me, {:carried, byte_size(data)}) == :go do
          way = if from == far, do: :down, else: :up
          due = GenServer.call(me, {:due, byte_size(data), way})
          send(on[from], {due, data})
          loop(near, far, me, on)
        end

      {closed, _} when closed in [:tcp_closed, :tcp_error] ->
        :ok
    end
  end
end
