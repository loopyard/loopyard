defmodule Loopyard.PortGrantsTest do
  # A browser that is not signed in to Loopyard, let in to one forwarded port
  # by a ticket and then a grant (`Loopyard.Ports.Grants`), driven through
  # the door over real sockets, as `Loopyard.PortsTest` drives it.
  use Loopyard.Case, async: false

  alias Loopyard.Ports
  alias Loopyard.Ports.{Door, Grants}

  @dead "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"

  setup ctx do
    dir = Path.join(System.tmp_dir!(), "lygrants-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    # What one test counts against an address is not another's.
    Grants.forgive_all()
    on_exit(fn -> Grants.forgive_all() end)

    start_supervised!(
      {LoopyardRunner.Ports, path: Path.join(dir, "ports.sock"), owns?: fn _, _ -> true end}
    )

    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> phase(agent.id) == :ready end, "the agent being ready")
    {person, _device, _secret} = Loopyard.TestSession.device()

    {:ok, agent: agent, proc: Agents.proc_id(Agents.get(agent.id)), person: person}
  end

  defp register(proc, port, name) do
    task = Task.async(fn -> LoopyardRunner.Ports.open(proc, port, name) end)
    {:ok, _} = Task.await(task, 15_000)
    Enum.find(Ports.list(), &(&1.port == port))
  end

  defp server do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, port} = :inet.port(listener)
    {listener, port}
  end

  # One request to Loopyard's port `listen`, and all that comes back before
  # the door closes the connection (or `wait` ms pass with nothing more).
  defp ask(listen, target, headers \\ "", wait \\ 5_000) do
    {:ok, client} = :gen_tcp.connect({127, 0, 0, 1}, listen, [:binary, active: false], 5_000)

    :ok =
      :gen_tcp.send(
        client,
        "GET #{target} HTTP/1.1\r\nHost: localhost:#{listen}\r\n#{headers}\r\n"
      )

    read_all(client, "", wait)
  end

  defp read_all(client, so_far, wait) do
    case :gen_tcp.recv(client, 0, wait) do
      {:ok, more} -> read_all(client, so_far <> more, wait)
      _ -> so_far
    end
  end

  defp ticket_path(ticket), do: Grants.path() <> "?ticket=" <> ticket

  defp grant_from(answer, listen) do
    [_, value] = Regex.run(~r/Set-Cookie: _loopyard_port_#{listen}=([^;]+);/, answer)
    value
  end

  # Nothing was carried to the dev server behind.
  defp nothing_forwarded(listener),
    do: assert({:error, :timeout} = :gen_tcp.accept(listener, 300))

  test "a ticket opens its own port once, for a grant to that port alone, which the dev server never sees",
       %{proc: proc, person: person} do
    {a_listener, a_port} = server()
    {b_listener, b_port} = server()
    a = register(proc, a_port, "a").listen
    b = register(proc, b_port, "b").listen

    ticket = Grants.ticket(a, person.id, "/welcome/page")
    assert is_binary(ticket)

    # A ticket for A brought to B: no grant, nothing forwarded.
    answer = ask(b, ticket_path(ticket))
    refute answer =~ "Set-Cookie"
    refute answer =~ "200 OK"
    nothing_forwarded(b_listener)

    # At A: a grant to A, in a cookie named for A, and sent on to where the
    # ticket said. The ticket's request never reaches the dev server.
    answer = ask(a, ticket_path(ticket))
    assert answer =~ "HTTP/1.1 303 See Other"
    assert answer =~ "Location: /welcome/page\r\n"
    assert answer =~ "Set-Cookie: _loopyard_port_#{a}="
    assert answer =~ "Path=/; Max-Age=86400; HttpOnly; SameSite=Lax"
    # Plain http on this machine: a Secure cookie would not be kept there.
    refute answer =~ "Secure"
    nothing_forwarded(a_listener)
    grant = grant_from(answer, a)

    # Used: it fails, and gives nothing.
    answer = ask(a, ticket_path(ticket))
    assert answer =~ "HTTP/1.1 410"
    refute answer =~ "Set-Cookie"
    nothing_forwarded(a_listener)

    # The grant lets the browser in to A, and is taken off with every other
    # cookie of Loopyard's own before the dev server sees the request.
    session = "#{LoopyardWeb.Session.name(:http)}=whatever"

    task =
      Task.async(fn ->
        ask(
          a,
          "/page",
          "Cookie: theme=dark; _loopyard_port_#{a}=#{grant}; _loopyard_port_#{b}=x; #{session}\r\n"
        )
      end)

    {:ok, far} = :gen_tcp.accept(a_listener, 5_000)
    {:ok, head} = :gen_tcp.recv(far, 0, 5_000)
    assert head =~ "GET /page HTTP/1.1"
    assert head =~ "Cookie: theme=dark\r\n"
    refute head =~ "_loopyard"
    refute head =~ grant
    :gen_tcp.send(far, "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
    :gen_tcp.close(far)
    assert Task.await(task) =~ "200 OK"

    # A grant to A is nothing at B, under A's name or B's.
    assert ask(b, "/", "Cookie: _loopyard_port_#{a}=#{grant}\r\n") == @dead
    assert ask(b, "/", "Cookie: _loopyard_port_#{b}=#{grant}\r\n") == @dead
    nothing_forwarded(b_listener)

    # A dev server cannot set a grant: its Set-Cookie for one is dropped.
    assert Door.answer_head("HTTP/1.1 200 OK\r\nSet-Cookie: _loopyard_port_#{a}=x")
           |> elem(0)
           |> IO.iodata_to_binary()
           |> String.contains?("_loopyard_port") == false
  end

  test "an expired ticket fails, and so does an expired grant", %{proc: proc, person: person} do
    {listener, port} = server()
    listen = register(proc, port, "web").listen
    now = System.os_time(:second)

    old = Grants.ticket(listen, person.id, "/", now: now - Grants.ticket_ttl() - 1)
    answer = ask(listen, ticket_path(old))
    assert answer =~ "HTTP/1.1 410"
    refute answer =~ "Set-Cookie"
    nothing_forwarded(listener)

    # A grant given two days ago has run out.
    then = now - 2 * 86_400
    ticket = Grants.ticket(listen, person.id, "/", now: then)
    assert {:ok, grant, "/", _} = Grants.redeem(ticket, listen, now: then)
    refute Grants.granted?(%{Grants.cookie_name(listen) => grant}, listen)
    assert ask(listen, "/", "Cookie: _loopyard_port_#{listen}=#{grant}\r\n") == @dead
    nothing_forwarded(listener)
  end

  test "nothing given for a port is honoured after it is registered again, or after sharing stops",
       %{proc: proc, person: person} do
    {listener, port} = server()
    listen = register(proc, port, "web").listen

    granted = fn ->
      ticket = Grants.ticket(listen, person.id)
      grant_from(ask(listen, ticket_path(ticket)), listen)
    end

    let_in? = fn grant ->
      Task.async(fn ->
        ask(listen, "/", "Cookie: _loopyard_port_#{listen}=#{grant}\r\n", 1_000)
      end)

      case :gen_tcp.accept(listener, 1_000) do
        {:ok, far} ->
          :gen_tcp.close(far)
          true

        _ ->
          false
      end
    end

    grant = granted.()
    unused = Grants.ticket(listen, person.id)
    assert let_in?.(grant)

    # Closed and registered again: the same number (it is kept for the
    # agent), another registration. The old grant and ticket are nothing.
    {:ok, _} = LoopyardRunner.Ports.close(proc, port)
    eventually(fn -> Ports.get(listen) == nil end, "the port closing")
    assert register(proc, port, "web again").listen == listen
    refute let_in?.(grant)
    assert {:error, :elsewhere} = Grants.redeem(unused, listen)

    # Stopping sharing ends the grants given since, and the tickets.
    grant = granted.()
    unused = Grants.ticket(listen, person.id)
    assert let_in?.(grant)
    :ok = Ports.stop_sharing(listen)
    refute let_in?.(grant)
    assert {:error, :elsewhere} = Grants.redeem(unused, listen)

    # A grant whose person was removed is nothing.
    {other, _device, _} = Loopyard.TestSession.device("Leaving", "member")
    ticket = Grants.ticket(listen, other.id)
    grant = grant_from(ask(listen, ticket_path(ticket)), listen)
    assert let_in?.(grant)
    Loopyard.People.remove(other.id)
    refute let_in?.(grant)
  end

  test "a grant still opens the port after Loopyard's port registry starts again and the runner says its ports again",
       %{proc: proc, person: person} = ctx do
    {listener, port} = server()
    listen = register(proc, port, "web").listen

    let_in? = fn grant ->
      Task.async(fn ->
        ask(listen, "/", "Cookie: _loopyard_port_#{listen}=#{grant}\r\n", 1_000)
      end)

      case :gen_tcp.accept(listener, 1_000) do
        {:ok, far} ->
          :gen_tcp.close(far)
          true

        _ ->
          false
      end
    end

    grant = grant_from(ask(listen, ticket_path(Grants.ticket(listen, person.id))), listen)
    unused = Grants.ticket(listen, person.id)
    assert let_in?.(grant)

    # The ports and their registrations go, memory and all, as when
    # Loopyard stops; the port stops answering.
    :ok = Supervisor.terminate_child(Loopyard.Supervisor, Loopyard.Ports)
    :ok = Supervisor.terminate_child(Loopyard.Supervisor, Grants)

    eventually(
      fn ->
        match?(
          {:error, _},
          :gen_tcp.connect({127, 0, 0, 1}, listen, [:binary, active: false], 200)
        )
      end,
      "the port closing"
    )

    {:ok, _} = Supervisor.restart_child(Loopyard.Supervisor, Grants)
    {:ok, _} = Supervisor.restart_child(Loopyard.Supervisor, Loopyard.Ports)

    # The runner says its ports again: the same number, the same registration.
    Ports.from_runner(ctx.machine.id, {:ports, LoopyardRunner.Ports.rows()})
    eventually(fn -> Ports.get(listen) != nil end, "the port served again")
    assert let_in?.(grant)
    assert {:ok, _, "/", _} = Grants.redeem(unused, listen)

    # Said again by the runner while it is served: still the same.
    Ports.from_runner(ctx.machine.id, {:ports, LoopyardRunner.Ports.rows()})
    assert let_in?.(grant)

    # Closed by the agent and registered again: a new registration.
    {:ok, _} = LoopyardRunner.Ports.close(proc, port)
    eventually(fn -> Ports.get(listen) == nil end, "the port closing")
    assert register(proc, port, "web").listen == listen
    refute let_in?.(grant)

    # The ids are kept where only the owner can read them.
    {:ok, %{mode: mode}} = File.stat(Loopyard.path("grants.json"))
    assert Bitwise.band(mode, 0o777) == 0o600
  end

  test "a connection carried by a grant ends when sharing stops", %{proc: proc, person: person} do
    {listener, port} = server()
    listen = register(proc, port, "web").listen
    grant = grant_from(ask(listen, ticket_path(Grants.ticket(listen, person.id))), listen)

    {:ok, client} = :gen_tcp.connect({127, 0, 0, 1}, listen, [:binary, active: false], 5_000)

    :ok =
      :gen_tcp.send(
        client,
        "GET /ws HTTP/1.1\r\nHost: x\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" <>
          "Cookie: _loopyard_port_#{listen}=#{grant}\r\n\r\n"
      )

    {:ok, far} = :gen_tcp.accept(listener, 5_000)
    {:ok, _head} = :gen_tcp.recv(far, 0, 5_000)
    :gen_tcp.send(far, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n\r\n")
    assert {:ok, "HTTP/1.1 101" <> _} = :gen_tcp.recv(client, 0, 5_000)

    Ports.stop_sharing(listen)
    assert {:error, :closed} = :gen_tcp.recv(client, 0, 5_000)
  end

  test "no credential gets a dead port; garbage costs an HMAC and leaves nothing behind",
       %{proc: proc} do
    {listener, port} = server()
    listen = register(proc, port, "web").listen
    before = Grants.sizes()

    # Nothing, a made-up ticket, a made-up grant, a huge one: all the same
    # few bytes, nothing that says what is here, nothing forwarded.
    for {target, headers} <- [
          {"/", ""},
          {"/", "Cookie: _loopyard_port_#{listen}=abc.def\r\n"},
          {"/", "Cookie: _loopyard_port_#{listen}=#{String.duplicate("a", 5_000)}\r\n"},
          {ticket_path("abc.def"), ""},
          {ticket_path(String.duplicate("x", 3_000)), ""},
          {Grants.path(), ""}
        ] do
      assert ask(listen, target, headers) == @dead
    end

    nothing_forwarded(listener)

    # A thousand forged tickets keep nothing.
    for n <- 1..1_000, do: {:error, :forged} = Grants.redeem("#{n}.#{n}", listen)
    # A ticket whose payload was changed after signing is forged too.
    [payload, mac] = String.split(Grants.ticket(listen, "someone"), ".")
    {:ok, json} = Base.url_decode64(payload, padding: false)
    changed = json |> String.replace(~s|"p":"someone"|, ~s|"p":"another"|)
    forged = Base.url_encode64(changed, padding: false) <> "." <> mac
    assert {:error, :forged} = Grants.redeem(forged, listen)

    # From this machine nothing is counted (the relay's visitors come from it).
    assert Grants.sizes() == before
  end

  test "the tables a stranger can reach stay bounded, and a network that keeps failing is shut out" do
    %{failures: max_failures, failed: max_failed, used: max_used} = Grants.limits()

    # More networks than the table holds: it stops at its limit.
    for n <- 1..(max_failures + 500) do
      Grants.failed({10, div(n, 65_536), rem(div(n, 256), 256), rem(n, 256)})
    end

    assert Grants.sizes().failures <= max_failures

    # One IPv6 visitor's many addresses are one network.
    size = Grants.sizes().failures

    for n <- 1..50,
        do: Grants.failed({0x2001, 0xDB8, 1, 2, n, n, n, n})

    assert Grants.sizes().failures <= max(size, max_failures)

    # Failing over and over: shut out, until the window passes. This
    # machine never is. (A full table counts no new network: it is
    # emptied here, as the window passing would.)
    Grants.forgive_all()
    peer = {192, 0, 2, 77}
    refute Grants.blocked?(peer)
    for _ <- 1..max_failed, do: Grants.failed(peer)
    assert Grants.blocked?(peer)
    for _ <- 1..(max_failed * 2), do: Grants.failed({127, 0, 0, 1})
    refute Grants.blocked?({127, 0, 0, 1})

    # Used tickets: only ones that verified are kept, and no more than the
    # limit; past it a ticket is refused rather than an old one forgotten.
    :ok = Grants.register(64_999, "test/bounded/1")
    {person, _, _} = Loopyard.TestSession.device()

    results =
      for _ <- 1..(max_used + 5) do
        Grants.redeem(Grants.ticket(64_999, person.id), 64_999)
      end

    assert Grants.sizes().used <= max_used
    assert Enum.count(results, &match?({:error, :used}, &1)) >= 5
    Grants.forget(64_999)
  end

  test "a network that is shut out is closed before any TLS is spoken" do
    {:ok, interfaces} = :inet.getifaddrs()
    lan = for {_, facts} <- interfaces, {:addr, {a, _, _, _} = ip} <- facts, a != 127, do: ip

    if lan != [] do
      {:ok, listener} = :gen_tcp.listen(0, [:binary, ip: {0, 0, 0, 0}, active: false])
      {:ok, port} = :inet.port(listener)
      test = self()

      spawn(fn ->
        {:ok, client} = :gen_tcp.accept(listener, 5_000)
        Door.run(client, fn far -> send(test, {:forwarded, far}) && :ok end, 64_998)
      end)

      for _ <- 1..Grants.limits().failed, do: Grants.failed(hd(lan))
      assert Grants.blocked?(hd(lan))

      result =
        :ssl.connect(
          hd(lan),
          port,
          [:binary, active: false, verify: :verify_none, log_level: :none],
          5_000
        )

      assert match?({:error, _}, result)
      refute_received {:forwarded, _}
    end
  end

  test "a port open to anyone lets in a browser with nothing, until that ends", %{proc: proc} do
    {listener, port} = server()
    listen = register(proc, port, "web").listen

    assert ask(listen, "/") == @dead
    nothing_forwarded(listener)

    :ok = Ports.open_to_anyone(listen)
    assert [%{public_until: until}] = Ports.for_agent(Ports.get(listen).agent_id)
    assert_in_delta until, System.os_time(:second) + 86_400, 5

    task = Task.async(fn -> ask(listen, "/", "Cookie: theme=dark; _loopyard2=x\r\n") end)
    {:ok, far} = :gen_tcp.accept(listener, 5_000)
    {:ok, head} = :gen_tcp.recv(far, 0, 5_000)
    # Still nothing of Loopyard's own goes on.
    assert head =~ "Cookie: theme=dark\r\n"
    :gen_tcp.send(far, "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
    :gen_tcp.close(far)
    assert Task.await(task) =~ "200 OK"

    # Ended by hand: dead again.
    :ok = Ports.close_to_anyone(listen)
    assert ask(listen, "/") == @dead

    # Ended by time: dead again, and the page says nothing about it.
    :ok = Grants.open_to_anyone(listen, -1)
    assert Grants.public_until(listen) == nil
    assert ask(listen, "/") == @dead
    nothing_forwarded(listener)
  end

  test "a signed-in session still opens a port, and the probe still looks", %{proc: proc} do
    {listener, port} = server()
    listen = register(proc, port, "web").listen

    page =
      Phoenix.ConnTest.build_conn()
      |> Loopyard.TestSession.conn()
      |> Phoenix.ConnTest.dispatch(LoopyardWeb.Endpoint, :get, "/inference")

    session = page.resp_cookies[LoopyardWeb.Session.name(:http)].value

    Task.async(fn ->
      ask(listen, "/", "Cookie: #{LoopyardWeb.Session.name(:http)}=#{session}\r\n")
    end)

    {:ok, far} = :gen_tcp.accept(listener, 5_000)
    {:ok, head} = :gen_tcp.recv(far, 0, 5_000)
    refute head =~ session
    assert Ports.health(Ports.get(listen)) == :up
  end

  test "a port's browser link carries a ticket to it; its shared address carries nothing",
       %{proc: proc, person: person} do
    {_listener, port} = server()
    listen = register(proc, port, "web").listen

    assert Ports.browser("localhost", listen) == {"http://localhost:#{listen}", :trusted}
    assert Ports.browser("10.0.0.9", listen) == {"https://10.0.0.9:#{listen}", :own_key}
    assert {"https://10.0.0.9:" <> _, :own_key} = Ports.shared("10.0.0.9", listen)

    link = Ports.browser_link("10.0.0.9", listen, person.id)
    prefix = "https://10.0.0.9:#{listen}/.loopyard/open?ticket="
    assert String.starts_with?(link, prefix)
    ticket = String.replace_prefix(link, prefix, "")
    assert {:ok, _grant, "/", _} = Grants.redeem(ticket, listen)

    # With web browsers on at the relay, a browser is given the relay's
    # address, whose certificate browsers trust, from anywhere.
    :persistent_term.put({Loopyard.Remote, :host}, "home.relay.test")
    :persistent_term.put({Loopyard.Remote, :ports}, listen..(listen + 1))
    :persistent_term.put({Loopyard.Remote, :browsers}, true)

    on_exit(fn ->
      for key <- [:host, :ports, :browsers], do: :persistent_term.erase({Loopyard.Remote, key})
    end)

    there = "https://home.relay.test:#{listen}"
    assert Ports.browser("10.0.0.9", listen) == {there, :trusted}
    assert Ports.shared("localhost", listen) == {there, :trusted}
    # On this machine itself, plain localhost needs nothing more.
    assert Ports.browser("localhost", listen) == {"http://localhost:#{listen}", :trusted}

    # Browsers off: read through the relay, a browser is given an address
    # on this server's own network instead, and told it will warn.
    :persistent_term.put({Loopyard.Remote, :browsers}, false)
    assert Ports.browser("10.0.0.9", listen) == {"https://10.0.0.9:#{listen}", :own_key}
  end

  test "the app's own view of a port asks for a browser link, signed in; nobody else gets one",
       %{proc: proc} do
    {_listener, port} = server()
    listen = register(proc, port, "web").listen

    conn =
      Phoenix.ConnTest.build_conn()
      |> Loopyard.TestSession.conn()
      |> Phoenix.ConnTest.dispatch(LoopyardWeb.Endpoint, :get, "/ports/#{listen}/browser",
        to: "/docs/orders"
      )

    at = Phoenix.ConnTest.redirected_to(conn, 302)
    prefix = "https://www.example.com:#{listen}/.loopyard/open?ticket="
    assert String.starts_with?(at, prefix)

    assert {:ok, _, "/docs/orders", _} =
             Grants.redeem(String.replace_prefix(at, prefix, ""), listen)

    # Not signed in: the way in to Loopyard, and no ticket.
    conn =
      Phoenix.ConnTest.build_conn()
      |> Phoenix.ConnTest.dispatch(LoopyardWeb.Endpoint, :get, "/ports/#{listen}/browser")

    refute Phoenix.ConnTest.redirected_to(conn, 302) =~ "ticket"

    # A port that is not served: nothing.
    conn =
      Phoenix.ConnTest.build_conn()
      |> Loopyard.TestSession.conn()
      |> Phoenix.ConnTest.dispatch(LoopyardWeb.Endpoint, :get, "/ports/1/browser")

    assert conn.status == 404
  end
end
