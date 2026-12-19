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
    :ok = Machines.send_to(machine.id, {:tcp_data, 7, "tunnel #{@mark}"})
    Process.sleep(500)
    machine
  end

  defp nothing_readable(proxy) do
    %{up: up, down: down} = RecordingProxy.bytes(proxy)
    assert byte_size(up) > 1_000 and byte_size(down) > 1_000

    for {way, bytes} <- [up: up, down: down] do
      refute readable?(bytes, @mark), "the mark crossed #{way} in the clear"
      refute readable?(bytes, "sk-ant-tok-"), "a token crossed #{way} in the clear"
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

      assert {:ok, name} =
               LoopyardRunner.Join.join(
                 "https://#{host}:#{proxied}",
                 ServerKey.pin(),
                 code,
                 "joining-#{@mark}",
                 key.certificate
               )

      machine = Machines.by_key(LoopyardRunner.MachineKey.pin(key))
      on_exit(fn -> Machines.remove(machine.id) end)
      assert name =~ @mark

      %{up: up, down: down} = RecordingProxy.bytes(proxy)

      for bytes <- [up, down] do
        refute readable?(bytes, @mark)
        refute readable?(bytes, code)
      end

      assert [<<0x16, 0x03, _::binary>>] = RecordingProxy.openings(proxy)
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
        for path <- Enum.flat_map(~w(lib runner/lib packages), &Path.wildcard(&1 <> "/**/*.ex")),
            {line, n} <- path |> File.read!() |> String.split("\n") |> Enum.with_index(1),
            line =~ ~r/tlsv1(\.[012])?"/,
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
