defmodule Loopyard.PortStreamsTest do
  # A forwarded port's connections as Tether streams on the machine's own
  # link, end to end: a real agent process on the test machine, its runner
  # linked over TLS from inside this VM, the door, and dev servers on the
  # "far" side. What the old tunnel could not do (hundreds of MB, many at
  # once, half a connection closed) and what must never happen (a slow
  # visitor holding up the rest, a machine opening what it was not asked
  # for, a runner without streams hanging the door).
  use Loopyard.Case, async: false

  alias Loopyard.{Ports, RunnerLink}

  setup ctx do
    dir = Path.join(System.tmp_dir!(), "lyps-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)

    start_supervised!(
      {LoopyardRunner.Ports, path: Path.join(dir, "ports.sock"), owns?: fn _, _ -> true end}
    )

    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> phase(agent.id) == :ready end, "the agent being ready")
    {:ok, agent: agent, proc: Agents.proc_id(Agents.get(agent.id))}
  end

  defp register(proc, port) do
    task = Task.async(fn -> LoopyardRunner.Ports.open(proc, port, "web") end)
    {:ok, _} = Task.await(task, 15_000)
    eventually(fn -> Enum.any?(Ports.list(), &(&1.port == port)) end, "the port listed")
    Enum.find(Ports.list(), &(&1.port == port)).listen
  end

  # A reset is told apart from a close, as curl and a browser tell them.
  defp visit(listen, head \\ Loopyard.Ports.Door.probe_request()) do
    {:ok, client} =
      :gen_tcp.connect(
        {127, 0, 0, 1},
        listen,
        [:binary, active: false, show_econnreset: true],
        5_000
      )

    :ok = :gen_tcp.send(client, head)
    client
  end

  defp upgrade_request,
    do:
      String.replace(
        Loopyard.Ports.Door.probe_request(),
        "\r\n\r\n",
        "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Version: 13\r\n" <>
          "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n"
      )

  # A dev server: each connection's request head read, then `answer` run
  # with the socket, in a process of its own.
  defp dev_server(answer) do
    {:ok, listener} =
      :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, exit_on_close: false])

    {:ok, port} = :inet.port(listener)

    acceptor =
      spawn(fn ->
        loop = fn loop ->
          case :gen_tcp.accept(listener) do
            {:ok, socket} ->
              pid =
                spawn(fn ->
                  receive do
                    :go -> :ok
                  end

                  {:ok, head} = read_head(socket, "")
                  answer.(socket, head)
                end)

              :gen_tcp.controlling_process(socket, pid)
              send(pid, :go)
              loop.(loop)

            _ ->
              :ok
          end
        end

        loop.(loop)
      end)

    :gen_tcp.controlling_process(listener, acceptor)
    on_exit(fn -> Process.exit(acceptor, :kill) end)
    port
  end

  defp read_head(socket, so_far) do
    case :binary.split(so_far, "\r\n\r\n") do
      [head, _rest] ->
        {:ok, head}

      [_] ->
        with {:ok, more} <- :gen_tcp.recv(socket, 0, 10_000),
             do: read_head(socket, so_far <> more)
    end
  end

  # `n` bytes in 64 KB pieces made as they go, so the dev server holds
  # none of it.
  defp source(n) do
    fn socket, _head ->
      :gen_tcp.send(socket, "HTTP/1.1 200 OK\r\nContent-Length: #{n}\r\n\r\n")
      piece = :binary.copy(<<7>>, 65_536)

      Enum.reduce_while(Stream.iterate(n, &(&1 - 65_536)), :ok, fn
        left, _ when left <= 0 ->
          {:halt, :ok}

        left, _ ->
          case :gen_tcp.send(socket, binary_part(piece, 0, min(left, 65_536))) do
            :ok -> {:cont, :ok}
            error -> {:halt, error}
          end
      end)

      :gen_tcp.close(socket)
    end
  end

  # A WebSocket's answer, then an echo of whatever comes.
  defp ws_echo do
    fn socket, _head ->
      :gen_tcp.send(
        socket,
        "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n\r\n"
      )

      echo_loop(socket)
    end
  end

  defp echo_loop(socket) do
    case :gen_tcp.recv(socket, 0) do
      {:ok, bytes} ->
        :gen_tcp.send(socket, bytes)
        echo_loop(socket)

      {:error, :closed} ->
        :gen_tcp.shutdown(socket, :write)

      _ ->
        :ok
    end
  end

  # Read and count, to the end, without keeping the bytes.
  defp drain(client, n \\ 0) do
    case :gen_tcp.recv(client, 0, 30_000) do
      {:ok, bytes} -> drain(client, n + byte_size(bytes))
      {:error, :closed} -> {:ok, n}
      {:error, reason} -> {:error, reason, n}
    end
  end

  defp recv_exactly(client, n, acc \\ []) do
    if IO.iodata_length(acc) >= n do
      {:ok, IO.iodata_to_binary(acc)}
    else
      with {:ok, more} <- :gen_tcp.recv(client, 0, 10_000),
           do: recv_exactly(client, n, [acc | more])
    end
  end

  defp server_peer(machine), do: RunnerLink.peer(Machines.runner(machine.id))

  defp open_streams(peer), do: :sys.get_state(peer).core.streams |> Tether.Streams.size()

  test "hundreds of megabytes go through a port with memory bounded at both ends",
       %{proc: proc} = ctx do
    total = 300 * 1_048_576
    listen = register(proc, dev_server(source(total)))
    before = :erlang.memory(:binary)
    sampler = sample_memory()

    client = visit(listen)
    started = System.monotonic_time(:millisecond)
    assert {:ok, got} = drain(client)
    ms = System.monotonic_time(:millisecond) - started
    peak = stop_sampling(sampler)

    # The answer's head and every byte of the body.
    assert got > total and got < total + 1_000

    # Server and runner share this VM: both ends' buffers together stay
    # within a few windows, nowhere near the 300 MB that crossed.
    assert peak - before < 64 * 1_048_576,
           "binaries grew by #{div(peak - before, 1_048_576)} MB"

    IO.puts("\n    300 MB through a forwarded port in #{ms} ms")
    eventually(fn -> open_streams(server_peer(ctx.machine)) == 0 end, "the stream ending")
  end

  test "a visitor that stops reading holds no old code, and gets the rest once it reads",
       %{proc: proc} do
    total = 40 * 1_048_576
    client = visit(register(proc, dev_server(source(total))))
    assert {:ok, first} = :gen_tcp.recv(client, 1_000, 10_000)
    # Until every buffer on the way is full.
    Process.sleep(1_500)
    taken_again(Loopyard.Ports.Door)
    assert {:ok, got} = drain(client)
    assert byte_size(first) + got > total
  end

  defp sample_memory do
    test = self()

    spawn_link(fn ->
      loop = fn loop, peak ->
        receive do
          :stop -> send(test, {:peak, peak})
        after
          20 -> loop.(loop, max(peak, :erlang.memory(:binary)))
        end
      end

      loop.(loop, 0)
    end)
  end

  defp stop_sampling(sampler) do
    send(sampler, :stop)
    assert_receive {:peak, peak}, 5_000
    peak
  end

  test "a visitor who stops reading holds up neither another port nor the agent's messages",
       %{agent: agent, proc: proc} = ctx do
    slow = register(proc, dev_server(source(200 * 1_048_576)))
    quick = register(proc, dev_server(ws_echo()))

    # Asks for 200 MB and reads none of it: its stream fills its window
    # and waits.
    stalled = visit(slow)
    Process.sleep(1_000)

    # Another port answers, at once.
    ws = visit(quick, upgrade_request())
    assert {:ok, "HTTP/1.1 101" <> _} = :gen_tcp.recv(ws, 0, 5_000)
    :ok = :gen_tcp.send(ws, "still moving")
    assert {:ok, "still moving"} = recv_exactly(ws, 12)

    # And the agent's messages still go both ways on the same link.
    answers = fn -> Enum.count(said(agent.id), &(&1 =~ "echo:")) end
    before = answers.()
    :ok = Agents.send_message(agent.id, "are you there")
    eventually(fn -> answers.() > before end, "the answer")

    :gen_tcp.close(ws)
    :gen_tcp.close(stalled)
    eventually(fn -> open_streams(server_peer(ctx.machine)) == 0 end, "the streams ending")
  end

  test "a WebSocket upgrade is checked once and then carried both ways, and either end closes it",
       %{proc: proc} = ctx do
    listen = register(proc, dev_server(ws_echo()))
    ws = visit(listen, upgrade_request())
    assert {:ok, answer} = :gen_tcp.recv(ws, 0, 5_000)
    assert answer =~ "HTTP/1.1 101 Switching Protocols"
    refute answer =~ "Connection: close"

    for i <- 1..20 do
      frame = <<0x81, 5, "msg#{rem(i, 10)}!">>
      :ok = :gen_tcp.send(ws, frame)
      assert {:ok, ^frame} = recv_exactly(ws, byte_size(frame))
    end

    big = :crypto.strong_rand_bytes(5_000_000)
    :ok = :gen_tcp.send(ws, big)
    assert {:ok, ^big} = recv_exactly(ws, byte_size(big))

    # The visitor goes: the dev server's end closes, and the stream is over.
    :gen_tcp.close(ws)
    eventually(fn -> open_streams(server_peer(ctx.machine)) == 0 end, "the stream ending")
  end

  test "a visitor that resets mid-transfer ends the dev server's connection",
       %{proc: proc} = ctx do
    test = self()

    port =
      dev_server(fn socket, head ->
        send(test, {:dev_connected, self()})
        source(500 * 1_048_576).(socket, head)
        send(test, :dev_done)
      end)

    listen = register(proc, port)
    client = visit(listen)
    assert_receive {:dev_connected, _}, 10_000
    {:ok, _some} = :gen_tcp.recv(client, 0, 5_000)
    :ok = :inet.setopts(client, linger: {true, 0})
    :gen_tcp.close(client)

    # The dev server is cut off long before its 500 MB.
    assert_receive :dev_done, 15_000
    eventually(fn -> open_streams(server_peer(ctx.machine)) == 0 end, "the stream ending")
    eventually(fn -> :sys.get_state(LoopyardRunner.Ports).carrying == %{} end, "carrying none")
  end

  test "a machine that goes mid-transfer breaks the visitor's connection, not hangs or ends it",
       %{proc: proc} = ctx do
    listen = register(proc, dev_server(source(500 * 1_048_576)))
    client = visit(listen)
    {:ok, _some} = :gen_tcp.recv(client, 0, 5_000)

    # The visitor reads nothing while the machine goes: its window is shut,
    # which is when a reset sent at once would be dropped.
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end)

    # Ended soon, and as a reset: whatever the answer said of its length,
    # it cannot be taken for a whole one.
    assert {:error, :econnreset, n} = drain(client)
    assert n < 500 * 1_048_576
  end

  test "a stream that breaks mid-answer cuts a TLS visitor beneath the TLS; a clean end stays clean" do
    {:ok, interfaces} = :inet.getifaddrs()
    lan = for {_, facts} <- interfaces, {:addr, {a, _, _, _} = ip} <- facts, a != 127, do: ip
    if lan == [], do: flunk("this machine has no address but loopback")

    # The door alone, from another address (so TLS), its far end handed to
    # the test as a stream would hold it.
    {:ok, listener} = :gen_tcp.listen(0, [:binary, ip: {0, 0, 0, 0}, active: false])
    {:ok, port} = :inet.port(listener)
    test = self()

    ask = fn ->
      spawn(fn ->
        {:ok, client} = :gen_tcp.accept(listener, 5_000)

        Loopyard.Ports.Door.run(client, fn far ->
          :gen_tcp.controlling_process(far, test)
          send(test, {:far, far})
          :ok
        end)
      end)

      {:ok, tls} =
        :ssl.connect(
          seen(hd(lan), port),
          [:binary, active: false, verify: :verify_none, log_level: :none],
          5_000
        )

      :ok = :ssl.send(tls, Loopyard.Ports.Door.probe_request())
      assert_receive {:far, far}, 5_000
      {:ok, _request} = :gen_tcp.recv(far, 0, 5_000)
      :ok = :gen_tcp.send(far, "HTTP/1.1 200 OK\r\n\r\nsome of it")
      assert {:ok, "HTTP/1.1 200 OK" <> _} = :ssl.recv(tls, 0, 5_000)
      {tls, far}
    end

    # Broken (the stream's end is cut, as `Forward` cuts it): the visitor's
    # TCP is reset under its TLS, with no close_notify before it.
    {tls, far} = ask.()
    :ok = :inet.setopts(far, linger: {true, 0})
    :gen_tcp.close(far)
    assert_receive {:door_ended, :econnreset}, 5_000
    assert {:error, _} = :ssl.recv(tls, 0, 5_000)

    # Clean: the dev server's end closes, the rest arrives and the TLS
    # ends with its close_notify, then a plain close.
    {tls, far} = ask.()
    :ok = :gen_tcp.send(far, "the rest")
    :gen_tcp.close(far)
    assert {:ok, got} = :ssl.recv(tls, 0, 5_000)
    assert got =~ "the rest"
    assert {:error, :closed} = :ssl.recv(tls, 0, 5_000)
    assert_receive {:door_ended, :closed}, 5_000
  end

  # A TCP socket to `ip:port` handed to the visitor's TLS, carried through a
  # small pipe in this VM that tells the test how the door's side ended: a
  # reset or a close.
  defp seen(ip, port) do
    test = self()
    {:ok, door} = :gen_tcp.connect(ip, port, [:binary, active: false, show_econnreset: true])
    {:ok, l} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, here} = :inet.port(l)
    {:ok, mine} = :gen_tcp.connect({127, 0, 0, 1}, here, [:binary, active: false])
    {:ok, theirs} = :gen_tcp.accept(l, 5_000)
    :gen_tcp.close(l)

    pipe =
      spawn(fn ->
        receive do
          :go -> Enum.each([door, theirs], &:inet.setopts(&1, active: true))
        end

        loop = fn loop ->
          receive do
            {:tcp, ^door, data} -> :gen_tcp.send(theirs, data) && loop.(loop)
            {:tcp, ^theirs, data} -> :gen_tcp.send(door, data) && loop.(loop)
            {:tcp_error, ^door, reason} -> send(test, {:door_ended, reason})
            {:tcp_closed, ^door} -> send(test, {:door_ended, :closed})
            {:tcp_closed, ^theirs} -> loop.(loop)
          end
        end

        loop.(loop)
        :gen_tcp.close(theirs)
      end)

    :gen_tcp.controlling_process(door, pipe)
    :gen_tcp.controlling_process(theirs, pipe)
    send(pipe, :go)
    mine
  end

  test "a machine's link carries at most its share of streams; past it the visitor is told",
       %{proc: proc} = ctx do
    # Three ports, each below its own 64, together past the link's 128.
    listens = for _ <- 1..3, do: register(proc, dev_server(ws_echo()))
    max = Loopyard.Wire.Shapes.max_streams()

    held =
      for i <- 1..max do
        ws = visit(Enum.at(listens, rem(i, 3)), upgrade_request())
        assert {:ok, "HTTP/1.1 101" <> _} = :gen_tcp.recv(ws, 0, 10_000)
        ws
      end

    assert open_streams(server_peer(ctx.machine)) == max

    client = visit(hd(listens))
    assert {:ok, answer} = :gen_tcp.recv(client, 0, 10_000)
    assert answer =~ "HTTP/1.1 503"
    assert answer =~ "This port is busy"

    # One goes, and there is room again.
    :gen_tcp.close(hd(held))
    eventually(fn -> open_streams(server_peer(ctx.machine)) < max end, "a place free")
    ws = visit(hd(listens), upgrade_request())
    assert {:ok, "HTTP/1.1 101" <> _} = :gen_tcp.recv(ws, 0, 10_000)
    Enum.each([ws | held], &:gen_tcp.close/1)
  end

  test "the server takes no stream a machine opens", %{proc: proc} do
    runner = GenServer.call(LoopyardRunner.Link, :peer)
    assert is_pid(runner)

    for open <- [{:port, proc, 4040}, {:tcp, 22}, :anything] do
      assert {:error, {:refused, :not_understood}} = Tether.Stream.open(runner, open)
    end
  end

  test "a runner without streams is let in, and its ports say it needs its update",
       %{proc: proc} = ctx do
    port = dev_server(ws_echo())
    listen = register(proc, port)

    # The machine link as a build from before streams speaks it: revision 5.
    registrar = Tether.Listener.name(RunnerLink.network(), :registrar)
    :sys.replace_state(registrar, &put_in(&1.peer.revisions, [5]))
    on_exit(fn -> :sys.replace_state(registrar, &put_in(&1.peer.revisions, nil)) end)

    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end)
    start_supervised!({LoopyardRunner.Link, ctx.link})
    eventually(fn -> Machines.attached?(ctx.machine.id) end, "attaching on revision 5")

    peer = server_peer(ctx.machine)
    assert {:ok, %{revision: 5}} = Tether.info(peer)
    refute RunnerLink.streams?(peer)
    eventually(fn -> Ports.get(listen) != nil end, "its port listed again")

    client = visit(listen)
    assert {:ok, answer} = :gen_tcp.recv(client, 0, 10_000)
    assert answer =~ "HTTP/1.1 502"
    assert answer =~ "needs its update"
    assert answer =~ Loopyard.Ports.Door.said()
    assert {:error, :closed} = :gen_tcp.recv(client, 0, 5_000)
    # Its agents run as before.
    assert Machines.attached?(ctx.machine.id)
  end
end
