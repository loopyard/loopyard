defmodule Loopyard.MachineLinkSecurityTest do
  # What crosses between machines, read off the wire: a proxy that keeps
  # every byte (`Loopyard.RecordingProxy`) sits between the runner's real
  # dialling code and the server's real listeners, and nothing a person,
  # an agent or an account said may be found in what it kept. Then the
  # doors that must stay shut: plain http, old TLS, no key, a borrowed
  # certificate, the wrong server. Not async: one runner link per VM.
  use Loopyard.Case, async: false

  alias Loopyard.{RecordingProxy, RunnerLink, ServerKey}

  @mark "zebra-quartz-7731"

  # Every way the marks could be read: as they are, and as base64.
  defp readable?(bytes, mark) do
    Enum.any?(
      [mark, Base.encode64(mark), Base.url_encode64(mark, padding: false)],
      &String.contains?(bytes, &1)
    )
  end

  # The TLS versions a ClientHello offers (`supported_versions`), from the
  # first record a client sent.
  defp offered(<<0x16, 0x03, _minor, _len::16, 0x01, _hlen::24, rest::binary>>) do
    <<_version::16, _random::binary-32, sid::8, _::binary-size(sid), cs::16, _::binary-size(cs),
      cm::8, _::binary-size(cm), elen::16, ext::binary-size(elen), _::binary>> = rest

    versions(ext)
  end

  defp versions(<<43::16, len::16, data::binary-size(len), _::binary>>) do
    <<n::8, list::binary-size(n)>> = data
    for <<v::16 <- list>>, do: v
  end

  defp versions(<<_type::16, len::16, _::binary-size(len), rest::binary>>), do: versions(rest)
  defp versions(<<>>), do: []

  defp proxy(to) do
    proxy = start_supervised!({RecordingProxy, to}, id: make_ref())
    {proxy, RecordingProxy.address(proxy)}
  end

  # A machine named with the mark, an account whose token holds it, an
  # agent on both; its runner linked through `way` (`:link` or `:relay`)
  # at `at`. Then everything that crosses a machine link, with the mark.
  defp exchange(way, at) do
    {machine, link} = joined("machine-#{@mark}")
    on_exit(fn -> Machines.remove(machine.id) end)

    {:ok, account} =
      Accounts.add(
        "acct-#{System.unique_integer([:positive])}",
        "sk-ant-tok-#{@mark}-" <> String.duplicate("x", 40)
      )

    # The machine's private key: never on the wire, in any form.
    Process.put(:machine_key, link[:key].key)
    opts = link |> Keyword.delete(:link) |> Keyword.put(way, at)
    # Under the runner's own name, which its processes send through.
    start_supervised!({LoopyardRunner.Link, opts}, id: :marked)
    eventually(fn -> Machines.attached?(machine.id) end, "the marked machine attaching")

    {:ok, agent} =
      Agents.create(%{
        "folder" => System.tmp_dir!(),
        "machine_id" => machine.id,
        "account_id" => account.id
      })

    on_exit(fn -> Agents.archive(agent.id) end)

    # A message (with the account's token in the process's environment,
    # and its answer back), a file, and bytes of a forwarded port.
    :ok = Agents.send_message(agent.id, "hello #{@mark}")
    eventually(fn -> Enum.any?(said(agent.id), &(&1 =~ "echo:")) end, "the answer")
    # The stand-in says which token it was started with: the mark crossed,
    # inside the link.
    assert Enum.any?(said(agent.id), &(&1 =~ @mark))
    :ok = Machines.send_to(machine.id, {:file, agent.id, "#{@mark}.txt", "file #{@mark}"})
    forwarded(agent)
    Process.sleep(500)
    machine
  end

  # A forwarded port of the agent's, carried on a stream of the link: the
  # mark goes to the dev server and comes back.
  defp forwarded(agent) do
    dir = Path.join(System.tmp_dir!(), "lysec-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)

    start_supervised!(
      {LoopyardRunner.Ports, path: Path.join(dir, "ports.sock"), owns?: fn _, _ -> true end}
    )

    {:ok, dev} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, port} = :inet.port(dev)
    proc = Agents.proc_id(Agents.get(agent.id))
    task = Task.async(fn -> LoopyardRunner.Ports.open(proc, port, "web") end)
    {:ok, _} = Task.await(task, 15_000)
    eventually(fn -> Enum.any?(Loopyard.Ports.list(), &(&1.port == port)) end, "the port")
    listen = Enum.find(Loopyard.Ports.list(), &(&1.port == port)).listen

    {:ok, visitor} = :gen_tcp.connect({127, 0, 0, 1}, listen, [:binary, active: false], 5_000)

    request =
      String.replace(
        Loopyard.Ports.Door.probe_request(),
        "\r\n\r\n",
        "\r\nUpgrade: echo\r\nConnection: Upgrade\r\nX-Mark: #{@mark}\r\n\r\n"
      )

    :ok = :gen_tcp.send(visitor, request)
    {:ok, far} = :gen_tcp.accept(dev, 10_000)
    {:ok, head} = :gen_tcp.recv(far, 0, 5_000)
    assert head =~ @mark
    :ok = :gen_tcp.send(far, "HTTP/1.1 101 Switching Protocols\r\nX-Mark: #{@mark}\r\n\r\n")
    {:ok, answer} = :gen_tcp.recv(visitor, 0, 5_000)
    assert answer =~ @mark

    payload = "port payload #{@mark} " <> :binary.copy("p", 4_000)
    :ok = :gen_tcp.send(visitor, payload)
    {:ok, got} = recv_n(far, byte_size(payload))
    assert got == payload
    :ok = :gen_tcp.send(far, payload)
    {:ok, ^payload} = recv_n(visitor, byte_size(payload))
    :gen_tcp.close(visitor)
    :gen_tcp.close(far)
  end

  defp recv_n(socket, n, acc \\ "") do
    if byte_size(acc) >= n do
      {:ok, acc}
    else
      with {:ok, more} <- :gen_tcp.recv(socket, 0, 5_000), do: recv_n(socket, n, acc <> more)
    end
  end

  defp nothing_readable(proxy) do
    %{up: up, down: down} = RecordingProxy.bytes(proxy)
    assert byte_size(up) > 1_000 and byte_size(down) > 1_000

    for {way, bytes} <- [up: up, down: down] do
      refute readable?(bytes, @mark), "the mark crossed #{way} in the clear"
      refute readable?(bytes, "sk-ant-tok-"), "a token crossed #{way} in the clear"

      # The EC private key's DER and the 32-byte scalar inside it.
      key = Process.get(:machine_key)
      assert is_binary(key)
      refute readable?(bytes, key), "the machine's key crossed #{way}"
      refute readable?(bytes, binary_part(key, 7, 32)), "the machine's key crossed #{way}"
    end

    # Every connection opened with a TLS record offering TLS 1.3 alone.
    for opening <- RecordingProxy.openings(proxy) do
      assert <<0x16, 0x03, _::binary>> = opening
      assert offered(opening) == [0x0304]
    end
  end

  describe "no clear text on the wire" do
    setup ctx do
      stop_supervised!(LoopyardRunner.Link)
      eventually(fn -> not Machines.attached?(ctx.machine.id) end)
      :ok
    end

    test "the machine link, directly" do
      {proxy, at} = proxy({"127.0.0.1", RunnerLink.link_port()})
      exchange(:link, at)
      nothing_readable(proxy)
    end

    test "the machine link through the relay, to the relayed listener" do
      start_supervised!(%{
        id: :relayed,
        start: {RunnerLink, :start_relayed, [ServerKey.certfile()]},
        type: :supervisor
      })

      on_exit(fn -> Loopyard.Settings.put("remote_place", nil) end)
      Loopyard.Settings.put("remote_place", nil)
      {proxy, at} = proxy({"127.0.0.1", Tether.Listener.port(RunnerLink.relayed())})
      exchange(:relay, at)
      nothing_readable(proxy)
    end

    test "the join, over https held to the server's key" do
      # The server's https listener as it runs on a network address.
      https =
        start_supervised!(
          {Bandit,
           plug: LoopyardWeb.Endpoint,
           scheme: :https,
           ip: {127, 0, 0, 1},
           port: 0,
           certfile: ServerKey.certfile(),
           keyfile: ServerKey.keyfile(),
           startup_log: false}
        )

      {:ok, {_ip, port}} = ThousandIsland.listener_info(https)
      {proxy, {host, proxied}} = proxy({"127.0.0.1", port})
      code = Machines.invite()
      key = machine_key()
      url = "https://#{host}:#{proxied}"
      pin = LoopyardRunner.MachineKey.pin(key)

      assert {:asking, server, _until} =
               LoopyardRunner.Join.ask(
                 url,
                 ServerKey.pin(),
                 code,
                 "joining-#{@mark}",
                 key.certificate,
                 %{
                   "model" => "Mac #{@mark}"
                 }
               )

      assert server == Loopyard.name()

      # Waiting, over the same https, while an owner allows it.
      asking = %{
        "url" => url,
        "code" => code,
        "server" => server,
        "expires_at" => Loopyard.now() + 60_000
      }

      waiting = Task.async(fn -> LoopyardRunner.Join.wait(asking, ServerKey.pin(), pin) end)
      [request] = Enum.filter(Machines.requests(), &(&1.key == pin))
      assert {:ok, machine} = Machines.allow(request.id, owner())
      on_exit(fn -> Machines.remove(machine.id) end)
      assert {:allowed, name, ^server} = Task.await(waiting, 5_000)
      assert name =~ @mark

      %{up: up, down: down} = RecordingProxy.bytes(proxy)

      for bytes <- [up, down] do
        refute readable?(bytes, @mark)
        refute readable?(bytes, code)
      end

      assert [<<0x16, 0x03, _::binary>> | _] = RecordingProxy.openings(proxy)
    end
  end

  describe "a machine is allowed by hand" do
    # A runner that has asked and is not allowed: its link, with its key.
    defp asking_runner(name) do
      key = machine_key()
      code = Machines.invite()

      {:ok, request} =
        Machines.ask(code, name, key.certificate, %{via: :direct, from: "10.0.1.9"})

      on_exit(fn -> Machines.refuse(request.id, owner()) end)
      {code, key, request}
    end

    test "an unallowed machine cannot attach, is no machine, and learns only that it waits",
         ctx do
      {code, key, request} = asking_runner("unallowed-#{@mark}")
      pin = LoopyardRunner.MachineKey.pin(key)
      assert request.key == pin
      assert Machines.by_key(pin) == nil
      refute Enum.any?(Machines.list(), &(&1.machine.key == pin))

      # Its link, with its own key, is turned away in the handshake.
      Machines.subscribe()
      link = ctx.link |> Keyword.put(:key, key) |> Keyword.put(:name, :unallowed)
      runner = start_supervised!({LoopyardRunner.Link, link}, id: :unallowed)

      eventually(
        fn ->
          match?(
            {:ok, %{dial_error: {:refused, _}}},
            case :sys.get_state(runner) do
              %{peer: peer} when is_pid(peer) -> Tether.info(peer)
              _ -> :none
            end
          )
        end,
        "the server refusing the unallowed runner"
      )

      # Nothing was said to it: no relay address, no work, no account.
      refute_received {:machines, :changed}
      assert Enum.count(Machines.list(), &(&1.machine.key == pin)) == 0

      # What it can learn: that it waits. Nobody else can, without both
      # its code and its key.
      assert {:asking, %{id: id}} = Machines.answer(code, pin)
      assert id == request.id
      assert Machines.answer(code, LoopyardRunner.MachineKey.pin(machine_key())) == :unknown
      assert Machines.answer(Machines.invite(), pin) == :unknown
    end

    test "Allow lets in the key that asked, and no other" do
      {code, key, request} = asking_runner("allow-#{@mark}")
      pin = LoopyardRunner.MachineKey.pin(key)

      # The same code with another key: turned away; with the same key, the same request.
      assert {:error, text} = Machines.ask(code, "impostor", machine_key().certificate)
      assert text =~ "already run on another Mac"
      assert {:ok, %{id: same}} = Machines.ask(code, "again", key.certificate)
      assert same == request.id

      assert {:ok, machine} = Machines.allow(request.id, owner())
      on_exit(fn -> Machines.remove(machine.id) end)
      assert machine.key == pin
      assert Machines.by_key(pin).id == machine.id
      assert {:allowed, %{id: id}} = Machines.answer(code, pin)
      assert id == machine.id
      # Allowed once: a second Allow does nothing.
      assert {:error, _} = Machines.allow(request.id, owner())
      assert Machines.requests() |> Enum.all?(&(&1.id != request.id))
    end

    test "Not mine turns it away: it is told, and nothing of it is kept as a machine" do
      {code, key, request} = asking_runner("refuse-#{@mark}")
      pin = LoopyardRunner.MachineKey.pin(key)
      Machines.subscribe()
      assert :ok = Machines.refuse(request.id, owner())
      id = request.id
      assert_receive {:machines, {:answered, ^id}}, 1_000
      assert Machines.answer(code, pin) == :refused
      assert Machines.by_key(pin) == nil
      assert {:error, _} = Machines.allow(request.id, owner())
      # Asking again with the spent code is turned away too.
      assert {:error, text} = Machines.ask(code, "again", key.certificate)
      assert text =~ "not allowed"
    end

    test "a request runs out after an hour, and then cannot be allowed" do
      {code, key, request} = asking_runner("expire-#{@mark}")
      pin = LoopyardRunner.MachineKey.pin(key)
      assert request.expires_at - request.created_at == Machines.ask_ms()
      assert Machines.ask_ms() == 60 * 60_000
      Loopyard.Store.put(%{request | expires_at: Loopyard.now() - 1})
      assert Machines.answer(code, pin) == :expired
      assert Machines.request(request.id) == nil
      assert {:error, _} = Machines.allow(request.id, owner())
      assert Machines.by_key(pin) == nil
      refute Enum.any?(Machines.requests(), &(&1.id == request.id))
    end

    test "only an owner can allow or turn away; a member cannot" do
      {_code, key, request} = asking_runner("member-#{@mark}")

      {:ok, member} =
        Loopyard.People.create("Member #{System.unique_integer([:positive])}", "member")

      assert {:error, _} = Machines.allow(request.id, member)
      assert {:error, _} = Machines.refuse(request.id, member)
      assert Machines.request(request.id)
      assert Machines.by_key(LoopyardRunner.MachineKey.pin(key)) == nil
    end

    test "at most ten machines ask at once" do
      for n <- 1..10, length(Machines.requests()) < 10, do: asking_runner("crowd-#{n}")
      assert length(Machines.requests()) == 10

      assert {:error, text} =
               Machines.ask(Machines.invite(), "eleventh", machine_key().certificate)

      assert text =~ "Too many machines"
    end

    test "waiting is held, not hot: the answer comes at once when given, else after the hold" do
      {code, key, request} = asking_runner("await-#{@mark}")
      pin = LoopyardRunner.MachineKey.pin(key)
      started = System.monotonic_time(:millisecond)
      assert {:asking, _} = Machines.await(code, pin, 300)
      assert System.monotonic_time(:millisecond) - started >= 290

      waiter = Task.async(fn -> Machines.await(code, pin, 5_000) end)
      Process.sleep(100)
      :ok = Machines.refuse(request.id, owner())
      assert Task.await(waiter, 1_000) == :refused
    end

    test "a line to set a machine up again asks too, and Allow moves the key", ctx do
      key = machine_key()

      {:ok, request} =
        Machines.ask(Machines.invite(ctx.machine.id), "new hardware", key.certificate)

      assert request.machine_id == ctx.machine.id
      # Until allowed, the machine keeps its old key and its runner.
      assert Machines.attached?(ctx.machine.id)
      assert Machines.get(ctx.machine.id).key != LoopyardRunner.MachineKey.pin(key)
      assert {:ok, moved} = Machines.allow(request.id, owner())
      assert moved.id == ctx.machine.id
      assert Machines.get(ctx.machine.id).key == LoopyardRunner.MachineKey.pin(key)
    end
  end

  describe "doors that stay shut" do
    test "a TLS 1.2 client is refused" do
      assert {:error, _} =
               :ssl.connect(
                 {127, 0, 0, 1},
                 RunnerLink.link_port(),
                 [versions: [:"tlsv1.2"], verify: :verify_none, log_level: :none],
                 5_000
               )
    end

    test "nothing offers TLS older than 1.3 but the certificate authority's proof" do
      older =
        for path <-
              Enum.flat_map(
                ~w(lib runner/lib kernel/lib keel/lib packages rel),
                &Path.wildcard(&1 <> "/**/*.{ex,exs}")
              ),
            # Tests name TLS 1.2 to prove it is refused.
            not String.contains?(path, "/test/"),
            {line, n} <- path |> File.read!() |> String.split("\n") |> Enum.with_index(1),
            line =~ ~r/tlsv1(\.[012])?["']|sslv3|:tlsv1\b/,
            do: "#{path}:#{n}"

      # `Loopyard.Remote.prove/2`: loopback, acme-tls/1, no data (RFC 8737).
      assert [only] = older
      assert only =~ "lib/loopyard/remote.ex"
    end

    test "a client with no certificate is refused", ctx do
      {:ok, socket} =
        :ssl.connect(
          {127, 0, 0, 1},
          RunnerLink.link_port(),
          [
            :binary,
            active: false,
            versions: [:"tlsv1.3"],
            verify: :verify_none,
            log_level: :none
          ],
          5_000
        )

      # TLS 1.3 says the refusal after the client's Finished.
      assert {:error, _} = :ssl.recv(socket, 0, 5_000)
      assert Machines.attached?(ctx.machine.id)
    end

    test "plain bytes to the machine link are never answered in kind" do
      {:ok, socket} =
        :gen_tcp.connect({127, 0, 0, 1}, RunnerLink.link_port(), [:binary, active: false])

      :ok = :gen_tcp.send(socket, "GET / HTTP/1.1\r\nHost: x\r\n\r\n")
      refute match?({:ok, "HTTP" <> _}, :gen_tcp.recv(socket, 0, 6_000))
    end

    test "with the wrong pin the runner sends no certificate and no application bytes", ctx do
      stop_supervised!(LoopyardRunner.Link)
      test = self()
      impostor = Tether.Authority.new("impostor")

      {:ok, listen} =
        :ssl.listen(0, [
          :binary,
          ip: {127, 0, 0, 1},
          active: false,
          versions: [:"tlsv1.3"],
          certs_keys: [%{cert: impostor.certificate, key: {:ECPrivateKey, impostor.key}}],
          verify: :verify_peer,
          cacerts: [],
          fail_if_no_peer_cert: false,
          verify_fun: {fn _c, _e, s -> send(test, :shown_a_certificate) && {:valid, s} end, nil}
        ])

      spawn_link(fn ->
        {:ok, socket} = :ssl.transport_accept(listen)

        with {:ok, tls} <- :ssl.handshake(socket, 5_000),
             {:ok, said} <- :ssl.recv(tls, 0, 3_000),
             do: send(test, {:said, said})
      end)

      {:ok, {_ip, port}} = :ssl.sockname(listen)

      ExUnit.CaptureLog.capture_log(fn ->
        runner =
          start_supervised!(
            {LoopyardRunner.Link,
             ctx.link |> Keyword.put(:link, {"127.0.0.1", port}) |> Keyword.put(:name, :fooled)},
            id: :fooled
          )

        eventually(fn -> :sys.get_state(runner).said != MapSet.new() end, "the runner refusing")
        refute_receive {:said, _}, 1_000
        stop_supervised!(:fooled)
      end)

      refute_received :shown_a_certificate
    end
  end

  describe "a machine's program" do
    # The program a machine takes from this server comes over the machine
    # link alone, from the key it joined, checked against the hash that
    # link gave before anything of it runs (`LoopyardRunner.Upgrade`).
    import Bitwise

    alias LoopyardRunner.Upgrade

    setup ctx do
      stop_supervised!(LoopyardRunner.Link)
      eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the plain runner going")

      dir = Path.join(System.tmp_dir!(), "program-sec-#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      File.chmod!(dir, 0o700)
      exe = Path.join(dir, "loopyard")
      File.write!(exe, "installed")
      File.chmod!(exe, 0o755)

      File.mkdir_p!(Loopyard.path("downloads"))
      served = Loopyard.path(["downloads", LoopyardRunner.Update.build_name()])

      on_exit(fn ->
        File.rm(served)
        File.rm_rf(dir)
      end)

      {:ok, dir: dir, exe: exe, served: served}
    end

    # The server's program: one that leaves a mark in `dir` if it is ever run.
    defp program(ctx, build, fill \\ "#") do
      script = """
      #!/bin/sh
      id="#{build}"
      : >"#{ctx.dir}/ran"
      [ "$1" = version ] && echo "loopyard 2.0.0 (build #{build})"
      exit 0
      """

      script <> :binary.copy(fill, 3 * Upgrade.part_bytes())
    end

    defp taking(ctx, opts \\ []) do
      test = self()

      link =
        ctx.link
        |> Keyword.merge(
          exe: ctx.exe,
          build: "run-A",
          kept: fn -> true end,
          restart: fn -> send(test, :restarted) end,
          name: :taking
        )
        |> Keyword.merge(opts)

      start_supervised!({LoopyardRunner.Link, link}, id: :taking)
    end

    defp mode(path), do: File.lstat!(path).mode &&& 0o777

    test "parts go only to a machine let in by its key, and only of a build held here", ctx do
      bytes = program(ctx, "srv-B")
      File.write!(ctx.served, bytes)
      %{sha: sha} = Loopyard.Builds.offer(LoopyardRunner.Update.build_name())
      id = ctx.machine.id
      peer = %{id: id, assigns: %{machine: id, via: :direct, run: "r"}}

      assert {:ok, part} = RunnerLink.handle_call({:build_part, sha, 0}, peer)
      assert part == binary_part(bytes, 0, Upgrade.part_bytes())

      relayed = put_in(peer.assigns.via, :relayed)
      assert {:ok, _} = RunnerLink.handle_call({:build_part, sha, 1}, relayed)

      # A run turned away (its id is not the machine's), the runner on this
      # server's own machine, a hash not held here, a part past the end.
      away = %{peer | id: {:turned_away, id, "r"}}
      local = put_in(peer.assigns.via, :local)
      other = String.duplicate("0", 64)

      for {p, s, n} <- [{away, sha, 0}, {local, sha, 0}, {peer, other, 0}, {peer, sha, 99}] do
        assert RunnerLink.handle_call({:build_part, s, n}, p) == {:error, :unknown_build}
      end
    end

    test "a runner held to another server's pin takes nothing from what answers", ctx do
      File.write!(ctx.served, program(ctx, "srv-B"))
      other = "sha256//" <> Base.encode64(:crypto.strong_rand_bytes(32))

      ExUnit.CaptureLog.capture_log(fn ->
        taking(ctx, pin: other)
        Process.sleep(3_000)
        stop_supervised!(:taking)
      end)

      refute File.exists?(Upgrade.partial(ctx.exe))
      refute File.exists?(Upgrade.next(ctx.exe))
      refute File.exists?(Path.join(ctx.dir, "ran"))
    end

    test "a program that is not what the link's hash says is not kept, not run, and refused",
         ctx do
      File.write!(ctx.served, program(ctx, "srv-B"))
      %{sha: sha} = Loopyard.Builds.offer(LoopyardRunner.Update.build_name())
      # The same size and time, other bytes: what was offered is not what comes.
      {:ok, stat} = File.stat(ctx.served, time: :posix)
      File.write!(ctx.served, program(ctx, "srv-B", "%"))
      File.touch!(ctx.served, stat.mtime)
      assert Loopyard.Builds.offer(LoopyardRunner.Update.build_name()).sha == sha

      ExUnit.CaptureLog.capture_log(fn ->
        taking(ctx)

        eventually(
          fn -> match?(%{"state" => "failed"}, Machines.facts(ctx.machine.id)["update"]) end,
          "the build refused",
          2_400
        )
      end)

      assert Machines.facts(ctx.machine.id)["update"]["reason"] =~ "does not match"
      refute File.exists?(Upgrade.next(ctx.exe))
      refute File.exists?(Upgrade.partial(ctx.exe))
      refute File.exists?(Path.join(ctx.dir, "ran"))
      assert Upgrade.refused?(ctx.exe, sha)
      refute_received :restarted
    end

    test "what is staged is the owner's alone, and a link there is not written through", ctx do
      bytes = program(ctx, "srv-B")
      File.write!(ctx.served, bytes)
      victim = Path.join(ctx.dir, "victim")
      File.write!(victim, "mine")
      File.ln_s!(victim, Upgrade.partial(ctx.exe))
      File.ln_s!(victim, Upgrade.next(ctx.exe))

      ExUnit.CaptureLog.capture_log(fn ->
        taking(ctx)
        assert_receive :restarted, 60_000
      end)

      assert File.read!(victim) == "mine"
      assert File.read!(Upgrade.next(ctx.exe)) == bytes
      assert File.lstat!(Upgrade.next(ctx.exe)).type == :regular
      assert mode(Upgrade.next(ctx.exe)) == 0o700
      assert mode(Upgrade.trial(ctx.exe)) == 0o600
      # Run once, after the check: to see it says its build.
      assert File.exists?(Path.join(ctx.dir, "ran"))
    end
  end

  describe "plain http" do
    import Phoenix.ConnTest
    @endpoint LoopyardWeb.Endpoint

    test "the server gives no join script, join or build over plain http at a network name" do
      code = Machines.invite()
      conn = Loopyard.TestSession.conn(build_conn())

      for {method, path} <- [
            get: "/machines/join/#{code}",
            post: "/machines/join/#{code}",
            get: "/download/loopyard-macos-arm64"
          ] do
        answer =
          conn
          |> Map.put(:host, "10.0.1.9")
          |> dispatch(@endpoint, method, path, %{"name" => "x", "certificate" => "eA=="})

        # Over http at loopback the script only says to use https.
        body = answer.resp_body || ""
        refute body =~ code
        refute body =~ "--join"
        assert answer.status in [200, 400, 403, 404]
        if answer.status == 200, do: assert(body =~ "exit 1")
      end

      assert {:ok, nil} = Machines.invitation(code)
    end

    test "the plain-http guide serves its one page and nothing that lets anyone in" do
      ask = Loopyard.Links.mint("ask", %{}, 60_000)
      machine = Machines.invite()
      guide = &(Plug.Test.conn(:get, &1) |> LoopyardWeb.Guide.call(LoopyardWeb.Guide.init([])))

      page = guide.("/add/#{ask}")
      assert page.status == 200
      assert Plug.Conn.get_resp_header(page, "set-cookie") == []
      assert page.resp_body =~ "https://"

      # A join code, or anything else, is not shown there.
      gone = guide.("/add/#{machine}")
      assert gone.status == 410
      refute gone.resp_body =~ machine

      for path <- [
            "/",
            "/machines/new",
            "/machines/join/#{machine}",
            "/download/loopyard-macos-arm64"
          ] do
        answer = guide.(path)
        assert answer.status == 404
        assert Plug.Conn.get_resp_header(answer, "set-cookie") == []
      end
    end
  end
end
