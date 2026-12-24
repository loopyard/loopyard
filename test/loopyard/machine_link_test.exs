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

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        runner = start_runner(Keyword.put(ctx.link, :pin, other), :wrong_pin)

        # It dials, sees a key that is not the one it joined, and the TLS
        # handshake ends there, again at each try.
        eventually(
          fn -> match?({:ok, %{dial_error: {:tls_alert, _}}}, peer_info(runner)) end,
          "the runner refusing the server"
        )

        eventually(fn -> :sys.get_state(runner).said != MapSet.new() end, "the runner saying so")
        Process.sleep(1_500)
        refute Machines.attached?(ctx.machine.id)
        stop_supervised!(:wrong_pin)
      end)

    # Said once, however often it tried.
    assert length(String.split(log, "did not prove it holds the key")) == 2
  end

  # A server is held to its pin inside the TLS handshake: in TLS 1.3 the
  # server's certificate comes before the client's, so what answers with
  # another key never sees this machine's certificate. The same server
  # with the right key does, which shows the stand-in would see it.
  test "what answers with another key never sees the machine's certificate", ctx do
    test = self()

    serve = fn shows ->
      {:ok, listen} =
        :ssl.listen(
          0,
          [
            :binary,
            ip: {127, 0, 0, 1},
            active: false,
            versions: [:"tlsv1.3"],
            verify: :verify_peer,
            cacerts: [],
            fail_if_no_peer_cert: false,
            verify_fun:
              {fn certificate, _event, state ->
                 send(test, {:shown, :public_key.pkix_encode(:OTPCertificate, certificate, :otp)})
                 {:valid, state}
               end, nil}
          ] ++ shows
        )

      spawn_link(fn -> accepting(listen) end)
      {:ok, {_ip, port}} = :ssl.sockname(listen)
      {"127.0.0.1", port}
    end

    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")

    # Another key: refused before the runner shows anything.
    impostor = Tether.Authority.new("impostor")

    ExUnit.CaptureLog.capture_log(fn ->
      at = serve.(certs_keys: [%{cert: impostor.certificate, key: {:ECPrivateKey, impostor.key}}])
      runner = start_runner(Keyword.put(ctx.link, :link, at), :impostor)
      eventually(fn -> :sys.get_state(runner).said != MapSet.new() end, "the runner refusing it")
      stop_supervised!(:impostor)
    end)

    refute_received {:shown, _}

    # This server's own key: shown it, as TLS does.
    ExUnit.CaptureLog.capture_log(fn ->
      at = serve.(certfile: ServerKey.certfile(), keyfile: ServerKey.keyfile())
      start_runner(Keyword.put(ctx.link, :link, at), :right_key)
      assert_receive {:shown, shown}, 5_000
      assert shown == ctx.link[:key].certificate
      stop_supervised!(:right_key)
    end)
  end

  test "a client showing a machine's certificate without its key is refused", ctx do
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")

    # The machine's certificate is no secret: anything it was shown to has it.
    stranger = machine_key()

    {:ok, client} =
      Tether.connect(
        transport: :tls,
        host: "127.0.0.1",
        port: RunnerLink.link_port(),
        anyone: true,
        socket: [
          certs_keys: [%{cert: ctx.link[:key].certificate, key: {:ECPrivateKey, stranger.key}}]
        ],
        protocol: Loopyard.Wire.Shapes.protocol(),
        versions: Loopyard.Wire.Shapes.versions(),
        handler: Probe,
        hello: %{machine: ctx.machine.name}
      )

    eventually(
      fn -> match?({:ok, %{dial_error: {:tls_alert, _}}}, Tether.info(client)) end,
      "the TLS handshake refusing it"
    )

    Process.sleep(500)
    refute Machines.attached?(ctx.machine.id)
    Tether.stop(client)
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

  # A Tether client as a runner of another build: it says hello with
  # another wire version as soon as it is up.
  defp old_runner(key, name, run) do
    hello = if run, do: %{machine: name, run: run}, else: %{machine: name}

    {:ok, client} =
      Tether.connect(
        transport: :tls,
        host: "127.0.0.1",
        port: RunnerLink.link_port(),
        anyone: true,
        socket:
          [certs_keys: LoopyardRunner.MachineKey.certs_keys(key)] ++
            LoopyardRunner.Link.held_to(ServerKey.pin(), {self(), "here"}),
        protocol: Loopyard.Wire.Shapes.protocol(),
        versions: Loopyard.Wire.Shapes.versions(),
        handler: Probe,
        assigns: %{test: self()},
        hello: hello
      )

    eventually(fn -> match?({:ok, %{status: :up}}, Tether.info(client)) end, "the link up")
    :ok = Tether.cast(client, {:hello, name, Loopyard.Wire.version() - 1, [], %{}})
    client
  end

  test "a runner of another version is told the server's, and the machine says so", ctx do
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")
    on_exit(fn -> RunnerLink.forget_turned_away() end)
    Machines.subscribe()

    client = old_runner(ctx.link[:key], ctx.machine.name, "old-run")
    assert_receive {:said, {:unwelcome, version}}, 5_000
    assert version == Loopyard.Wire.version()

    eventually(
      fn -> Enum.find(Machines.list(), &(&1.machine.id == ctx.machine.id)).outdated end,
      "the machine showing as needing an update"
    )

    Tether.stop(client)

    # The same run asking again is told again, so it can still bring
    # itself up to date: let in beside the machine's seat, never to it.
    client = old_runner(ctx.link[:key], ctx.machine.name, "old-run")
    assert_receive {:said, {:unwelcome, _}}, 5_000
    refute Machines.attached?(ctx.machine.id)
    Tether.stop(client)
  end

  test "a runner from before runs, turned away, holds back no other machine's", ctx do
    on_exit(fn -> RunnerLink.forget_turned_away() end)
    {other, other_link} = joined("other-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(other.id) end)

    client = old_runner(ctx.link[:key], ctx.machine.name, nil)
    assert_receive {:said, {:unwelcome, _}}, 5_000
    Tether.stop(client)

    client = old_runner(other_link[:key], other.name, nil)
    assert_receive {:said, {:unwelcome, _}}, 5_000
    Tether.stop(client)

    eventually(
      fn -> Enum.find(Machines.list(), &(&1.machine.id == other.id)).outdated end,
      "the other machine showing as needing an update"
    )
  end

  test "a join code works once, and joining again with the same key is the same machine" do
    key = machine_key()
    code = Machines.invite()
    assert {:ok, nil} = Machines.invitation(code)
    assert {:ok, machine} = join_now(code, "  Mac mini  ", key.certificate)
    on_exit(fn -> Machines.remove(machine.id) end)
    assert machine.name == "Mac mini"
    assert machine.key == Loopyard.Pin.of_cert(key.certificate)
    assert Machines.invitation(code) == :error
    # The same runner asking again with its code: it is that machine.
    assert {:ok, %{id: id}} = Machines.ask(code, "Mac mini", key.certificate)
    assert id == machine.id
    # Another key with the spent code: nothing.
    assert {:error, _} = join_now(code, "Mac mini", machine_key().certificate)

    # The line run twice on one machine: one machine.
    assert {:ok, again} = join_now(Machines.invite(), "Other name", key.certificate)
    assert again.id == machine.id
    assert Enum.count(Machines.list(), &(&1.machine.key == machine.key)) == 1

    # A code made for it takes a new key, and the old one no longer is it.
    fresh = machine_key()
    assert {:ok, moved} = join_now(Machines.invite(machine.id), "x", fresh.certificate)
    assert moved.id == machine.id
    assert Machines.by_key(Loopyard.Pin.of_cert(key.certificate)) == nil
    assert Machines.by_key(Loopyard.Pin.of_cert(fresh.certificate)).id == machine.id

    assert {:error, _} = join_now(Machines.invite(), "x", "not a certificate")
    assert {:error, _} = join_now(Machines.invite(), "  ", fresh.certificate)
  end

  test "two runners joining with one code at once: exactly one joins" do
    code = Machines.invite()
    keys = for _ <- 1..8, do: machine_key()

    results =
      keys
      |> Task.async_stream(&join_now(code, "Racer", &1.certificate), max_concurrency: 8)
      |> Enum.map(fn {:ok, result} -> result end)

    assert [{:ok, machine}] = Enum.filter(results, &match?({:ok, _}, &1))
    on_exit(fn -> Machines.remove(machine.id) end)
    assert Enum.count(results, &match?({:error, _}, &1)) == 7
    assert Enum.count(Machines.list(), &(&1.machine.name == "Racer")) == 1
  end

  test "a newer line for the same purpose cancels the one before; others are left alone", ctx do
    first = Machines.invite()
    other = Machines.invite(ctx.machine.id)
    second = Machines.invite(nil, first)
    assert Machines.invitation(first) == :error
    assert {:ok, nil} = Machines.invitation(second)

    # A line for something else is not this one's to cancel.
    assert {:ok, again} = Machines.invitation(Machines.invite(ctx.machine.id, second))
    assert again.id == ctx.machine.id
    assert {:ok, nil} = Machines.invitation(second)

    # One for this machine again replaces the one before for it.
    third = Machines.invite(ctx.machine.id, other)
    assert Machines.invitation(other) == :error
    assert {:ok, %{id: id}} = Machines.invitation(third)
    assert id == ctx.machine.id
  end

  test "a removed machine's runner is told, stops, and its agents are told it went", ctx do
    agent = agent(ctx)
    assert Agents.view(agent.id).status.online
    peer = Machines.runner(ctx.machine.id)
    ref = Process.monitor(peer)
    runner = Process.whereis(LoopyardRunner.Link)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        :ok = Machines.remove(ctx.machine.id)
        refute Machines.attached?(ctx.machine.id)
        assert_receive {:DOWN, ^ref, _, _, _}, 5_000
        eventually(fn -> not Agents.view(agent.id).status.online end, "its agent told")
        # Told before its link closed: it dials no more.
        eventually(fn -> :sys.get_state(runner).removed end, "the runner told")
      end)

    assert log =~ "runner: #{Loopyard.name()} removed this Mac."
    state = :sys.get_state(runner)
    assert state.peer == nil and state.on == nil
    Process.sleep(1_500)
    assert :sys.get_state(runner).peer == nil
    refute Machines.attached?(ctx.machine.id)
  end

  test "the program is handed a removal, with the server's name, to stop by", ctx do
    test = self()
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the first runner gone")

    ExUnit.CaptureLog.capture_log(fn ->
      start_runner(Keyword.put(ctx.link, :gone, &send(test, {:gone, &1})), :told)
      eventually(fn -> Machines.attached?(ctx.machine.id) end, "attached")
      :ok = Machines.remove(ctx.machine.id)
      assert_receive {:gone, name}, 5_000
      assert name == Loopyard.name()
    end)
  end

  test "a runner whose key is not known says so once, plainly, and asks again only slowly",
       ctx do
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the first runner gone")
    stranger = Keyword.merge(ctx.link, key: machine_key(), unknown_ms: 1_500, server: "Studio")

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        runner = start_runner(stranger, :stranger)
        eventually(fn -> :sys.get_state(runner).unknown != false end, "the runner refused")
        # Let go between asks: nothing dials until the wait is over.
        assert :sys.get_state(runner).peer == nil
        # Asks again after the wait, and is refused again, said no more.
        eventually(fn -> :sys.get_state(runner).peer != nil end, "asking again")
        eventually(fn -> :sys.get_state(runner).peer == nil end, "refused again")
        stop_supervised!(:stranger)
      end)

    assert [_, _] = String.split(log, "does not know this Mac's key")
    assert log =~ "Studio does not know this Mac's key, so it is not let in"
    assert log =~ "Asking again every"
  end

  test "a key given to another machine is let go as the machine it was", ctx do
    # Another machine here; a line made for it is run on the machine
    # holding the test machine's key (set up again, the old hardware moved).
    {other, _link} = joined("other-#{System.unique_integer([:positive])}")
    on_exit(fn -> Machines.remove(other.id) end)
    peer = Machines.runner(ctx.machine.id)
    ref = Process.monitor(peer)

    assert {:ok, moved} =
             join_now(Machines.invite(other.id), "x", ctx.link[:key].certificate)

    assert moved.id == other.id
    refute Machines.attached?(ctx.machine.id)
    assert Machines.get(ctx.machine.id).key == nil
    assert_receive {:DOWN, ^ref, _, _, _}, 5_000

    # The runner holding that key comes back as the machine it now is.
    eventually(fn -> Machines.attached?(other.id) end, "the key's runner back as the other")
    refute Machines.attached?(ctx.machine.id)
  end

  # A connection that takes its time over TLS, and then says nothing,
  # holds a slot five seconds in all, not Tether's ten (each of its steps
  # may take five).
  test "a slow connection is let go five seconds after it came", ctx do
    assert held(RunnerLink.link_port(), ctx.link[:key]) < 7_000
  end

  # How long a connection to `port` that takes its time over TLS, and then
  # says nothing, is held before the server closes it.
  defp held(port, key) do
    started = System.monotonic_time(:millisecond)
    {:ok, tcp} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])
    Process.sleep(3_500)

    {:ok, socket} =
      :ssl.connect(
        tcp,
        [:binary, active: false, versions: [:"tlsv1.3"], verify: :verify_none] ++
          [certs_keys: LoopyardRunner.MachineKey.certs_keys(key)],
        5_000
      )

    assert closed(socket, 9_000)
    System.monotonic_time(:millisecond) - started
  end

  # Whether the server closes `socket` within `ms`, whatever it says first.
  defp closed(socket, ms) do
    case :ssl.recv(socket, 0, ms) do
      {:ok, _said} -> closed(socket, ms)
      {:error, :closed} -> true
      {:error, _} -> false
    end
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

    test "remote access lapsing lets relayed machines go, to meet the door; direct stay", ctx do
      # Never heard from the shop: open, so it links through the relay.
      relayed_runner(ctx, return_ms: 300)
      eventually(fn -> m(ctx).via == :relayed end, "the machine attaching through the relay")

      {near, near_link} = joined("near-#{System.unique_integer([:positive])}")
      on_exit(fn -> Machines.remove(near.id) end)
      start_runner(near_link, :near)
      eventually(fn -> Machines.attached?(near.id) end, "a machine attaching directly")

      # The shop answers a receipt with no place: nothing covers machines.
      shop = fn conn, _opts ->
        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(200, Jason.encode!(%{place: nil, reason: nil}))
      end

      bandit =
        start_supervised!({Bandit, plug: shop, port: 0, ip: {127, 0, 0, 1}, startup_log: false})

      {:ok, {_ip, port}} = ThousandIsland.listener_info(bandit)

      Application.put_env(:loopyard, :gateway, %{
        relay: "127.0.0.1:1",
        key: nil,
        shop: "http://127.0.0.1:#{port}"
      })

      on_exit(fn -> Application.delete_env(:loopyard, :gateway) end)

      ExUnit.CaptureLog.capture_log(fn ->
        assert {:ok, %{place: nil}} =
                 Loopyard.Remote.Shop.subscribed([String.duplicate("r", 300)], "p")

        refute Paid.machines?()

        # Let go at once, and turned away as it links back.
        eventually(
          fn -> m(ctx).refused == :needs_remote_access end,
          "the relayed machine refused"
        )

        refute Machines.attached?(ctx.machine.id)
        assert Machines.attached?(near.id)
        stop_supervised!(:relayed_runner)
      end)
    end

    test "a slow relayed connection is let go five seconds after it came", ctx do
      {_host, port} = ctx.relay
      assert held(port, ctx.link[:key]) < 7_000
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

  describe "the machine link's addresses" do
    # The server says every address its machine link is at
    # (`{:link_at, _}`); the runner keeps them (`LoopyardRunner.LinkAt`)
    # and dials each in turn, the one that last worked first. The listener
    # here is on loopback, so what answers at an address is played by
    # listeners the test holds: one that takes the connection and never
    # answers (a dead or hostile address), one with another key, and the
    # real one.
    setup ctx do
      dir = Path.join(System.tmp_dir!(), "link-at-#{System.unique_integer([:positive])}")
      was = Application.get_env(:loopyard_runner, :state_dir)
      Application.put_env(:loopyard_runner, :state_dir, dir)

      on_exit(fn ->
        Application.put_env(:loopyard_runner, :state_dir, was)
        File.rm_rf(dir)
      end)

      stop_supervised!(LoopyardRunner.Link)
      eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")
      {:ok, real: {"127.0.0.1", RunnerLink.link_port()}}
    end

    defp m_of(ctx), do: Enum.find(Machines.list(), &(&1.machine.id == ctx.machine.id))

    # Takes connections and says nothing: TCP is up, TLS never answers.
    defp silent do
      {:ok, listen} =
        :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, backlog: 64])

      {:ok, port} = :inet.port(listen)
      on_exit(fn -> :gen_tcp.close(listen) end)
      {"127.0.0.1", port}
    end

    # A port nothing listens at.
    defp closed do
      {:ok, spare} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
      {:ok, port} = :inet.port(spare)
      :gen_tcp.close(spare)
      {"127.0.0.1", port}
    end

    defp since(t0), do: System.monotonic_time(:millisecond) - t0

    test "the server says where it listens, as a runner attaches and when that changes", ctx do
      port = RunnerLink.link_port()

      # This machine's interfaces as the server reads them, as the test
      # says; the machine link as if it listened on every address.
      ifs = fn addrs ->
        {:ok,
         [
           {~c"lo0", [flags: [:up, :loopback], addr: {127, 0, 0, 1}]},
           {~c"en0", [flags: [:up]] ++ Enum.map(addrs, &{:addr, &1})}
         ]}
      end

      :persistent_term.put({__MODULE__, :interfaces}, ifs.([{10, 9, 0, 1}]))
      was_ip = Application.get_env(:loopyard, :link_ip)
      Application.put_env(:loopyard, :link_ip, {0, 0, 0, 0})

      Application.put_env(:loopyard, :interfaces, fn ->
        :persistent_term.get({__MODULE__, :interfaces})
      end)

      on_exit(fn ->
        if was_ip,
          do: Application.put_env(:loopyard, :link_ip, was_ip),
          else: Application.delete_env(:loopyard, :link_ip)

        Application.delete_env(:loopyard, :interfaces)
        :persistent_term.erase({__MODULE__, :interfaces})
        Machines.look_at_addresses()
      end)

      Machines.look_at_addresses()
      runner = start_runner(ctx.link, :told_links)
      eventually(fn -> m_of(ctx).via == :direct end, "the machine attaching directly")

      # Kept with the one it reached it at first.
      eventually(
        fn -> LoopyardRunner.LinkAt.kept() == [ctx.real, {"10.9.0.1", port}] end,
        "the runner keeping the server's address"
      )

      # A second card, and Tailscale: said again, Wi-Fi or a cable first.
      :persistent_term.put(
        {__MODULE__, :interfaces},
        ifs.([{100, 101, 7, 8}, {10, 9, 0, 1}, {10, 9, 0, 2}])
      )

      Machines.look_at_addresses()

      eventually(
        fn ->
          LoopyardRunner.LinkAt.kept() ==
            [ctx.real, {"10.9.0.1", port}, {"10.9.0.2", port}, {"100.101.7.8", port}]
        end,
        "the runner keeping the new addresses"
      )

      assert :sys.get_state(runner).link == ctx.real
    end

    test "a dead first address costs its share of the time, then the next is linked", ctx do
      dead = silent()

      opts =
        Keyword.merge(ctx.link,
          link: closed(),
          links: [dead, ctx.real],
          direct_ms: 3_000,
          address_ms: 1_000
        )

      t0 = System.monotonic_time(:millisecond)
      runner = start_runner(opts, :past_dead)

      eventually(
        fn -> m_of(ctx) && m_of(ctx).via == :direct end,
        "the machine attaching directly"
      )

      took = since(t0)

      # Three addresses share 3 s: one second at the dead one, then the
      # real one. The rest is the handshake, on a busy machine.
      assert took >= 1_000
      assert took < 1_000 + 4_000, "took #{took} ms"
      assert :sys.get_state(runner).link == ctx.real

      # It worked, so it comes first from now: kept, and dialled first at
      # the next start.
      assert [first | _] = LoopyardRunner.LinkAt.kept()
      assert first == ctx.real
      stop_supervised!(:past_dead)
      eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")

      opts = Keyword.put(opts, :links, LoopyardRunner.LinkAt.kept())
      t0 = System.monotonic_time(:millisecond)
      runner = start_runner(opts, :worked_first)
      assert :sys.get_state(runner).link == ctx.real

      eventually(
        fn -> m_of(ctx) && m_of(ctx).via == :direct end,
        "the machine attaching directly"
      )

      assert since(t0) < 1_000 + 4_000
    end

    test "what answers at a listed address without the server's key is shown nothing", ctx do
      test = self()
      impostor = Tether.Authority.new("impostor")

      {:ok, listen} =
        :ssl.listen(0, [
          :binary,
          ip: {127, 0, 0, 1},
          active: false,
          versions: [:"tlsv1.3"],
          verify: :verify_peer,
          cacerts: [],
          fail_if_no_peer_cert: false,
          verify_fun:
            {fn certificate, _event, state ->
               send(test, {:shown, :public_key.pkix_encode(:OTPCertificate, certificate, :otp)})
               {:valid, state}
             end, nil},
          certs_keys: [%{cert: impostor.certificate, key: {:ECPrivateKey, impostor.key}}]
        ])

      handshakes = self()

      spawn_link(fn ->
        Stream.repeatedly(fn -> :ssl.transport_accept(listen) end)
        |> Enum.each(fn
          {:ok, socket} ->
            send(handshakes, :knocked)
            _ = :ssl.handshake(socket, 5_000)

          _ ->
            Process.exit(self(), :normal)
        end)
      end)

      {:ok, {_ip, port}} = :ssl.sockname(listen)
      at = {"127.0.0.1", port}

      ExUnit.CaptureLog.capture_log(fn ->
        opts = Keyword.merge(ctx.link, links: [at, ctx.real], direct_ms: 2_000, address_ms: 1_000)
        runner = start_runner(opts, :past_impostor)
        assert_receive :knocked, 5_000

        eventually(
          fn -> m_of(ctx) && m_of(ctx).via == :direct end,
          "the machine attaching directly"
        )

        assert :sys.get_state(runner).link == ctx.real
        stop_supervised!(:past_impostor)
      end)

      refute_received {:shown, _}
      :ssl.close(listen)
    end

    test "with none answering it falls back to the relay, and comes back to an address learned there",
         ctx do
      start_supervised!(%{
        id: :relayed,
        start: {RunnerLink, :start_relayed, [ServerKey.certfile()]},
        type: :supervisor
      })

      relay = {"127.0.0.1", Tether.Listener.port(RunnerLink.relayed())}

      opts =
        Keyword.merge(ctx.link,
          link: closed(),
          links: [silent(), closed()],
          relay: relay,
          direct_ms: 1_500,
          address_ms: 1_000,
          # A minute: the move back is what it learned, not the next try.
          return_ms: 60_000
        )

      t0 = System.monotonic_time(:millisecond)

      ExUnit.CaptureLog.capture_log(fn ->
        runner = start_runner(opts, :both)
        eventually(fn -> m_of(ctx) && m_of(ctx).via == :relayed end, "the runner on the relay")
        took = since(t0)
        # Three addresses, a second each: three seconds, then the relay.
        assert took >= 3_000
        assert took < 3_000 + 5_000, "took #{took} ms"

        # The server's address changed: said over the relay, and the
        # runner moves to it directly at once, not in a minute.
        t1 = System.monotonic_time(:millisecond)

        :ok =
          Machines.send_to(ctx.machine.id, {:link_at, [LoopyardRunner.RelayAt.text(ctx.real)]})

        eventually(fn -> m_of(ctx) && m_of(ctx).via == :direct end, "the runner moving directly")
        assert since(t1) < 10_000
        assert LoopyardRunner.Link.way(runner) == :direct
        assert :sys.get_state(runner).link == ctx.real
        assert hd(LoopyardRunner.LinkAt.kept()) == ctx.real

        # The machine's page says the address in use, not the one it joined at.
        eventually(
          fn -> m_of(ctx).facts["link"] == LoopyardRunner.RelayAt.text(ctx.real) end,
          "the page told the address in use"
        )

        # A list longer than it keeps: only the first few.
        many = for n <- 1..16, do: "10.8.0.#{n}:4042"
        :ok = Machines.send_to(ctx.machine.id, {:link_at, many})

        eventually(
          fn -> length(:sys.get_state(runner).links) == LoopyardRunner.LinkAt.most() + 1 end,
          "the list bounded"
        )

        assert hd(:sys.get_state(runner).links) == ctx.real
        stop_supervised!(:both)
      end)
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

  defp accepting(listen) do
    with {:ok, socket} <- :ssl.transport_accept(listen) do
      _ = :ssl.handshake(socket, 5_000)
      accepting(listen)
    end
  end

  defp peer_info(runner) do
    case :sys.get_state(runner) do
      %{peer: peer} when is_pid(peer) -> Tether.info(peer)
      _ -> :none
    end
  end
end
