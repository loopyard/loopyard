defmodule Loopyard.PortsTest do
  # The mothership's ports end to end: a real agent process on the test
  # runner, the runner's ports in this VM, the real link, and Loopyard's own
  # listening port carrying TCP to an echo server on the "far" side.
  use Loopyard.Case, async: false

  alias Loopyard.{Claude, Ports}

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

    {:ok, far} = :gen_tcp.accept(listener, 5_000)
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

    {:ok, far} = :gen_tcp.accept(listener, 5_000)
    :gen_tcp.close(far)
    assert {:error, :closed} = :gen_tcp.recv(client, 0, 5_000)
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

    assert "--allowedTools=mcp__loopyard__open_port,mcp__loopyard__close_port,mcp__loopyard__list_ports,mcp__loopyard__list_actions,mcp__loopyard__do_action,mcp__loopyard__confirm" in spec.args
    assert List.last(spec.args) =~ "open_port"

    # An older runner says nothing about tools, and nothing is added.
    plain = Claude.start_spec(agent, "tok", nil, {nil, "abc.1"})
    refute Enum.any?(plain.args, &String.starts_with?(&1, "--mcp-config"))
    refute List.last(plain.args) =~ "open_port"
  end

  defp echo_server do
    {:ok, listener} = :gen_tcp.listen(0, [:binary, ip: {127, 0, 0, 1}, active: false])
    {:ok, port} = :inet.port(listener)
    {listener, port}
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
