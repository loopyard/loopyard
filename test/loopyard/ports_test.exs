defmodule Loopyard.PortsTest do
  # The mothership's ports end to end: a real agent process on the test
  # runner, the runner's ports in this VM, the real link, and Loopyard's own
  # listening port carrying TCP to an echo server on the "far" side.
  use Loopyard.Case, async: false

  alias Loopyard.{Claude, Ports}

  import Phoenix.ConnTest, only: [get: 2]
  import Phoenix.LiveViewTest, only: [live: 2, has_element?: 3]
  @endpoint LoopyardWeb.Endpoint

  setup ctx do
    dir = Path.join(System.tmp_dir!(), "lyports-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)

    # The runner's side, as `loopyard runner start` has it, minus the check
    # that the asker is part of the agent's process (the runner's tests hold
    # that); the link is the one the case attached.
    start_supervised!(
      {LoopyardRunner.Ports, path: Path.join(dir, "ports.sock"), owns?: fn _, _ -> true end}
    )

    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> phase(agent.id) == :ready end, "the agent being ready")
    {:ok, agent: agent, proc: Agents.proc_id(Agents.get(agent.id))}
  end

  defp read_until(socket, text, so_far \\ "") do
    if String.contains?(so_far, text) do
      # A moment more, for anything that should not have followed.
      case :gen_tcp.recv(socket, 0, 300) do
        {:ok, more} -> {:ok, so_far <> more}
        _ -> {:ok, so_far}
      end
    else
      with {:ok, more} <- :gen_tcp.recv(socket, 0, 5_000),
           do: read_until(socket, text, so_far <> more)
    end
  end

  defp register(proc, port, name) do
    task = Task.async(fn -> LoopyardRunner.Ports.open(proc, port, name) end)
    Task.await(task, 15_000)
  end

  test "a registered port is given one of Loopyard's own and carries TCP both ways",
       %{agent: agent, proc: proc} = ctx do
    {listener, port} = echo_server()

    assert {:ok, text} = register(proc, port, "echo")
    [entry] = Ports.list()
    assert entry.listen in Ports.range()
    assert text =~ "http://localhost:#{entry.listen}"

    assert %{agent_id: id, machine_id: machine, port: ^port, name: "echo"} = entry
    assert id == agent.id and machine == ctx.machine.id
    # What listens there, as the runner found it.
    assert entry.pid == String.to_integer(System.pid())
    assert [%{listen: listen}] = Ports.for_agent(agent.id)
    assert listen == entry.listen

    {:ok, client} =
      :gen_tcp.connect({127, 0, 0, 1}, entry.listen, [:binary, active: false], 5_000)

    # Through the door first, as Loopyard's own look at a port goes, and
    # as an upgrade (a WebSocket's way): the one kind of connection that is
    # carried as it comes after its first request.
    upgrade =
      String.replace(
        Loopyard.Ports.Door.probe_request(),
        "\r\n\r\n",
        "\r\nUpgrade: echo\r\nConnection: Upgrade\r\n\r\n"
      )

    :ok = :gen_tcp.send(client, upgrade)
    {:ok, far} = :gen_tcp.accept(listener, 5_000)
    # What reaches the far side is the request without what got it through.
    {:ok, head} = :gen_tcp.recv(far, 0, 5_000)
    assert head =~ "GET / HTTP/1.1" and head =~ "Upgrade: echo"
    refute head =~ "x-loopyard-probe"
    echo(far)

    :ok = :gen_tcp.send(client, "ping")
    assert {:ok, "ping"} = :gen_tcp.recv(client, 4, 5_000)

    # More than the window holds, so both ends have to wait for each other.
    big = :crypto.strong_rand_bytes(2_000_000)
    :ok = :gen_tcp.send(client, big)
    assert {:ok, ^big} = :gen_tcp.recv(client, byte_size(big), 20_000)

    # Closing one end closes the other.
    :gen_tcp.close(client)
    eventually(fn -> not Process.alive?(far_reader()) end, "the far end closing")

    # And the other way: the far side closes, the client sees it.
    {:ok, client} =
      :gen_tcp.connect({127, 0, 0, 1}, entry.listen, [:binary, active: false], 5_000)

    :ok = :gen_tcp.send(client, Loopyard.Ports.Door.probe_request())
    {:ok, far} = :gen_tcp.accept(listener, 5_000)
    :gen_tcp.close(far)
    # Gone before a word of an answer: told so, then closed.
    assert {:ok, "HTTP/1.1 502" <> _} = :gen_tcp.recv(client, 0, 5_000)
    assert {:error, :closed} = :gen_tcp.recv(client, 0, 5_000)

    # Both were Loopyard's own look, which is nobody using the port.
    refute Map.has_key?(Ports.visits(), entry.listen)
  end

  test "a dev server that does not answer, or is not there, is said so rather than left hanging",
       %{proc: proc} do
    Application.put_env(:loopyard, :port_answer_ms, 300)
    on_exit(fn -> Application.delete_env(:loopyard, :port_answer_ms) end)

    {listener, port} = echo_server()
    assert {:ok, _} = register(proc, port, "web")
    [entry] = Ports.list()

    page =
      Phoenix.ConnTest.build_conn()
      |> Loopyard.TestSession.conn()
      |> Phoenix.ConnTest.dispatch(LoopyardWeb.Endpoint, :get, "/inference")

    key = LoopyardWeb.Session.name(:http)
    session = page.resp_cookies[key].value

    ask = fn ->
      {:ok, client} =
        :gen_tcp.connect({127, 0, 0, 1}, entry.listen, [:binary, active: false], 5_000)

      :ok =
        :gen_tcp.send(
          client,
          "GET / HTTP/1.1\r\nHost: localhost:#{entry.listen}\r\nCookie: #{key}=#{session}\r\n\r\n"
        )

      client
    end

    # Taken in, and never answered: a page saying so, soon.
    client = ask.()
    {:ok, _far} = :gen_tcp.accept(listener, 5_000)
    assert {:ok, answer} = :gen_tcp.recv(client, 0, 5_000)
    assert answer =~ "HTTP/1.1 504"
    assert answer =~ "isn't answering"

    # Nothing listening there any more: a page saying that, at once.
    :gen_tcp.close(listener)
    client = ask.()
    assert {:ok, answer} = :gen_tcp.recv(client, 0, 5_000)
    assert answer =~ "HTTP/1.1 502"
    assert answer =~ "Nothing answered"
  end

  test "a server from before requests were counted starts counting, and can go back" do
    before = %{ports: %{}, removed: MapSet.new()}
    {:ok, now} = Ports.code_change(1, before, nil)
    assert {:noreply, now} = Ports.handle_cast({:visited, 4100}, now)
    assert {:reply, %{4100 => bars}, now} = Ports.handle_call(:visits, self(), now)
    assert List.last(bars) == 1
    assert {:ok, ^before} = Ports.code_change({:down, 1}, now, before)
  end

  test "a port lets in only a signed-in device, and the dev server never sees Loopyard's session",
       %{proc: proc} do
    {listener, port} = echo_server()
    assert {:ok, _} = register(proc, port, "web")
    [%{listen: listen} = entry] = Ports.list()

    ask = fn headers ->
      {:ok, client} =
        :gen_tcp.connect({127, 0, 0, 1}, entry.listen, [:binary, active: false], 5_000)

      :ok =
        :gen_tcp.send(
          client,
          "GET /page HTTP/1.1\r\nHost: localhost:#{entry.listen}\r\n#{headers}\r\n"
        )

      client
    end

    # Nobody: a dead port, and nothing reaches the dev server.
    client = ask.("")
    assert {:ok, answer} = :gen_tcp.recv(client, 0, 5_000)
    assert answer == "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    assert {:error, :timeout} = :gen_tcp.accept(listener, 300)

    # A cookie that is not a session of ours: the same.
    client =
      ask.("Cookie: #{LoopyardWeb.Session.name(:http)}=made-up; theme=dark\r\n")

    assert {:ok, answer} = :gen_tcp.recv(client, 0, 5_000)
    assert answer =~ "HTTP/1.1 404"
    assert {:error, :timeout} = :gen_tcp.accept(listener, 300)

    # Turned away at the door is not a visit.
    refute Map.has_key?(Ports.visits(), entry.listen)

    # A signed-in browser: let through, with Loopyard's cookie taken off and
    # the dev server's own left alone.
    page =
      Phoenix.ConnTest.build_conn()
      |> Loopyard.TestSession.conn()
      |> Phoenix.ConnTest.dispatch(LoopyardWeb.Endpoint, :get, "/inference")

    session = page.resp_cookies[LoopyardWeb.Session.name(:http)].value

    client =
      ask.("Cookie: theme=dark; #{LoopyardWeb.Session.name(:http)}=#{session}\r\n")

    {:ok, far} = :gen_tcp.accept(listener, 5_000)
    {:ok, head} = :gen_tcp.recv(far, 0, 5_000)
    assert head =~ "GET /page HTTP/1.1"
    assert head =~ "Cookie: theme=dark\r\n"
    refute head =~ "loopyard2"
    refute head =~ session

    # The dev server would keep the connection open, and set a cookie of
    # Loopyard's: the visitor is told to close, and is not given the cookie.
    :ok =
      :gen_tcp.send(
        far,
        "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: keep-alive\r\n" <>
          "Set-Cookie: #{LoopyardWeb.Session.name(:http)}=theirs; Path=/\r\n" <>
          "Set-Cookie: __Host-loopyard_pass=theirs\r\nSet-Cookie: mine=1\r\n\r\nok"
      )

    {:ok, answer} = :gen_tcp.recv(client, 0, 5_000)
    assert answer =~ "HTTP/1.1 200 OK" and answer =~ "\r\n\r\nok"
    assert answer =~ "Connection: close" and answer =~ "Set-Cookie: mine=1"
    refute answer =~ "keep-alive" or answer =~ "theirs"

    # A second request on the same connection, which the door has not
    # read, never reaches the dev server: the connection ends instead.
    :gen_tcp.send(
      client,
      "GET /again HTTP/1.1\r\nHost: x\r\nCookie: #{LoopyardWeb.Session.name(:http)}=#{session}\r\n\r\n"
    )

    assert {:error, _} = :gen_tcp.recv(far, 0, 500)

    # A body goes to its stated length; one with no stated length is not carried.
    client =
      ask.("Cookie: #{LoopyardWeb.Session.name(:http)}=#{session}\r\nContent-Length: 5\r\n")

    :gen_tcp.send(client, "helloGET /smuggled HTTP/1.1\r\n\r\n")
    {:ok, far} = :gen_tcp.accept(listener, 5_000)
    {:ok, heard} = read_until(far, "hello")
    assert heard =~ "\r\n\r\nhello"
    refute heard =~ "smuggled"

    client =
      ask.(
        "Cookie: #{LoopyardWeb.Session.name(:http)}=#{session}\r\nTransfer-Encoding: chunked\r\n"
      )

    assert {:ok, "HTTP/1.1 411" <> _} = :gen_tcp.recv(client, 0, 5_000)

    # The two that reached the dev server are its activity, counted now.
    assert %{^listen => bars} = Ports.visits()
    assert length(bars) == 30 and Enum.sum(bars) == 2

    # A device that has been removed: its cookie stops working here too.
    {_person, device, secret} =
      Loopyard.TestSession.device("Gone #{System.unique_integer([:positive])}", "member")

    gone =
      Phoenix.ConnTest.build_conn()
      |> Plug.Test.init_test_session(%{"device" => secret})
      |> Phoenix.ConnTest.dispatch(LoopyardWeb.Endpoint, :get, "/inference")

    cookie = gone.resp_cookies[LoopyardWeb.Session.name(:http)].value
    Loopyard.People.remove_device(device.id)
    client = ask.("Cookie: #{LoopyardWeb.Session.name(:http)}=#{cookie}\r\n")
    assert {:ok, answer} = :gen_tcp.recv(client, 0, 5_000)
    assert answer =~ "HTTP/1.1 404"
  end

  test "from another address the door speaks TLS with the server's key before anything else" do
    # A connection to one of this machine's own network addresses arrives
    # from that address, not from loopback: the door's TLS side, for real.
    {:ok, interfaces} = :inet.getifaddrs()
    lan = for {_, facts} <- interfaces, {:addr, {a, _, _, _} = ip} <- facts, a != 127, do: ip

    if lan != [] do
      {:ok, listener} = :gen_tcp.listen(0, [:binary, ip: {0, 0, 0, 0}, active: false])
      {:ok, port} = :inet.port(listener)
      test = self()

      door = fn ->
        spawn(fn ->
          {:ok, client} = :gen_tcp.accept(listener, 5_000)
          Loopyard.Ports.Door.run(client, fn far -> send(test, {:forwarded, far}) && :ok end)
        end)
      end

      ref = Process.monitor(door.())

      {:ok, tls} =
        :ssl.connect(
          hd(lan),
          port,
          [:binary, active: false, verify: :verify_none, log_level: :none],
          5_000
        )

      # The key shown is the server's own: what a runner or the app holds.
      {:ok, der} = :ssl.peercert(tls)
      assert Loopyard.Pin.matches?(der, Loopyard.ServerKey.pin())

      # Not signed in: a dead port over https, and nothing is forwarded.
      :ok = :ssl.send(tls, "GET / HTTP/1.1\r\nHost: 10.0.0.9:4100\r\n\r\n")
      assert {:ok, answer} = :ssl.recv(tls, 0, 5_000)
      assert answer =~ "HTTP/1.1 404" and not (answer =~ "Location")
      refute_received {:forwarded, _}
      assert_receive {:DOWN, ^ref, :process, _, _}, 5_000

      # TLS 1.3 and nothing older.
      ref = Process.monitor(door.())

      assert {:error, _} =
               :ssl.connect(
                 hd(lan),
                 port,
                 [versions: [:"tlsv1.2"], verify: :verify_none, log_level: :none],
                 5_000
               )

      assert_receive {:DOWN, ^ref, :process, _, _}, 5_000

      # Plain http from there gets nothing at all.
      ref = Process.monitor(door.())
      {:ok, plain} = :gen_tcp.connect(hd(lan), port, [:binary, active: false], 5_000)
      :ok = :gen_tcp.send(plain, "GET / HTTP/1.1\r\nHost: x\r\n\r\n")
      # A TLS alert or a closed connection: never an answer, never forwarded.
      refute match?({:ok, "HTTP" <> _}, :gen_tcp.recv(plain, 0, 15_000))
      refute_received {:forwarded, _}
      assert_receive {:DOWN, ^ref, :process, _, _}, 15_000
    end
  end

  test "a port is the same name at its own number at the relay, behind the same key and the app's pass",
       %{proc: proc} do
    {listener, port} = echo_server()
    assert {:ok, _} = register(proc, port, "web")
    [entry] = Ports.list()

    # This server is home.relay.test at a relay.
    :persistent_term.put({Loopyard.Remote, :host}, "home.relay.test")
    name = "home.relay.test"
    there = "https://home.relay.test:#{entry.listen}"

    on_exit(fn ->
      for key <- [:host, :ports, :browsers], do: :persistent_term.erase({Loopyard.Remote, key})
    end)

    # A relay that carries no ports, or not this one: nowhere there.
    assert Ports.reach(name, entry.listen, true) == nil
    :persistent_term.put({Loopyard.Remote, :ports}, (entry.listen + 1)..(entry.listen + 9))
    assert Ports.reach(name, entry.listen, true) == nil

    # The app is given the same name at the port's number; a browser only
    # once browsers are let in there at all.
    :persistent_term.put({Loopyard.Remote, :ports}, entry.listen..(entry.listen + 9))
    assert Ports.reach(name, entry.listen, true) == there
    assert Ports.reach(name, entry.listen, false) == nil
    :persistent_term.put({Loopyard.Remote, :browsers}, true)
    assert Ports.reach(name, entry.listen, false) == there
    :persistent_term.put({Loopyard.Remote, :browsers}, false)
    assert Ports.reach("10.0.0.9", entry.listen, true) == "https://10.0.0.9:#{entry.listen}"

    # Where the relay's visitors for it are taken, and nowhere for a port not served.
    assert {{127, 0, 0, 1}, entrance} = Ports.entrance(entry.listen)
    assert Ports.entrance(entry.listen + 1) == nil

    ask = fn name, headers ->
      {:ok, tls} =
        :ssl.connect(
          {127, 0, 0, 1},
          entrance,
          [
            :binary,
            active: false,
            verify: :verify_none,
            log_level: :none,
            server_name_indication: String.to_charlist(name)
          ],
          5_000
        )

      # From this machine, and in TLS all the same, with the server's own key.
      {:ok, der} = :ssl.peercert(tls)
      assert Loopyard.Pin.matches?(der, Loopyard.ServerKey.pin())
      :ssl.send(tls, "GET /page HTTP/1.1\r\nHost: #{name}:#{entry.listen}\r\n#{headers}\r\n")
      tls
    end

    # Nobody: a dead port, and nothing is carried.
    tls = ask.(name, "")
    assert {:ok, answer} = :ssl.recv(tls, 0, 5_000)
    assert answer =~ "HTTP/1.1 404" and not (answer =~ "Location")
    assert {:error, :timeout} = :gen_tcp.accept(listener, 300)

    # A name that is not this server's: closed, nothing said.
    for other <- ["other.relay.test", "#{entry.listen}-home.relay.test"] do
      tls = ask.(other, "")
      assert {:error, _} = :ssl.recv(tls, 0, 5_000)
    end

    # The app's pass: let through, and taken off what the dev server sees.
    {person, device, _secret} =
      Loopyard.TestSession.device("App #{System.unique_integer([:positive])}", "member")

    install = String.duplicate("a", 32)
    Loopyard.People.installed(device, install)
    _ = person
    pass = Loopyard.People.pass_for(Loopyard.People.device(device.id))
    cookie = "__Host-loopyard_pass=key.#{pass}; _loopyard_install=#{install}"

    # Shown by another copy of the app, it is nobody's.
    tls =
      ask.(
        name,
        "Cookie: __Host-loopyard_pass=key.#{pass}; _loopyard_install=#{String.duplicate("b", 32)}\r\n"
      )

    assert {:ok, answer} = :ssl.recv(tls, 0, 5_000)
    assert answer =~ "HTTP/1.1 404"
    _tls = ask.(name, "Cookie: theme=dark; #{cookie}\r\n")
    {:ok, far} = :gen_tcp.accept(listener, 5_000)
    {:ok, head} = :gen_tcp.recv(far, 0, 5_000)
    assert head =~ "GET /page HTTP/1.1"
    assert head =~ "Cookie: theme=dark\r\n"
    refute head =~ pass

    # The device removed, its pass is worth nothing.
    Loopyard.People.remove_device(device.id)
    tls = ask.(name, "Cookie: #{cookie}\r\n")
    assert {:ok, answer} = :ssl.recv(tls, 0, 5_000)
    assert answer =~ "HTTP/1.1 404"
  end

  test "a port is given the number it had before Loopyard started again",
       %{agent: agent, proc: proc} = ctx do
    {_one, first} = echo_server()
    {_two, second} = echo_server()

    # What an earlier run of Loopyard kept: this agent's port at the last
    # number of the range, far from where a fresh one would be put.
    _..last//_ = Ports.range()
    file = Loopyard.path("ports.json")
    on_exit(fn -> File.rm(file) end)
    File.write!(file, Jason.encode!(%{"#{ctx.machine.id}/#{agent.id}/#{second}" => last}))

    assert {:ok, _} = register(proc, first, "first")
    assert {:ok, _} = register(proc, second, "second")
    now = Map.new(Ports.list(), &{&1.port, &1.listen})
    assert now[second] == last
    # One with no number kept takes a free one, never one kept for another.
    assert now[first] in Ports.range() and now[first] != last

    # Both are kept for next time.
    kept = file |> File.read!() |> Jason.decode!()
    assert kept["#{ctx.machine.id}/#{agent.id}/#{first}"] == now[first]
    assert kept["#{ctx.machine.id}/#{agent.id}/#{second}"] == last
  end

  test "a number kept from a run with another range is dropped, and one from this range given",
       %{agent: agent, proc: proc} = ctx do
    {_one, port} = echo_server()

    # Kept by a run started with another `--ports`: a number free here, but
    # outside this run's range.
    {_free, outside} = echo_server()
    refute outside in Ports.range()
    file = Loopyard.path("ports.json")
    on_exit(fn -> File.rm(file) end)
    key = "#{ctx.machine.id}/#{agent.id}/#{port}"
    File.write!(file, Jason.encode!(%{key => outside}))

    assert {:ok, _} = register(proc, port, "web")
    [entry] = Ports.list()
    assert entry.listen in Ports.range()
    assert (file |> File.read!() |> Jason.decode!())[key] == entry.listen
  end

  test "a number no browser opens is never given, and one kept is changed",
       %{agent: agent, proc: proc} = ctx do
    {_one, port} = echo_server()
    was = Application.get_env(:loopyard, :ports)
    # 6665 to 6669 are refused by every browser, as 4190 is.
    Application.put_env(:loopyard, :ports, 6665..6672)
    file = Loopyard.path("ports.json")

    on_exit(fn ->
      if was,
        do: Application.put_env(:loopyard, :ports, was),
        else: Application.delete_env(:loopyard, :ports)

      File.rm(file)
    end)

    key = "#{ctx.machine.id}/#{agent.id}/#{port}"
    File.write!(file, Jason.encode!(%{key => 6667}))

    assert {:ok, _} = register(proc, port, "web")
    assert [%{listen: listen}] = Ports.list()
    assert listen in 6670..6672
    assert (file |> File.read!() |> Jason.decode!())[key] == listen
  end

  test "Remove port forgets the number kept for it", %{agent: agent, proc: proc} = ctx do
    {_one, port} = echo_server()
    file = Loopyard.path("ports.json")
    on_exit(fn -> File.rm(file) end)
    key = "#{ctx.machine.id}/#{agent.id}/#{port}"

    assert {:ok, _} = register(proc, port, "web")
    [%{listen: listen}] = Ports.list()
    assert (file |> File.read!() |> Jason.decode!())[key] == listen

    :ok = Ports.remove(listen)
    assert Ports.list() == []
    refute Map.has_key?(file |> File.read!() |> Jason.decode!(), key)
  end

  test "read through the relay, the list says the app opens a port only if the relay carries it",
       %{proc: proc} do
    {_listener, port} = echo_server()
    assert {:ok, _} = register(proc, port, "web")
    [%{listen: listen}] = Ports.list()

    # This server at a relay that lets browsers in, read there by one.
    :persistent_term.put({Loopyard.Remote, :host}, "home.relay.test")
    :persistent_term.put({Loopyard.Remote, :browsers}, true)

    on_exit(fn ->
      for key <- [:host, :ports, :browsers], do: :persistent_term.erase({Loopyard.Remote, key})
    end)

    conn = Loopyard.TestSession.conn(Phoenix.ConnTest.build_conn())
    row = "#port-#{listen}"

    # The relay carries other numbers (a port kept from another range, or
    # a relay that carries none): no way in through it, for the app either,
    # and the list says where it does open.
    :persistent_term.put({Loopyard.Remote, :ports}, (listen + 1)..(listen + 9))
    refute Ports.in_app?("home.relay.test", listen)
    {:ok, view, _html} = live(conn, "https://home.relay.test/ports")
    assert has_element?(view, row, "Only on this server's network")
    refute has_element?(view, row, "In the Loopyard app")
    refute has_element?(view, row, "home.relay.test:#{listen}")
    {:ok, _one, html} = live(conn, "https://home.relay.test/ports/#{listen}")
    assert html =~ "this server&#39;s own network only"

    # Carried: it opens at the relay, for the app and this browser.
    :persistent_term.put({Loopyard.Remote, :ports}, listen..(listen + 9))
    assert Ports.in_app?("home.relay.test", listen)
    {:ok, view, _html} = live(conn, "https://home.relay.test/ports")
    assert has_element?(view, row, "home.relay.test:#{listen}")
    refute has_element?(view, row, "Only on this server's network")

    # Browsers off: this browser is not given it, the app is.
    :persistent_term.put({Loopyard.Remote, :browsers}, false)
    assert Ports.reach("home.relay.test", listen, false) == nil
    assert Ports.in_app?("home.relay.test", listen)
  end

  test "a port closes when the agent's process ends, and its address stops answering",
       %{agent: agent, proc: proc} do
    {_listener, port} = echo_server()
    assert {:ok, _} = register(proc, port, nil)
    [%{listen: listen}] = Ports.list()

    :ok = Agents.stop(agent.id)
    eventually(fn -> Ports.list() == [] end, "the port closing")

    assert {:error, :econnrefused} =
             :gen_tcp.connect({127, 0, 0, 1}, listen, [:binary, active: false], 2_000)
  end

  test "an agent started again has its port at the same number, but not one the person removed",
       %{agent: agent, proc: proc} do
    {_listener, port} = echo_server()
    assert {:ok, _} = register(proc, port, "shop")
    [%{listen: listen}] = Ports.list()

    :ok = Agents.stop(agent.id)
    eventually(fn -> Ports.list() == [] end, "the port closing")
    :ok = Agents.send_message(agent.id, "carry on")

    eventually(
      fn -> match?([%{listen: ^listen, port: ^port, name: "shop"}], Ports.list()) end,
      "the port being back",
      800
    )

    next = Agents.proc_id(Agents.get(agent.id))
    assert next != proc
    assert [%{proc: ^next}] = Ports.list()

    :ok = Ports.remove(listen)
    :ok = Agents.stop(agent.id)
    eventually(fn -> phase(agent.id) not in [:ready, :working] end, "the agent stopping", 800)
    :ok = Agents.send_message(agent.id, "and again")
    eventually(fn -> phase(agent.id) == :ready end, "the agent being ready", 800)
    Process.sleep(1_500)
    assert Ports.list() == []
  end

  test "a port is closed when the runner says so, and one no agent owns is not served",
       %{proc: proc} = ctx do
    {_listener, port} = echo_server()
    assert {:ok, _} = register(proc, port, "web")
    assert {:ok, _} = LoopyardRunner.Ports.close(proc, port)
    eventually(fn -> Ports.list() == [] end, "the port closing")

    Ports.from_runner(ctx.machine.id, {:port_opened, "nobody.1", 3000, %{}})
    Ports.from_runner(ctx.machine.id, {:port_opened, proc, 0, %{}})
    assert Ports.list() == []
  end

  test "Claude is given the runner's Loopyard tools only when the runner offers them", %{
    agent: agent
  } do
    mcp = %{
      "command" => "/usr/local/bin/loopyard",
      "args" => ["runner", "mcp", "--home", "/h"],
      "env" => %{}
    }

    spec = Claude.start_spec(agent, "tok", nil, {mcp, "abc.1"})

    ["--mcp-config=" <> json] = Enum.filter(spec.args, &String.starts_with?(&1, "--mcp-config="))

    assert %{
             "mcpServers" => %{
               "loopyard" => %{
                 "type" => "stdio",
                 "command" => "/usr/local/bin/loopyard",
                 "args" => ["runner", "mcp", "--home", "/h", "--agent", "abc.1"]
               }
             }
           } = Jason.decode!(json)

    assert "--allowedTools=mcp__loopyard__open_port,mcp__loopyard__close_port,mcp__loopyard__list_ports,mcp__loopyard__list_actions,mcp__loopyard__do_action,mcp__loopyard__confirm,mcp__loopyard__health,mcp__loopyard__list_agents,mcp__loopyard__send_message" in spec.args
    assert List.last(spec.args) =~ "open_port"

    # An older runner says nothing about tools, and nothing is added.
    # A tool waiting on the person is not ended for being quiet: both of
    # Claude Code's limits are a day, not its idle half hour.
    # And a busy machine has three minutes to start them, not 30 seconds.
    assert spec.env["MCP_TIMEOUT"] == "180000"
    assert spec.env["MCP_TOOL_TIMEOUT"] == "86400000"
    assert spec.env["CLAUDE_CODE_MCP_TOOL_IDLE_TIMEOUT"] == "86400000"

    # The brief asks for deletions Claude Code can check: an rm it cannot
    # (a variable path, after a cd) prompts the person even in bypass mode.
    assert List.last(spec.args) =~ ~s|"${DIR:?}"|

    # Handing anything to another session waits on the person, in every
    # permission mode.
    [settings] = spec.args |> Enum.drop_while(&(&1 != "--settings")) |> Enum.slice(1, 1)

    assert %{"permissions" => %{"ask" => ["SendMessage"], "deny" => deny}} =
             Jason.decode!(settings)

    assert "Bash(pkill * -P *)" in deny

    # The session goes by the agent's name and its id: found under the name
    # the person gave it, and addressed by an id no other agent has.
    assert [name] = spec.args |> Enum.drop_while(&(&1 != "--name")) |> Enum.slice(1, 1)
    assert name == "#{agent.name} (#{agent.id})"
    assert Claude.addressed(name) == agent.id
    assert Claude.addressed(name <> " [c631bf]") == agent.id
    assert Claude.addressed("remote-access") == nil

    plain = Claude.start_spec(agent, "tok", nil, {nil, "abc.1"})
    refute Enum.any?(plain.args, &String.starts_with?(&1, "--mcp-config"))
    refute List.last(plain.args) =~ "open_port"
  end

  defp echo_server do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, port} = :inet.port(listener)
    {listener, port}
  end

  test "what a dev server answers cannot have the browser forget Loopyard's sign-in" do
    {head, false} =
      Loopyard.Ports.Door.answer_head(
        "HTTP/1.1 200 OK\r\nClear-Site-Data: \"cookies\"\r\nContent-Type: text/plain"
      )

    head = IO.iodata_to_binary(head)
    refute head =~ ~r/clear-site-data/i
    assert head =~ "Content-Type: text/plain"
  end

  test "a visitor that says who it is a byte at a time is let go in time" do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, active: false, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(listener)
    {:ok, slow} = :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, active: false])
    {:ok, client} = :gen_tcp.accept(listener)
    test = self()

    door =
      spawn(fn ->
        receive do: (:go -> :ok)
        Loopyard.Ports.Door.run(client, fn _ -> send(test, :let_in) end, 1)
      end)

    ref = Process.monitor(door)
    :gen_tcp.controlling_process(client, door)
    send(door, :go)
    began = System.monotonic_time(:millisecond)

    dripping =
      spawn_link(fn ->
        for _ <- 1..40, do: {:gen_tcp.send(slow, "x"), Process.sleep(500)}
      end)

    assert_receive {:DOWN, ^ref, _, _, _}, 14_000
    assert System.monotonic_time(:millisecond) - began < 13_000
    refute_received :let_in
    Process.unlink(dripping)
    Process.exit(dripping, :kill)
  end

  test "a link in a moved folder climbs only at its beginning" do
    inside? = &LoopyardRunner.Pack.Format.inside?/2
    assert inside?.("a/b/l", "../../c")
    assert inside?.("l", "a/b")
    refute inside?.("l", "../c")
    # `p` may be a link to `.`: then this is above the folder.
    refute inside?.("l", "p/p/../../..")
    refute inside?.("l", "p/..")
  end

  defp far_reader, do: Process.get(:far_reader)

  defp echo(socket) do
    pid =
      spawn(fn ->
        receive do
          :go -> :ok
        end

        loop = fn loop ->
          case :gen_tcp.recv(socket, 0) do
            {:ok, data} ->
              :gen_tcp.send(socket, data)
              loop.(loop)

            _ ->
              :ok
          end
        end

        loop.(loop)
      end)

    :gen_tcp.controlling_process(socket, pid)
    send(pid, :go)
    Process.put(:far_reader, pid)
  end
end
