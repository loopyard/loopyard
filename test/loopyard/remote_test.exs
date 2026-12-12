defmodule Loopyard.RemoteTest do
  # A relay in this VM, this server attached to it, and the real runner link
  # dialling the server through the relay by name: every part is the code
  # that runs in production, on loopback.
  use Loopyard.Case, async: false

  alias Loopyard.{Remote, ServerKey}

  @public 4991
  @tunnel 4992

  setup do
    dir = Path.join(System.tmp_dir!(), "remote-test-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(dir) end)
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

  defp runner_through_relay(pin) do
    {:ok, {machine, token}} = Machines.create("far-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(machine.id) end)

    start_supervised!(
      {LoopyardRunner.Link,
       name: :far_link,
       url: "https://studio.localhost:#{@public}",
       pin: pin,
       token: token,
       machine: machine.name},
      id: :far_link
    )

    machine
  end

  @tag :relay
  test "a runner far away reaches this server through the relay, by its key", ctx do
    test = self()
    relay(ctx, tap: fn _name, _way, data -> send(test, {:carried, data}) end)
    assert attached() == "https://studio.localhost:#{@public}"

    machine = runner_through_relay(ServerKey.pin())
    eventually(fn -> Machines.attached?(machine.id) end, "the runner attaching through the relay")

    # The relay carried the join token and everything after it, sealed.
    assert_received {:carried, _}
    refute carried() =~ "x-loopyard-token"
    refute carried() =~ machine.name

    # The page that shows the code offers the relay's address first.
    assert [{"https://studio.localhost:4991", "Anywhere"} | _] = Loopyard.Connect.addresses()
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
  test "a relay that answers for this server itself gets nothing from the runner", ctx do
    test = self()
    relay(ctx, mitm: fn event -> send(test, {:mitm, event}) end)

    machine = runner_through_relay(ServerKey.pin())
    assert_receive {:mitm, {:handshake, "studio.localhost"}}, 5_000
    assert_receive {:mitm, {:refused, _}}, 5_000
    refute_received {:mitm, {:read, _}}
    refute Machines.attached?(machine.id)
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
