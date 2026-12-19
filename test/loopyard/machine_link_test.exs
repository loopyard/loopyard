defmodule Loopyard.MachineLinkTest do
  # The machine link: the server's Tether listener over TLS on loopback, and
  # the runner's real dialling code (`LoopyardRunner.Link`), each end known
  # by its key. One runner link per VM, so not async.
  use Loopyard.Case, async: false

  alias Loopyard.{RunnerLink, ServerKey, Settings}
  alias Loopyard.Remote.Paid

  @day 86_400_000

  defmodule Probe do
    # A runner of another build, as far as the server can tell: a Tether
    # client that says hello with another wire version and hands what the
    # server says to the test.
    @behaviour Tether.Handler
    @impl true
    def handle_cast(message, peer), do: send(peer.assigns.test, {:said, message})
  end

  defp start_runner(link, id) do
    start_supervised!({LoopyardRunner.Link, Keyword.put(link, :name, id)}, id: id)
  end

  test "a joined machine attaches over TLS, and an agent's message goes there and back", ctx do
    peer = Machines.runner(ctx.machine.id)
    assert is_pid(peer)

    assert [%{via: :direct, facts: facts}] =
             for(m <- Machines.list(), m.machine.id == ctx.machine.id, do: m)

    assert facts["link"] == "127.0.0.1:#{RunnerLink.link_port()}"
    assert facts["address"] == "127.0.0.1"

    [{_id, server_peer}] =
      Enum.filter(Tether.peers(RunnerLink.network()), fn {id, _} -> id == ctx.machine.id end)

    assert {:ok, %{link: :tls, status: :up, protocol: "loopyard.wire", hello: hello}} =
             Tether.info(server_peer)

    # Nothing secret is in what Tether keeps of the connection.
    assert Map.keys(hello) -- [:machine, :run, :rejoin] == []

    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> Enum.any?(said(agent.id), &(&1 =~ "echo:")) end, "an answer")
  end

  test "a runner holding another server's pin says nothing to this one", ctx do
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")

    other = "sha256//" <> Base.encode64(:crypto.strong_rand_bytes(32))
    refute other == ServerKey.pin()
    runner = start_runner(Keyword.put(ctx.link, :pin, other), :wrong_pin)

    # It dials, sees a key that is not the one it joined, and stops there.
    eventually(
      fn ->
        match?({:ok, %{dial_error: {:server_refused, :not_the_server}}}, peer_info(runner))
      end,
      "the runner refusing the server"
    )

    refute Machines.attached?(ctx.machine.id)
  end

  test "a key no machine joined with is turned away", ctx do
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")

    runner = start_runner(Keyword.put(ctx.link, :key, machine_key()), :stranger)

    eventually(
      fn -> match?({:ok, %{dial_error: {:refused, _}}}, peer_info(runner)) end,
      "the server refusing the runner"
    )

    refute Machines.attached?(ctx.machine.id)
  end

  test "a runner with no certificate is refused in the TLS handshake" do
    {:ok, client} =
      Tether.connect(
        transport: :tls,
        host: "127.0.0.1",
        port: RunnerLink.link_port(),
        anyone: true,
        protocol: Loopyard.Wire.Shapes.protocol(),
        versions: Loopyard.Wire.Shapes.versions(),
        handler: Probe,
        hello: %{machine: "nobody"}
      )

    eventually(
      fn -> match?({:ok, %{dial_error: {:tls_alert, _}}}, Tether.info(client)) end,
      "the TLS handshake refusing it"
    )

    Tether.stop(client)
  end

  test "a runner of another version is told the server's, and the machine says so", ctx do
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")
    Machines.subscribe()
    key = ctx.link[:key]
    pin = ServerKey.pin()

    {:ok, client} =
      Tether.connect(
        transport: :tls,
        host: "127.0.0.1",
        port: RunnerLink.link_port(),
        anyone: true,
        socket: [certs_keys: LoopyardRunner.MachineKey.certs_keys(key)],
        authenticate: LoopyardRunner.Link.pinned(pin, {self(), "here"}),
        protocol: Loopyard.Wire.Shapes.protocol(),
        versions: Loopyard.Wire.Shapes.versions(),
        handler: Probe,
        assigns: %{test: self()},
        hello: %{machine: ctx.machine.name, run: "old-run"}
      )

    eventually(fn -> match?({:ok, %{status: :up}}, Tether.info(client)) end, "the link up")
    :ok = Tether.cast(client, {:hello, ctx.machine.name, Loopyard.Wire.version() - 1, [], %{}})

    assert_receive {:said, {:unwelcome, version}}, 5_000
    assert version == Loopyard.Wire.version()

    eventually(
      fn -> Enum.find(Machines.list(), &(&1.machine.id == ctx.machine.id)).outdated end,
      "the machine showing as needing an update"
    )

    Tether.stop(client)
    RunnerLink.forget_turned_away()
  end

  test "a join code works once, and joining again with the same key is the same machine" do
    key = machine_key()
    code = Machines.invite()
    assert {:ok, nil} = Machines.invitation(code)
    assert {:ok, machine} = Machines.join(code, "  Mac mini  ", key.certificate)
    on_exit(fn -> Machines.remove(machine.id) end)
    assert machine.name == "Mac mini"
    assert machine.key == Loopyard.Pin.of_cert(key.certificate)
    assert Machines.invitation(code) == :error
    assert {:error, _} = Machines.join(code, "Mac mini", key.certificate)

    # The line run twice on one machine: one machine.
    assert {:ok, again} = Machines.join(Machines.invite(), "Other name", key.certificate)
    assert again.id == machine.id
    assert Enum.count(Machines.list(), &(&1.machine.key == machine.key)) == 1

    # A code made for it takes a new key, and the old one no longer is it.
    fresh = machine_key()
    assert {:ok, moved} = Machines.join(Machines.invite(machine.id), "x", fresh.certificate)
    assert moved.id == machine.id
    assert Machines.by_key(Loopyard.Pin.of_cert(key.certificate)) == nil
    assert Machines.by_key(Loopyard.Pin.of_cert(fresh.certificate)).id == machine.id

    assert {:error, _} = Machines.join(Machines.invite(), "x", "not a certificate")
    assert {:error, _} = Machines.join(Machines.invite(), "  ", fresh.certificate)
  end

  test "a runner turned away fetches the server's build, checks it starts, and puts it in place" do
    downloads = Loopyard.path("downloads")
    File.mkdir_p!(downloads)
    build = Path.join(downloads, LoopyardRunner.Update.build_name())
    File.write!(build, "#!/bin/sh\n[ \"$1\" = version ] && echo 'loopyard new'\n")
    on_exit(fn -> File.rm(build) end)

    dir = Path.join(System.tmp_dir!(), "update-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    exe = Path.join(dir, "loopyard")
    File.write!(exe, "old")

    url = "http://127.0.0.1:#{Application.get_env(:loopyard, :port)}"
    assert :ok = LoopyardRunner.Update.replace(exe, url, nil)
    assert File.read!(exe) == File.read!(build)
    refute File.exists?(exe <> ".new")

    # A build that does not start is not put in place.
    File.write!(build, "#!/bin/sh\nexit 3\n")
    File.write!(exe, "old")
    assert {:error, text} = LoopyardRunner.Update.replace(exe, url, nil)
    assert text =~ "did not start"
    assert File.read!(exe) == "old"
    refute File.exists?(exe <> ".new")
  end

  describe "through the relay" do
    # The relayed machine link as the server runs it with remote access on
    # (`RunnerLink.start_relayed/1`), dialled straight: what the relay does
    # in between (carry it sealed, by the protocol its hello names) is
    # `Loopyard.RemoteTest`'s, against a real relay.
    setup ctx do
      on_exit(fn ->
        Settings.put("remote_place", nil)
        Settings.put("remote_paid", nil)
      end)

      Settings.put("remote_place", nil)
      Settings.put("remote_paid", nil)

      start_supervised!(%{
        id: :relayed,
        start: {RunnerLink, :start_relayed, [ServerKey.certfile()]},
        type: :supervisor
      })

      stop_supervised!(LoopyardRunner.Link)
      eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")
      {:ok, relay: {"127.0.0.1", Tether.Listener.port(RunnerLink.relayed())}}
    end

    defp relayed_runner(ctx, extra \\ []) do
      # Under the runner's own name, which its processes send through.
      opts = ctx.link |> Keyword.delete(:link) |> Keyword.merge([relay: ctx.relay] ++ extra)
      start_supervised!({LoopyardRunner.Link, opts}, id: :relayed_runner)
    end

    defp m(ctx), do: Enum.find(Machines.list(), &(&1.machine.id == ctx.machine.id))

    test "a machine attaches with its own key, as through the relay", ctx do
      runner = relayed_runner(ctx)
      eventually(fn -> m(ctx).via == :relayed end, "the machine attaching through the relay")
      assert LoopyardRunner.Link.way(runner) == :relayed

      # What would say where it is on a network is not said: it is not on one.
      refute Map.has_key?(m(ctx).facts, "link")
      refute Map.has_key?(m(ctx).facts, "address")

      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "hello")
      eventually(fn -> Enum.any?(said(agent.id), &(&1 =~ "echo:")) end, "an answer")
    end

    test "a key no machine joined with is turned away", ctx do
      runner = relayed_runner(ctx, key: machine_key())

      eventually(
        fn -> match?({:ok, %{dial_error: {:refused, _}}}, peer_info(runner)) end,
        "the server refusing the runner"
      )

      refute Machines.attached?(ctx.machine.id)
    end

    test "only while remote access is paid for; directly, always", ctx do
      # The shop said this server's place is a subscriber's, and no owner pays.
      Settings.put("remote_place", %{
        "product" => nil,
        "until" => now() + @day,
        "for" => "subscriber"
      })

      refute Paid.machines?()

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          runner = relayed_runner(ctx, return_ms: 300)
          eventually(fn -> m(ctx).refused == :needs_remote_access end, "the page saying why")
          refute Machines.attached?(ctx.machine.id)

          # The runner was told, said why, and leaves the relay alone a while.
          eventually(fn -> :sys.get_state(runner).turned_away end, "the runner told")
          first = :sys.get_state(runner).relay_again

          # It asks again later, and is turned away again, without saying so again.
          eventually(fn -> :sys.get_state(runner).relay_again != first end, "a second try")
          refute LoopyardRunner.Link.up?(runner)
          stop_supervised!(:relayed_runner)
        end)

      assert length(String.split(log, "needs its remote access")) == 2

      # The same machine directly: let in, and the mark goes.
      start_runner(ctx.link, :direct_runner)
      eventually(fn -> m(ctx).via == :direct end, "the machine attaching directly")
      assert m(ctx).refused == nil
      stop_supervised!(:direct_runner)
      eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")

      # An owner pays: through the relay again, by itself.
      {owner, _device, _secret} = Loopyard.TestSession.device("Owner #{ctx.machine.id}", "owner")
      Paid.put(owner.id, "ai.loopyard.app.remote.monthly", now() + @day)
      assert Paid.machines?()
      relayed_runner(ctx, return_ms: 300)
      eventually(fn -> m(ctx).via == :relayed end, "the machine attaching through the relay")
    end

    test "a runner falls back to the relay, and back to the machine link when it answers", ctx do
      # Where the machine link will be: nothing answers there yet.
      {:ok, spare} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
      {:ok, port} = :inet.port(spare)
      :gen_tcp.close(spare)

      opts =
        ctx.link
        |> Keyword.merge(link: {"127.0.0.1", port}, relay: ctx.relay)
        |> Keyword.merge(direct_ms: 800, return_ms: 800)

      runner = start_runner(opts, :both_ways)
      eventually(fn -> m(ctx).via == :relayed end, "the runner falling back to the relay")

      # The machine link answers there now (carried on to the real one).
      {:ok, door} =
        :gen_tcp.listen(port, [:binary, ip: {127, 0, 0, 1}, active: false, reuseaddr: true])

      on_exit(fn -> :gen_tcp.close(door) end)
      forward(door, RunnerLink.link_port())

      eventually(fn -> m(ctx).via == :direct end, "the runner moving to the machine link")
      assert LoopyardRunner.Link.way(runner) == :direct
    end

    test "the server tells a runner where its relay is, and the runner keeps it", ctx do
      dir = Path.join(System.tmp_dir!(), "relay-at-#{System.unique_integer([:positive])}")
      was = Application.get_env(:loopyard_runner, :state_dir)
      Application.put_env(:loopyard_runner, :state_dir, dir)

      on_exit(fn ->
        if was,
          do: Application.put_env(:loopyard_runner, :state_dir, was),
          else: Application.delete_env(:loopyard_runner, :state_dir)

        :persistent_term.erase({Loopyard.Remote, :origin})
        Loopyard.broadcast("remote", :remote)
        File.rm_rf(dir)
      end)

      runner = start_runner(ctx.link, :told)
      eventually(fn -> m(ctx).via == :direct end, "the machine attaching directly")

      :persistent_term.put({Loopyard.Remote, :origin}, "https://studio.relay.test")
      Loopyard.broadcast("remote", :remote)

      eventually(fn -> LoopyardRunner.RelayAt.kept() == {"studio.relay.test", 443} end, "it kept")
      assert :sys.get_state(runner).relay == {"studio.relay.test", 443}

      # Remote access turned off: forgotten.
      :persistent_term.erase({Loopyard.Remote, :origin})
      Loopyard.broadcast("remote", :remote)
      eventually(fn -> LoopyardRunner.RelayAt.kept() == nil end, "it forgot")
    end
  end

  describe "who remote access covers" do
    setup do
      on_exit(fn ->
        Settings.put("remote_place", nil)
        Settings.put("remote_paid", nil)
      end)

      Settings.put("remote_paid", nil)
      :ok
    end

    test "machines are covered as the owners are" do
      # Never heard from the shop: open.
      Settings.put("remote_place", nil)
      assert Paid.machines?()

      # A place for everyone.
      Settings.put("remote_place", %{
        "product" => nil,
        "until" => now() + @day,
        "for" => "everyone"
      })

      assert Paid.machines?()

      # A subscriber's place: an owner's own subscription, with three days' grace.
      Settings.put("remote_place", %{
        "product" => nil,
        "until" => now() + @day,
        "for" => "subscriber"
      })

      refute Paid.machines?()

      {member, _, _} = Loopyard.TestSession.device("Member #{now()}", "member")
      Paid.put(member.id, "ai.loopyard.app.remote.monthly", now() + @day)
      refute Paid.machines?()

      {owner, _, _} = Loopyard.TestSession.device("Owner #{now()}", "owner")
      Paid.put(owner.id, "ai.loopyard.app.remote.monthly", now() - 2 * @day)
      assert Paid.machines?()
      Paid.put(owner.id, "ai.loopyard.app.remote.monthly", now() - 4 * @day)
      refute Paid.machines?()
    end
  end

  defp now, do: System.os_time(:millisecond)

  # Carries each connection accepted at `door` on to `port` on loopback.
  defp forward(door, port) do
    spawn_link(fn -> forwarding(door, port) end)
  end

  defp forwarding(door, port) do
    with {:ok, near} <- :gen_tcp.accept(door) do
      {:ok, far} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])

      pid =
        spawn(fn ->
          receive do
            :go -> Relay.Splice.run({:tcp, near}, {:tcp, far})
          end
        end)

      :ok = :gen_tcp.controlling_process(near, pid)
      :ok = :gen_tcp.controlling_process(far, pid)
      send(pid, :go)
      forwarding(door, port)
    end
  end

  defp peer_info(runner) do
    case :sys.get_state(runner) do
      %{peer: peer} when is_pid(peer) -> Tether.info(peer)
      _ -> :none
    end
  end
end
