defmodule Loopyard.MachineLinkTest do
  # The machine link: the server's Tether listener over TLS on loopback, and
  # the runner's real dialling code (`LoopyardRunner.Link`), each end known
  # by its key. One runner link per VM, so not async.
  use Loopyard.Case, async: false

  alias Loopyard.{RunnerLink, ServerKey}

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

  defp peer_info(runner) do
    case :sys.get_state(runner) do
      %{peer: peer} when is_pid(peer) -> Tether.info(peer)
      _ -> :none
    end
  end
end
