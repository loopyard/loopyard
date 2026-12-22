defmodule Loopyard.WireWatchTest do
  # The wire measured for real: the test machine's runner linked over TLS
  # from inside this VM, a forwarded port carrying known bytes through the
  # door, and both ends' meters (`LoopyardRunner.WireMeter`) and the
  # server's record of the link (`Loopyard.WireWatch`).
  use Loopyard.Case, async: false

  alias Loopyard.{Ports, WireWatch}
  alias Loopyard.WireWatch.Link
  alias LoopyardRunner.WireMeter

  setup ctx do
    dir = Path.join(System.tmp_dir!(), "lyww-#{System.unique_integer([:positive])}")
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

  # The connection at each end: the server's peer for this machine, the runner's client.
  defp server_peer(ctx), do: WireWatch.get(ctx.machine.id, :machine).pid
  defp runner_peer, do: GenServer.call(LoopyardRunner.Link, :peer)

  # A dev server whose every connection is answered by `answer`, the socket
  # and the request head given.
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

  # `n` bytes after an HTTP head, then the connection held open until the
  # visitor closes it.
  defp send_and_hold(n) do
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

      :gen_tcp.recv(socket, 0, :infinity)
    end
  end

  defp visit(listen) do
    {:ok, client} =
      :gen_tcp.connect({127, 0, 0, 1}, listen, [:binary, active: false], 5_000)

    :ok = :gen_tcp.send(client, Loopyard.Ports.Door.probe_request())
    client
  end

  # A whole response as the visitor gets it (the door may add to its
  # head): how many bytes, head and body of `n`.
  defp read_response(client, n, so_far \\ "") do
    case :binary.split(so_far, "\r\n\r\n") do
      [head, body] when byte_size(body) >= n ->
        byte_size(head) + 4 + byte_size(body)

      _ ->
        {:ok, bytes} = :gen_tcp.recv(client, 0, 15_000)
        read_response(client, n, so_far <> bytes)
    end
  end

  test "the machine link is up, direct, over TLS, and its figures are sampled", ctx do
    eventually(fn -> WireWatch.get(ctx.machine.id, :machine) end, "the link recorded")
    :ok = WireWatch.sample()
    link = WireWatch.get(ctx.machine.id, :machine)

    assert link.state == :up
    assert link.via == :direct
    assert link.carrier == :tls
    assert link.revision >= 6
    # The session's own TLS, as Tether read it, and where the runner dialled from.
    assert %{version: :"tlsv1.3", cipher: "TLS_" <> _} = link.tls
    assert {{127, 0, 0, 1}, port} = link.address
    assert is_integer(port)
    assert link.unanswered == 0
    assert link.streams == []
    assert link.bytes_in > 0 and link.bytes_out > 0
    assert WireWatch.health(WireWatch.machine(ctx.machine.id), false) == {nil, "Healthy"}
  end

  test "a forwarded port's bytes are counted each way at both ends by Tether, and its stream comes and goes",
       ctx do
    n = 3_000_000
    listen = register(ctx.proc, dev_server(send_and_hold(n)))
    head = "HTTP/1.1 200 OK\r\nContent-Length: #{n}\r\n\r\n"

    client = visit(listen)
    assert read_response(client, n) >= byte_size(head) + n
    # What the dev server sent, every byte of it, is what the stream carried.
    got = byte_size(head) + n

    server = server_peer(ctx)
    runner = runner_peer()

    [here] =
      eventually(
        fn ->
          case WireMeter.streams(server) do
            [%{in: ^got}] = rows -> rows
            _ -> nil
          end
        end,
        "the server's row to count every byte received"
      )

    [there] =
      eventually(fn ->
        case WireMeter.streams(runner) do
          [%{out: ^got}] = rows -> rows
          _ -> nil
        end
      end)

    assert here.kind == "port" and there.kind == "port"
    assert here.id == there.id
    assert here.side == :opened and there.side == :accepted
    assert [proc, port] = here.about
    assert proc == ctx.proc and is_integer(port)
    assert there.about == here.about
    # What the visitor sent went out here and arrived there, the same count.
    assert here.out > 0
    assert eventually(fn -> WireMeter.streams(runner) |> hd() |> Map.get(:in) == here.out end)

    # The page's merge: the runner's report, then a sample.
    WireWatch.remote(ctx.machine.id, WireMeter.report(runner))
    :ok = WireWatch.sample()
    link = WireWatch.get(ctx.machine.id, :machine)
    assert [%{id: id, in: ^got}] = link.streams
    assert [%{"id" => ^id, "out" => ^got, "kind" => "port"}] = link.remote["streams"]

    assert %{"port" => %{open: 1}} =
             WireMeter.kinds(:server, Loopyard.Wire.Shapes.protocol(), ctx.machine.id)

    :gen_tcp.close(client)
    eventually(fn -> WireMeter.streams(server) == [] end, "the server's row gone")
    eventually(fn -> WireMeter.streams(runner) == [] end, "the runner's row gone")

    assert %{"port" => %{open: 0, closed: closed, in: bytes_in}} =
             eventually(fn ->
               case WireMeter.kinds(:server, Loopyard.Wire.Shapes.protocol(), ctx.machine.id) do
                 %{"port" => %{open: 0}} = kinds -> kinds
                 _ -> nil
               end
             end)

    assert closed >= 1
    assert bytes_in >= got
  end

  test "a stream whose reader is slow is reported as waiting", ctx do
    listen = register(ctx.proc, dev_server(send_and_hold(40_000_000)))
    client = visit(listen)
    # The visitor reads nothing: the door's socket fills, the server stops
    # reading the stream, and the runner's send waits for credit.
    runner = runner_peer()

    eventually(
      fn -> match?([%{waiting_ms: ms}] when ms >= 1_500, WireMeter.streams(runner)) end,
      "the runner's send to be waiting",
      400
    )

    WireWatch.remote(ctx.machine.id, WireMeter.report(runner))
    :ok = WireWatch.sample()
    link = WireWatch.get(ctx.machine.id, :machine)
    assert Link.longest_wait(link) >= 1_500
    assert [%{"waiting_ms" => ms}] = link.remote["streams"]
    assert ms >= 1_500
    :gen_tcp.close(client)
  end

  test "a dropped link is counted, and its reconnect", ctx do
    eventually(fn -> WireWatch.get(ctx.machine.id, :machine) end)
    first = server_peer(ctx)
    :ok = Tether.kick(first)

    link =
      eventually(
        fn ->
          case WireWatch.get(ctx.machine.id, :machine) do
            %{state: :up, pid: pid} = link when pid != first -> link
            _ -> nil
          end
        end,
        "the link back up on a new connection",
        800
      )

    now = Loopyard.now()
    assert Link.reconnects(link, now, :timer.hours(1)) == 1
    assert Link.drops(link, now, :timer.hours(1)) == 1
    assert [%{state: :up, to: nil}, %{state: :down}, %{state: :up} | _] = link.periods
  end

  @tag timeout: 120_000
  test "the round trip is measured by Tether's own ping", ctx do
    eventually(fn -> WireWatch.get(ctx.machine.id, :machine) end)

    # The first ping goes a heartbeat (15 s) after the link is up.
    link =
      eventually(
        fn ->
          :ok = WireWatch.sample()
          link = WireWatch.get(ctx.machine.id, :machine)
          is_integer(link.rtt_ms) && link
        end,
        "a round trip",
        1_000
      )

    assert link.rtt_ms >= 0 and link.rtt_ms < 5_000
    assert Enum.any?(link.history, &is_integer(&1.rtt))
  end

  test "a removed machine's links are forgotten", ctx do
    eventually(fn -> WireWatch.get(ctx.machine.id, :machine) end)
    :ok = Machines.remove(ctx.machine.id)
    eventually(fn -> WireWatch.get(ctx.machine.id, :machine) == nil end, "the link forgotten")
    assert WireWatch.machine(ctx.machine.id) == %{machine: nil, kernel: nil}
  end
end
