defmodule LoopyardRunner.PortsTest do
  # A real process, the real socket file and the MCP mode run in this VM,
  # with the link replaced by a sink that tells the test what would be sent.
  use ExUnit.Case, async: false

  alias LoopyardRunner.{MCP, OS, Ports, Proc, Procs}

  setup do
    dir = Path.join(System.tmp_dir!(), "lyp-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)
    {:ok, dir: dir}
  end

  defp ports(ctx, opts \\ []) do
    test = self()

    start_supervised!(
      {Ports, [path: Ports.socket(ctx.dir), sink: &send(test, {:sent, &1})] ++ opts}
    )
  end

  defp agent(ctx) do
    id = "a#{System.unique_integer([:positive])}.1"
    spec = %{cmd: "/bin/sleep", args: ["600"], cwd: ctx.dir, env: %{}}

    {:started, ^id, _os_pid} =
      Procs.start(id, spec, sink: fn _ -> :ok end, state_dir: Path.join(ctx.dir, "state"))

    on_exit(fn ->
      Proc.stop(id)
      Enum.find(1..100, fn _ -> Proc.os_pid(id) == nil or (Process.sleep(50) && false) end)
    end)

    id
  end

  test "losing the last owned MCP connection is visible without another tool call", ctx do
    ports(ctx, owns?: fn _, _ -> true end)
    id = agent(ctx)
    [{pid, _}] = Registry.lookup(LoopyardRunner.Registry, id)
    connected = fn -> Proc.vitals(pid)["tools_connected"] end
    assert connected.() == nil
    watch = fn -> MCP.watch(Ports.socket(ctx.dir), id) end
    first = watch.()
    assert wait_for(fn -> connected.() == true end)
    second = watch.()
    assert wait_for(fn -> MapSet.size(:sys.get_state(pid).tool_helpers) == 2 end)
    :gen_tcp.close(first)
    assert wait_for(fn -> MapSet.size(:sys.get_state(pid).tool_helpers) == 1 end)
    assert connected.()
    :gen_tcp.close(second)
    assert wait_for(fn -> connected.() == false end)
    third = watch.()
    assert wait_for(fn -> connected.() == true end)
    :gen_tcp.close(third)
  end

  test "a helper registers when the listener appears and again after a socket loss", ctx do
    path = Ports.socket(ctx.dir)
    helper = MCP.Connection.monitor(path, "one.1")
    on_exit(fn -> send(helper, :stop) end)

    {:ok, listener} =
      :gen_tcp.listen(0, [:binary, ifaddr: {:local, path}, active: false, packet: 4])

    for _ <- 1..2 do
      assert {:ok, socket} = :gen_tcp.accept(listener, 3000)
      assert {:ok, bin} = :gen_tcp.recv(socket, 0, 1000)
      assert {:watch_tools, "one.1"} == :erlang.binary_to_term(bin, [:safe])
      :gen_tcp.close(socket)
    end

    ref = Process.monitor(helper)
    send(helper, :stop)
    assert_receive {:DOWN, ^ref, _, _, _}, 2000
  end

  test "a helper the runner refused asks again later, and is not gone for good", ctx do
    # A runner that has only just started may refuse the agent's own
    # tools for a moment; they then registered never again, and the agent
    # was said to have lost them while they answered.
    Application.put_env(:loopyard_runner, :tools_refused_ms, 100)
    on_exit(fn -> Application.delete_env(:loopyard_runner, :tools_refused_ms) end)
    path = Ports.socket(ctx.dir)

    {:ok, listener} =
      :gen_tcp.listen(0, [:binary, ifaddr: {:local, path}, active: false, packet: 4])

    helper = MCP.Connection.monitor(path, "one.1")
    on_exit(fn -> send(helper, :stop) end)

    assert {:ok, first} = :gen_tcp.accept(listener, 3000)
    assert {:ok, _} = :gen_tcp.recv(first, 0, 1000)
    refusal = {:error, "Only the agent's own process can use its Loopyard tools."}
    :ok = :gen_tcp.send(first, :erlang.term_to_binary(refusal))

    assert {:ok, second} = :gen_tcp.accept(listener, 3000)
    assert {:ok, bin} = :gen_tcp.recv(second, 0, 1000)
    assert {:watch_tools, "one.1"} == :erlang.binary_to_term(bin, [:safe])
    # Held this time: no third try while it is.
    assert {:error, :timeout} = :gen_tcp.accept(listener, 400)
    :gen_tcp.close(second)
  end

  test "a lost response never resubmits an approval", ctx do
    path = Ports.socket(ctx.dir)

    {:ok, listener} =
      :gen_tcp.listen(0, [:binary, ifaddr: {:local, path}, active: false, packet: 4])

    ask =
      Task.async(fn ->
        MCP.Connection.request(path, {:propose, "one", %{"kind" => "confirm"}})
      end)

    {:ok, client} = :gen_tcp.accept(listener, 2000)
    assert {:ok, _} = :gen_tcp.recv(client, 0, 1000)
    :gen_tcp.close(client)
    assert {:error, error} = Task.await(ask)
    assert error =~ "uncertain"
    assert {:error, :timeout} = :gen_tcp.accept(listener, 200)
  end

  test "an ask whose tools' connection closes is dropped, so nothing waits on it", ctx do
    ports(ctx, owns?: fn _, _ -> true end)
    id = agent(ctx)

    {:ok, conn} =
      :gen_tcp.connect({:local, Ports.socket(ctx.dir)}, 0, [:binary, active: false, packet: 4])

    :ok = :gen_tcp.send(conn, :erlang.term_to_binary({:propose, id, %{"kind" => "confirm"}}))
    assert_receive {:sent, {:propose, ^id, _ref, %{"kind" => "confirm"}}}, 3000
    assert length(Ports.proposals()) == 1
    assert Procs.waits_for() == 1

    :gen_tcp.close(conn)
    assert wait_for(fn -> Ports.proposals() == [] end)
    assert Procs.waits_for() == 0
  end

  test "a slow lookup cannot block a ping and expires independently", ctx do
    ports(ctx, owns?: fn _, _ -> true end)
    agent = agent(ctx)
    session = mcp(ctx, agent, [call(1, "list_actions", %{}), %{"id" => 2, "method" => "ping"}])
    assert_receive {:sent, {:propose, ^agent, ref, %{"kind" => "list"}}}, 3000
    send(Ports, {:lookup_expired, ref})
    assert [ping, lookup] = replies(session)
    assert ping["id"] == 2
    assert lookup["result"]["isError"]
    assert Ports.proposals() == []
  end

  test "an invalid call does not terminate the MCP session", ctx do
    session = mcp(ctx, "one", [call(1, "list_actions", 42), %{"id" => 2, "method" => "ping"}])
    assert [%{"error" => _}, %{"result" => %{}}] = Enum.sort_by(replies(session), & &1["id"])
  end

  test "a helper cannot register on another process", ctx do
    ports(ctx, owns?: fn _, _ -> false end)
    id = agent(ctx)
    socket = MCP.watch(Ports.socket(ctx.dir), id)
    assert {:ok, _} = :gen_tcp.recv(socket, 0, 2000)
    [{pid, _}] = Registry.lookup(LoopyardRunner.Registry, id)
    assert Proc.vitals(pid)["tools_connected"] == nil
    :gen_tcp.close(socket)
  end

  defp wait_for(fun),
    do:
      Enum.any?(1..100, fn _ ->
        fun.() ||
          (
            Process.sleep(50)
            false
          )
      end)

  # The MCP mode, fed `messages` on its stdin; what it printed, decoded.
  defp mcp(ctx, agent, messages) do
    input = Enum.map_join(messages, "", &(JSON.encode!(&1) <> "\n"))
    {:ok, io} = StringIO.open(input)

    task =
      Task.async(fn ->
        Process.group_leader(self(), io)
        MCP.main(["--home", ctx.dir, "--agent", agent])
      end)

    {task, io}
  end

  defp replies({task, io}) do
    :ok = Task.await(task, 20_000)
    {_in, out} = StringIO.contents(io)
    out |> String.split("\n", trim: true) |> Enum.map(&JSON.decode!/1)
  end

  defp call(id, tool, args),
    do: %{
      "jsonrpc" => "2.0",
      "id" => id,
      "method" => "tools/call",
      "params" => %{"name" => tool, "arguments" => args}
    }

  defp text(reply), do: get_in(reply, ["result", "content", Access.at(0), "text"])

  test "the MCP mode says what it is and lists its tools" do
    ask = fn _ -> flunk("nothing should be asked") end

    init =
      MCP.handle(
        %{
          "jsonrpc" => "2.0",
          "id" => 1,
          "method" => "initialize",
          "params" => %{"protocolVersion" => "2025-06-18"}
        },
        ask
      )

    assert init["result"]["protocolVersion"] == "2025-06-18"
    assert init["result"]["capabilities"] == %{"tools" => %{}}
    assert init["result"]["instructions"] =~ "Loopyard"
    assert MCP.handle(%{"jsonrpc" => "2.0", "method" => "notifications/initialized"}, ask) == nil

    tools = MCP.handle(%{"jsonrpc" => "2.0", "id" => 2, "method" => "tools/list"}, ask)

    assert Enum.map(tools["result"]["tools"], & &1["name"]) ==
             ~w(open_port close_port list_actions do_action confirm health list_agents send_message list_ports attach_file)

    assert hd(tools["result"]["tools"])["description"] =~ "running under Loopyard"

    bad = MCP.handle(call(3, "open_port", %{"port" => 70_000}), ask)
    assert bad["result"]["isError"] and text(bad) =~ "1 to 65535"

    assert MCP.handle(%{"jsonrpc" => "2.0", "id" => 4, "method" => "nope"}, ask)["error"]["code"] ==
             -32_601
  end

  test "only a finished file in this chat's outbox can be attached", %{dir: dir} do
    alias LoopyardRunner.Outbox
    path = Path.join(dir, "résumé.pdf")
    File.write!(path, "pdf")
    File.ln_s!(path, Path.join(dir, "alias"))
    ask = fn {:propose, request} -> {:ok, request} end

    assert {:ok, %{"kind" => "attachment", "data" => "cGRm", "name" => "résumé.pdf"}} =
             Outbox.attach(dir, "résumé.pdf", ask)

    for name <- ["alias", "../résumé.pdf", path, ".hidden", "missing", "bad\nname"] do
      assert {:error, _} = Outbox.attach(dir, name, ask)
    end

    reply =
      MCP.handle(call(1, "attach_file", %{"name" => "résumé.pdf"}), fn {:attach, "résumé.pdf"} ->
        {:ok, "sent"}
      end)

    assert text(reply) == "sent"
  end

  test "a message cannot supply a sender identity or skip review" do
    args = %{"recipient" => "dest", "message" => "hello", "routine" => true, "source" => "person"}

    reply =
      MCP.handle(call(1, "send_message", args), fn {:propose, request} ->
        assert request == %{"kind" => "message", "recipient" => "dest", "message" => "hello"}
        {:ok, "Delivered"}
      end)

    assert text(reply) == "Delivered"
  end

  test "send_message reads its attachments here and sends them up as bytes" do
    args = %{"recipient" => "dest", "message" => "see this", "attachments" => ["/w/shot.png"]}

    reply =
      MCP.handle(call(1, "send_message", args), fn {:enclose, request, paths} ->
        assert request == %{"kind" => "message", "recipient" => "dest", "message" => "see this"}
        assert paths == ["/w/shot.png"]
        {:ok, "Delivered"}
      end)

    assert text(reply) == "Delivered"

    bad = MCP.handle(call(2, "send_message", Map.put(args, "attachments", "/w/shot.png")), & &1)
    assert bad["result"]["isError"] and text(bad) =~ "list of absolute file paths"

    [tool] = for %{"name" => "send_message"} = t <- MCP.tools(), do: t
    assert tool["description"] =~ "instead of writing the path in the message"
    assert tool["inputSchema"]["properties"]["attachments"]["maxItems"] == 10
  end

  test "only files the agent can already read are attached, through links resolved", %{dir: dir} do
    alias LoopyardRunner.Enclosures
    home = Path.join(dir, "home")
    work = Path.join(dir, "work")
    files = Path.join([home, "files", "agent1"])
    other = Path.join([home, "files", "agent2"])
    outside = Path.join(dir, "outside")
    for d <- [work, files, other, outside, Path.join(work, ".git")], do: File.mkdir_p!(d)
    write = fn path, bytes -> tap(path, &File.write!(&1, bytes)) end

    shot = write.(Path.join(files, "Screenshot 1.png"), "png")
    log = write.(Path.join(work, "build.log"), "log")
    secret = write.(Path.join(outside, "id_rsa"), "secret")
    theirs = write.(Path.join(other, "theirs.png"), "theirs")
    hidden = write.(Path.join([work, ".git", "config"]), "token")
    env = write.(Path.join(work, ".env"), "KEY=1")
    File.ln_s!(secret, Path.join(work, "innocent.txt"))
    File.ln_s!(outside, Path.join(work, "linked"))

    roots = Enclosures.roots(home, "agent1.3", :error, {:ok, work})

    assert {:ok, [%{"name" => "Screenshot 1.png", "data" => "cG5n"}, %{"name" => "build.log"}]} =
             Enclosures.read([shot, log], roots)

    for path <- [
          secret,
          theirs,
          hidden,
          env,
          Path.join(work, "innocent.txt"),
          Path.join([work, "linked", "id_rsa"]),
          Path.join(work, "../outside/id_rsa"),
          "build.log",
          Path.join(work, "missing.png"),
          work
        ] do
      assert {:error, why} = Enclosures.read([path], roots), path
      assert is_binary(why)
    end

    assert {:error, "Attach at most 10 files" <> _} =
             Enclosures.read(List.duplicate(log, 11), roots)

    big = Path.join(work, "big.bin")
    {:ok, f} = File.open(big, [:write])
    :ok = :file.pwrite(f, Enclosures.max(), <<0>>)
    File.close(f)
    assert {:error, why} = Enclosures.read([big], roots)
    assert why =~ "larger than 30 MB"

    # The whole disk or the home folder is never a working folder to take from.
    assert Enclosures.roots(home, "agent1.3", :error, {:ok, "/"}) ==
             [elem(Enclosures.realpath(files), 1)]
  end

  test "list_agents asks the mothership for the other agents" do
    ask = fn {:propose, %{"kind" => "agents"}} -> {:ok, "- Email (Boringware): ready."} end
    reply = MCP.handle(call(1, "list_agents", %{}), ask)
    refute reply["result"]["isError"]
    assert text(reply) == "- Email (Boringware): ready."
  end

  test "a health timeout ends the scan itself and discards partial measurements", ctx do
    command = Path.join(ctx.dir, "slow-scan")
    pidfile = Path.join(ctx.dir, "scan.pid")

    File.write!(command, """
    #!/bin/sh
    echo $$ > "#{pidfile}"
    printf '1024\\t./partial\\n'
    exec /bin/sleep 30
    """)

    File.chmod!(command, 0o700)
    assert MCP.Footprint.read(command, 1_000) =~ "too large to measure quickly"
    pid = File.read!(pidfile) |> String.trim()

    assert wait_for(fn ->
             {_, status} = System.cmd("kill", ["-0", pid], stderr_to_stdout: true)
             status != 0
           end)
  end

  test "health is the fleet's figures from the mothership, and this folder's size from here" do
    ask = fn
      {:propose, %{"kind" => "health"}} ->
        {:ok, "Inference: 40% of the week used across 2 accounts."}
    end

    reply = MCP.handle(call(1, "health", %{}), ask)
    refute reply["result"]["isError"]
    assert text(reply) =~ "Inference: 40% of the week used"
    assert text(reply) =~ ~r/This folder: [\d.]+ (MB|GB)/
  end

  test "the health tool does not measure a home folder, which asks for Photos and iCloud" do
    # A `du` that says so if it is ever run.
    dir = Path.join(System.tmp_dir!(), "ly-du-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    marker = Path.join(dir, "ran")
    du = Path.join(dir, "du")
    File.write!(du, "#!/bin/sh\ntouch #{marker}\necho '1\t.'\n")
    File.chmod!(du, 0o755)

    home = System.user_home()
    assert MCP.Footprint.read(du, 1_000, home) =~ "home folder, which is not measured"
    assert MCP.Footprint.read(du, 1_000, Path.dirname(home)) =~ "not measured"
    assert MCP.Footprint.read(du, 1_000, "/") =~ "not measured"
    refute File.exists?(marker)

    # A project inside it is still measured.
    MCP.Footprint.read(du, 1_000, dir)
    assert File.exists?(marker)
    File.rm_rf!(dir)
  end

  test "an agent's Claude registers, lists and closes a port through the runner", ctx do
    ports(ctx, owns?: fn _proc, _peer -> true end)
    agent = agent(ctx)

    session = mcp(ctx, agent, [call(1, "open_port", %{"port" => 4567, "name" => "Rails app"})])
    assert_receive {:sent, {:port_opened, ^agent, 4567, %{"name" => "Rails app"}}}, 5_000
    # The mothership answers with where it serves it.
    Ports.ready(agent, 4567, ["http://localhost:4100"])
    [opened] = replies(session)
    refute opened["result"]["isError"]
    assert text(opened) =~ "http://localhost:4100"

    assert [{^agent, 4567, %{"name" => "Rails app"}}] = Ports.rows()

    [listed, closed, again] =
      replies(
        mcp(ctx, agent, [
          call(2, "list_ports", %{}),
          call(3, "close_port", %{"port" => 4567}),
          call(4, "close_port", %{"port" => 4567})
        ])
      )

    assert text(listed) =~ "4567 (Rails app): http://localhost:4100"
    refute closed["result"]["isError"]
    assert_receive {:sent, {:port_closed, ^agent, 4567}}
    assert again["result"]["isError"]
    assert Ports.rows() == []
  end

  test "restart asks for this agent only and cannot mark itself routine", ctx do
    ports(ctx, owns?: fn _proc, _peer -> true end)
    agent = agent(ctx)

    args = %{
      "action" => "restart",
      "value" => "now",
      "why" => "Load image support",
      "routine" => true,
      "agent" => "another"
    }

    session = mcp(ctx, agent, [call(1, "do_action", args)])
    assert_receive {:sent, {:propose, ^agent, ref, request}}, 5_000

    assert request == %{
             "kind" => "do",
             "action" => "restart",
             "value" => "now",
             "why" => "Load image support"
           }

    Ports.proposed(agent, ref, {:ok, "Declined."})
    assert [reply] = replies(session)
    assert text(reply) == "Declined."
  end

  test "a proposal waits for the mothership's answer, holding up nothing else", ctx do
    ports(ctx, owns?: fn _proc, _peer -> true end)
    agent = agent(ctx)

    session =
      mcp(ctx, agent, [
        call(1, "do_action", %{"action" => "rename", "value" => "Design", "why" => "asked"}),
        call(2, "list_ports", %{})
      ])

    assert_receive {:sent,
                    {:propose, ^agent, ref,
                     %{
                       "kind" => "do",
                       "action" => "rename",
                       "value" => "Design",
                       "why" => "asked"
                     }}},
                   5_000

    # Unanswered, it is said again after the next hello.
    assert [{:propose, ^agent, ^ref, %{"action" => "rename"}}] = Ports.proposals()

    # Observe the lookup while the proposal is still pending. If both
    # responses are released together their wire order is unspecified.
    {_, io} = session
    assert wait_for(fn -> elem(StringIO.contents(io), 1) != "" end)

    Ports.proposed(agent, ref, {:ok, "Done: Name Bugs to Design."})
    [listed, done] = replies(session)

    # The list was answered first: it did not wait behind the proposal.
    assert listed["id"] == 2
    assert done["id"] == 1 and text(done) == "Done: Name Bugs to Design."
    assert Ports.proposals() == []
  end

  test "Unicode approval text and responses survive stdio and leave the next call usable", ctx do
    ports(ctx, owns?: fn _proc, _peer -> true end)
    agent = agent(ctx)
    what = "Publish “Café” → TestFlight 🚀"
    ping = %{"jsonrpc" => "2.0", "method" => "ping", "id" => 2}
    session = mcp(ctx, agent, [call(1, "confirm", %{"what" => what}), ping])

    assert_receive {:sent, {:propose, ^agent, ref, %{"kind" => "confirm", "what" => ^what}}},
                   5_000

    Ports.proposed(agent, ref, {:ok, "Approved ✓"})
    assert [approval, %{"id" => 2, "result" => %{}}] = Enum.sort_by(replies(session), & &1["id"])
    assert approval["id"] == 1 and text(approval) == "Approved ✓"
  end

  test "a proposal ends with its process", ctx do
    ports(ctx, owns?: fn _proc, _peer -> true end)
    agent = agent(ctx)
    session = mcp(ctx, agent, [call(1, "confirm", %{"what" => "Push main"})])

    assert_receive {:sent,
                    {:propose, ^agent, _ref,
                     %{"kind" => "confirm", "what" => "Push main", "routine" => false}}},
                   5_000

    Ports.proc_ended(agent)
    [ended] = replies(session)
    assert ended["result"]["isError"] and text(ended) =~ "ended"
  end

  # A process of `agent`'s, its `n`th.
  defp nth(ctx, agent, n) do
    id = "#{agent}.#{n}"
    spec = %{cmd: "/bin/sleep", args: ["600"], cwd: ctx.dir, env: %{}}

    {:started, ^id, _} =
      Procs.start(id, spec, sink: fn _ -> :ok end, state_dir: Path.join(ctx.dir, "state"))

    on_exit(fn -> Proc.stop(id) end)
    id
  end

  defp ended(id) do
    Proc.stop(id)
    assert wait_for(fn -> Proc.os_pid(id) == nil end)
    Ports.proc_ended(id)
  end

  test "an agent started again has the ports it had, while the same server listens", ctx do
    ports(ctx)
    name = "b#{System.unique_integer([:positive])}"
    {:ok, server} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}])
    {:ok, port} = :inet.port(server)
    {:ok, closing} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}])
    {:ok, closed} = :inet.port(closing)
    {:ok, dying} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}])
    {:ok, dead} = :inet.port(dying)

    first = nth(ctx, name, 1)
    for p <- [port, closed, dead], do: registered(first, p)
    # One the agent closed itself, and one whose server goes with it.
    assert {:ok, _} = Ports.close(first, closed)
    ended(first)
    assert_receive {:sent, {:port_closed, ^first, ^port}}, 5_000
    :gen_tcp.close(dying)

    # Another agent's process has none of them.
    nth(ctx, "c#{System.unique_integer([:positive])}", 1)
    second = nth(ctx, name, 2)

    assert_receive {:sent, {:port_opened, ^second, ^port, %{"name" => "web", "again" => true}}},
                   10_000

    refute_receive {:sent, {:port_opened, _, _, _}}, 1_000
    assert [{^second, ^port, _}] = Ports.rows()
  end

  test "only the agent's own process may register its ports", ctx do
    # The real check: this VM is not part of the agent's process.
    ports(ctx)
    agent = agent(ctx)

    [refused] = replies(mcp(ctx, agent, [call(1, "open_port", %{"port" => 4567})]))
    assert refused["result"]["isError"]
    assert text(refused) =~ "Only the agent's own"
    refute_received {:sent, {:port_opened, _, _, _}}

    # And a process that is part of it is let in.
    os_pid = Proc.os_pid(agent)
    assert Ports.owns?(agent, os_pid)
    refute Ports.owns?(agent, String.to_integer(System.pid()))
    refute Ports.owns?("nobody.1", os_pid)
  end

  test "a socket peer's process id is the kernel's", ctx do
    path = Path.join(ctx.dir, "peer.sock")
    {:ok, listener} = :gen_tcp.listen(0, [:binary, ifaddr: {:local, path}, active: false])
    {:ok, _client} = :gen_tcp.connect({:local, path}, 0, [:binary, active: false])
    {:ok, server} = :gen_tcp.accept(listener)
    assert OS.peer_pid(server) == {:ok, String.to_integer(System.pid())}
  end

  test "the socket file is the owner's alone", ctx do
    ports(ctx)
    %File.Stat{mode: mode} = File.stat!(Ports.socket(ctx.dir))
    assert Bitwise.band(mode, 0o077) == 0
  end

  # A mothership's end in this VM: a Tether listener with no
  # `handle_stream/2`, and the runner's handler on the client that dials it,
  # over the socket file the same machine uses. The test opens streams as
  # the mothership's `Loopyard.Ports` does.
  defmodule Mothership do
    @behaviour Tether.Handler
    @impl true
    def handle_cast(_message, _peer), do: :ok
  end

  defp link(ctx) do
    path = Path.join(ctx.dir, "l.sock")
    secret = :crypto.strong_rand_bytes(32)
    shapes = Loopyard.Wire.Shapes

    common = [
      transport: :local,
      path: path,
      secret: secret,
      protocol: shapes.protocol(),
      versions: shapes.versions(),
      max_streams: shapes.max_streams()
    ]

    {:ok, listener} =
      Tether.listen(
        common ++ [handler: Mothership, authenticate: fn hello -> {:ok, hello.machine, %{}} end]
      )

    on_exit(fn -> Tether.stop(listener) end)

    {:ok, client} =
      Tether.connect(
        common ++ [handler: LoopyardRunner.Link.Handler, hello: %{machine: "m"}, assigns: %{}]
      )

    on_exit(fn -> Tether.stop(client) end)
    assert wait_for(fn -> Tether.whereis(listener, "m") != nil end)
    %{server: Tether.whereis(listener, "m"), client: client}
  end

  defp registered(agent, port) do
    task = Task.async(fn -> Ports.open(agent, port, "web") end)
    assert_receive {:sent, {:port_opened, ^agent, ^port, _}}, 5_000
    Ports.ready(agent, port, [])
    assert {:ok, _} = Task.await(task)
  end

  defp read_all(stream, acc \\ []) do
    case Tether.Stream.recv(stream, 10_000) do
      {:ok, bytes} -> read_all(stream, [acc | bytes])
      :eof -> {:eof, IO.iodata_to_binary(acc)}
      {:error, reason} -> {:error, reason, IO.iodata_to_binary(acc)}
    end
  end

  test "a stream is taken only for a port the process registered, on loopback, and carries both ways",
       ctx do
    ports(ctx)
    agent = agent(ctx)
    other = agent(ctx)
    {listener, port} = echo_server()
    %{server: server, client: client} = link(ctx)

    # Not registered: refused before anything is dialled.
    assert {:error, {:refused, :not_open}} = Tether.Stream.open(server, {:port, agent, port})
    assert {:error, :timeout} = :gen_tcp.accept(listener, 200)

    registered(agent, port)

    # Another process's port, by the same number, is not this one's.
    assert {:error, {:refused, :not_open}} = Tether.Stream.open(server, {:port, other, port})

    # No open names an address: anything but `{:port, proc, port}` (a host,
    # another shape, a port out of range) is not understood.
    for open <- [
          {:port, agent, port, "10.0.0.1"},
          {:port, agent, {10, 0, 0, 1}, port},
          {:tcp, port},
          {:port, agent, 0},
          {:port, agent, 70_000}
        ] do
      assert {:error, {:refused, :not_understood}} = Tether.Stream.open(server, open)
    end

    # The runner opens none: its mothership refuses every stream.
    assert {:error, {:refused, :not_understood}} =
             Tether.Stream.open(client, {:port, agent, port})

    {:ok, stream} = Tether.Stream.open(server, {:port, agent, port})
    {:ok, far} = :gen_tcp.accept(listener, 5_000)
    {:ok, {ip, _}} = :inet.peername(far)
    assert ip == {127, 0, 0, 1}
    echo(far)

    big = :crypto.strong_rand_bytes(3_000_000)
    :ok = Tether.Stream.send(stream, big)
    :ok = Tether.Stream.close(stream)
    assert {:eof, ^big} = read_all(stream)

    # Nothing listening at a registered port: refused, said as `:closed`.
    :gen_tcp.close(listener)
    assert {:error, {:refused, :closed}} = Tether.Stream.open(server, {:port, agent, port})

    # The process ends: its ports close, and their connections with them.
    {listener, port} = echo_server()
    registered(agent, port)
    {:ok, stream} = Tether.Stream.open(server, {:port, agent, port})
    {:ok, _far} = :gen_tcp.accept(listener, 5_000)
    Proc.stop(agent)
    assert_receive {:sent, {:port_closed, ^agent, ^port}}, 10_000
    assert {:error, {:reset, _}} = Tether.Stream.recv(stream, 10_000)
    assert Ports.rows() |> Enum.filter(&(elem(&1, 0) == agent)) == []
  end

  test "each direction ends by itself: half closes both ways", ctx do
    ports(ctx)
    agent = agent(ctx)
    {listener, port} = echo_server()
    %{server: server} = link(ctx)
    registered(agent, port)

    # The mothership's side ends first: the dev server reads to its end and
    # can still answer.
    {:ok, stream} = Tether.Stream.open(server, {:port, agent, port})
    {:ok, far} = :gen_tcp.accept(listener, 5_000)
    :ok = Tether.Stream.send(stream, "request")
    :ok = Tether.Stream.close(stream)
    assert {:ok, "request"} = :gen_tcp.recv(far, 7, 5_000)
    assert {:error, :closed} = :gen_tcp.recv(far, 0, 5_000)
    :ok = :gen_tcp.send(far, "answer after the end")
    :gen_tcp.close(far)
    assert {:eof, "answer after the end"} = read_all(stream)

    # The dev server ends first: the stream reads to :eof and the
    # mothership can still send.
    {:ok, far_listener} = {:ok, listener}
    {:ok, stream} = Tether.Stream.open(server, {:port, agent, port})
    {:ok, far} = :gen_tcp.accept(far_listener, 5_000)
    :ok = :gen_tcp.send(far, "said first")
    :ok = :gen_tcp.shutdown(far, :write)
    assert {:ok, "said first"} = Tether.Stream.recv(stream, 5_000)
    assert :eof = Tether.Stream.recv(stream, 5_000)
    :ok = Tether.Stream.send(stream, "still heard")
    :ok = Tether.Stream.close(stream)
    assert {:ok, "still heard"} = :gen_tcp.recv(far, 11, 5_000)
    assert {:error, :closed} = :gen_tcp.recv(far, 0, 5_000)
  end

  test "a port takes at most 64 connections at once", ctx do
    ports(ctx)
    agent = agent(ctx)
    {listener, port} = echo_server()
    %{server: server} = link(ctx)
    registered(agent, port)

    streams =
      for _ <- 1..64 do
        {:ok, stream} = Tether.Stream.open(server, {:port, agent, port})
        {:ok, _far} = :gen_tcp.accept(listener, 5_000)
        stream
      end

    assert {:error, {:refused, :busy}} = Tether.Stream.open(server, {:port, agent, port})
    # One ends, and its place is free again.
    :ok = Tether.Stream.reset(hd(streams))
    assert wait_for(fn -> match?({:ok, _}, Tether.Stream.open(server, {:port, agent, port})) end)
  end

  test "a process has at most sixteen ports", ctx do
    ports(ctx)
    agent = agent(ctx)

    for port <- 5001..5016 do
      task = Task.async(fn -> Ports.open(agent, port, nil) end)
      assert_receive {:sent, {:port_opened, ^agent, ^port, _}}, 5_000
      Ports.ready(agent, port, [])
      assert {:ok, _} = Task.await(task)
    end

    assert {:error, text} = Ports.open(agent, 5017, nil)
    assert text =~ "16 ports"
  end

  defp echo_server do
    {:ok, listener} =
      :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false, exit_on_close: false])

    {:ok, port} = :inet.port(listener)
    {listener, port}
  end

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
  end
end
