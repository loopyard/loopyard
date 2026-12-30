defmodule Loopyard.RelayClientTest do
  # This server's end of the relay (`Relay.Client`) against a stand-in
  # relay in this VM: it says what the real one says, and then holds every
  # visitor's connection open without a word.
  use ExUnit.Case, async: true

  @visitors 40

  setup do
    dir = Path.join(System.tmp_dir!(), "relay-client-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(dir) end)
    relay = Relay.Key.ensure!(Path.join(dir, "relay"))
    server = Relay.Key.ensure!(Path.join(dir, "server"), "studio")
    {:ok, relay: relay, server: server}
  end

  # The relay: the first connection is the server's own, which is given a
  # name and then told of `@visitors` visitors; every one after is a
  # visitor's, dialled back for, held and never spoken to.
  defp relay(keys) do
    test = self()

    {:ok, listen} =
      :ssl.listen(0, [
        :binary,
        ip: {127, 0, 0, 1},
        active: false,
        packet: 4,
        backlog: 128,
        certfile: keys.certfile,
        keyfile: keys.keyfile
      ])

    spawn_link(fn -> accepting(listen, test) end)
    {:ok, {_ip, port}} = :ssl.sockname(listen)
    {"127.0.0.1", port}
  end

  defp accepting(listen, test) do
    {:ok, socket} = :ssl.transport_accept(listen)
    {:ok, socket} = :ssl.handshake(socket, 5_000)
    pid = spawn_link(fn -> answering(socket, test) end)
    :ok = :ssl.controlling_process(socket, pid)
    send(pid, :yours)
    accepting(listen, test)
  end

  defp answering(socket, test) do
    receive do
      :yours -> :ok
    end

    {:ok, frame} = :ssl.recv(socket, 0, 5_000)

    case Jason.decode!(frame) do
      %{"t" => "control"} ->
        :ok = :ssl.send(socket, Jason.encode!(%{nonce: Base.encode64("nonce")}))
        {:ok, _claim} = :ssl.recv(socket, 0, 5_000)
        :ok = :ssl.send(socket, Jason.encode!(%{ok: true, origin: "https://studio.relay.test"}))
        for n <- 1..@visitors, do: :ssl.send(socket, Jason.encode!(%{open: "v#{n}"}))
        told(socket, test)

      %{"t" => "stream", "id" => id} ->
        send(test, {:dialled, id})
        Process.sleep(:infinity)
    end
  end

  defp told(socket, test) do
    with {:ok, frame} <- :ssl.recv(socket, 0, 30_000) do
      send(test, {:told, Jason.decode!(frame)})
      told(socket, test)
    end
  end

  test "a refusal names the name only when one was asked for" do
    assert Relay.Client.refused("", "not let in") == "the relay refused this server: not let in"
    assert Relay.Client.refused("studio", "taken") == "the relay refused the name studio: taken"
  end

  test "visitors on their way in at once are bounded; past it each is turned away", ctx do
    {:ok, target} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, target_port} = :inet.port(target)

    start_supervised!({
      Relay.Client,
      # Each visitor's TLS hello is read to know where it goes; these
      # never send one, so each stays on its way in.
      process_name: :"relay_client_#{System.unique_integer([:positive])}",
      relay: relay(ctx.relay),
      relay_pin: Relay.Key.pin(ctx.relay.cert),
      name: "studio",
      key: ctx.server.key,
      cert: ctx.server.cert,
      target: {{127, 0, 0, 1}, target_port},
      alpn_target: fn _protocols -> nil end
    })

    # Every one is either turned away or dialled back for, in any order: a
    # pause between two of them is not the end of them.
    answers =
      for _ <- 1..@visitors do
        receive do
          {:told, %{"no" => id}} -> {:no, id}
          {:dialled, id} -> {:dialled, id}
        after
          30_000 -> flunk("a visitor was neither turned away nor dialled back for")
        end
      end

    turned_away = for {:no, id} <- answers, do: id
    dialled = for {:dialled, id} <- answers, do: id
    refute_receive {:dialled, _}, 500
    assert length(turned_away) == @visitors - 32
    assert length(dialled) == 32
    assert MapSet.disjoint?(MapSet.new(turned_away), MapSet.new(dialled))
  end
end
