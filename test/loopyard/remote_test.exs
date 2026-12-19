defmodule Loopyard.RemoteTest do
  # A relay in this VM, this server attached to it, and the real runner link
  # dialling the server's machine link through the relay by name: every part
  # is the code that runs in production, on loopback.
  use Loopyard.Case, async: false

  alias Loopyard.{Remote, ServerKey}

  @public 4991
  @tunnel 4992

  setup do
    dir = Path.join(System.tmp_dir!(), "remote-test-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(dir) end)

    # A runner keeps where the relay is (`LoopyardRunner.RelayAt`): here,
    # not in the folder a runner on this machine would use.
    was = Application.get_env(:loopyard_runner, :state_dir)
    Application.put_env(:loopyard_runner, :state_dir, Path.join(dir, "runner"))

    on_exit(fn ->
      if was,
        do: Application.put_env(:loopyard_runner, :state_dir, was),
        else: Application.delete_env(:loopyard_runner, :state_dir)
    end)

    {:ok, dir: dir}
  end

  defp relay(ctx, extra) do
    start_supervised!({Relay.Store, dir: ctx.dir})
    start_supervised!({Relay.Admission.Open, []})

    start_supervised!(
      {Relay.Server,
       [
         public_port: @public,
         tunnel_port: @tunnel,
         domain: "localhost",
         dir: Path.join(ctx.dir, "relay"),
         ip: {127, 0, 0, 1}
       ] ++ extra}
    )
  end

  defp attached do
    :ok = Remote.turn_on("127.0.0.1:#{@tunnel}", "studio", Relay.Server.pin())
    on_exit(fn -> Remote.turn_off() end)

    eventually(fn -> Remote.origin() end, "the server attaching to the relay")
  end

  # A machine joined with its own key, whose runner knows only the relay.
  defp runner_through_relay(pin) do
    {machine, link} = joined("far-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(machine.id) end)

    start_supervised!(
      {LoopyardRunner.Link,
       link
       |> Keyword.delete(:link)
       |> Keyword.merge(name: :far_link, pin: pin, relay: {"studio.localhost", @public})},
      id: :far_link
    )

    machine
  end

  @tag :relay
  test "a machine far away links to this server through the relay, by its key", ctx do
    test = self()
    relay(ctx, tap: fn _name, _way, data -> send(test, {:carried, data}) end)
    assert attached() == "https://studio.localhost:#{@public}"
    assert Loopyard.Remote.address() == "studio.localhost:#{@public}"

    machine = runner_through_relay(ServerKey.pin())

    eventually(
      fn ->
        match?(%{via: :relayed}, Enum.find(Machines.list(), &(&1.machine.id == machine.id)))
      end,
      "the machine attaching through the relay"
    )

    # The relay carried the machine link sealed: it saw the hello name the
    # protocol (as it sees the server's name), and nothing of what was said.
    carried = carried()
    assert carried =~ "loopyard.wire"
    refute carried =~ machine.name

    # The page that shows the code offers the relay's address first.
    assert [{"https://studio.localhost:4991", "Anywhere"} | _] = Loopyard.Connect.addresses()
  end

  @tag :relay
  test "the join line works through the relay, and gives the relay to the runner", ctx do
    relay(ctx, [])
    attached()

    assert {:ok, 200, script} =
             LoopyardRunner.Fetch.request(
               "https://studio.localhost:#{@public}",
               ServerKey.pin(),
               "GET",
               "/machines/join/" <> Machines.invite()
             )

    assert script =~ "url='https://studio.localhost:#{@public}'"
    assert script =~ "--relay 'studio.localhost:#{@public}'"
  end

  @tag :relay
  test "the choice is kept for the next start, and turning it off forgets it", ctx do
    relay(ctx, [])
    attached()
    assert %{"relay" => "127.0.0.1:4992", "name" => "studio"} = Loopyard.Settings.get("remote")

    assert :ok = Remote.turn_off()
    assert Remote.status() == nil
    assert Remote.origin() == nil
    assert Loopyard.Settings.get("remote") == nil
  end

  test "a TLS hello is read for the protocols it names, and nothing else is" do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, port} = :inet.port(listen)

    hello = fn protocols ->
      opts = [
        verify: :verify_none,
        versions: [:"tlsv1.3"],
        server_name_indication: ~c"studio.test"
      ]

      opts = if protocols == [], do: opts, else: [alpn_advertised_protocols: protocols] ++ opts
      Task.start(fn -> :ssl.connect(~c"127.0.0.1", port, opts, 2_000) end)
      {:ok, socket} = :gen_tcp.accept(listen, 2_000)
      {:ok, first} = Relay.Hello.read(&:gen_tcp.recv(socket, 0, &1), 2_000)
      :gen_tcp.close(socket)
      first
    end

    assert Relay.Hello.alpn(hello.(["loopyard.wire"])) == ["loopyard.wire"]
    assert Relay.Hello.alpn(hello.(["acme-tls/1", "h2"])) == ["acme-tls/1", "h2"]
    assert Relay.Hello.alpn(hello.([])) == []
    assert Relay.Hello.alpn("GET / HTTP/1.1\r\n\r\n") == []
    assert Relay.Hello.alpn(<<22, 3, 1, 0, 200, 1, 0>>) == []
  end

  test "words that are not a relay or a name are refused" do
    assert {:error, text} = Remote.turn_on("relay.example.com", "studio")
    assert text =~ "port"
    assert {:error, text} = Remote.turn_on("relay.example.com:4444", "My Studio")
    assert text =~ "lower-case"
    assert Remote.status() == nil
  end

  defp carried(so_far \\ "") do
    receive do
      {:carried, data} -> carried(so_far <> data)
    after
      50 -> so_far
    end
  end

  @tag :relay
  test "a relay that answers for this server itself learns nothing of the machine", ctx do
    test = self()
    relay(ctx, mitm: fn event -> send(test, {:mitm, event}) end)

    machine = runner_through_relay(ServerKey.pin())
    assert_receive {:mitm, {:handshake, "studio.localhost"}}, 5_000

    # The runner sees a key that is not the server's and stops before its
    # hello: all an impostor reads is Tether's opening (the protocol's name
    # and versions, and a random nonce), never the machine's name.
    Process.sleep(1_500)
    read = mitm_read()
    assert read =~ "loopyard.wire"
    refute read =~ machine.name
    refute read =~ "machine"
    refute Machines.attached?(machine.id)
  end

  defp mitm_read(so_far \\ "") do
    receive do
      {:mitm, {:read, data}} -> mitm_read(so_far <> data)
      {:mitm, _other} -> mitm_read(so_far)
    after
      50 -> so_far
    end
  end

  test "the flags that name a relay" do
    assert {:ok, [relay: {"relay.example.com", 4444}, name: "brad", relay_key: nil]} =
             Loopyard.CLI.relay(relay: "relay.example.com:4444", relay_name: "brad")

    assert :error = Loopyard.CLI.relay(relay: "relay.example.com", relay_name: "brad")
    # No name asked for: the relay gives one.
    assert {:ok, [relay: {"relay.example.com", 4444}, name: "", relay_key: nil]} =
             Loopyard.CLI.relay(relay: "relay.example.com:4444")

    assert :error = Loopyard.CLI.relay(relay: "relay.example.com:4444", relay_name: "Not A Label")

    assert {:server, _} = Loopyard.CLI.parse(~w(server start --relay relay.example.com:4444))

    assert {:error, text} =
             Loopyard.CLI.parse(~w(server start --relay relay.example.com))

    assert text =~ "--relay-name"
  end
end
