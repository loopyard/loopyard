defmodule Loopyard.RunnerLinkTest do
  # The runner on Loopyard's own machine, linked through a Unix socket with
  # Hermetic instead of the WebSocket: the real runner link, a real OS
  # process, and only Claude a stand-in. One runner link per VM, so not
  # async.
  use ExUnit.Case, async: false

  import Loopyard.Case, only: [eventually: 2, said: 1, phase: 1]

  alias Loopyard.{Accounts, Agents, Machines, RunnerLink}

  setup do
    start_supervised!(RunnerLink)
    machine = Machines.local()

    link = [
      url: "http://127.0.0.1:1",
      socket: RunnerLink.path(),
      token: File.read!(Machines.local_token_file()),
      machine: machine.name
    ]

    start_supervised!({LoopyardRunner.Link, link})
    eventually(fn -> Machines.attached?(machine.id) end, "the local runner attached")

    {:ok, account} =
      Accounts.add(
        "l-#{System.unique_integer([:positive])}",
        "sk-ant-tok-l-" <> String.duplicate("x", 40)
      )

    {:ok, machine: machine, account: account, link: link}
  end

  test "the socket is its owner's alone, in a folder no one else can open" do
    assert {:ok, %{mode: dir}} = File.stat(Path.dirname(RunnerLink.path()))
    assert Bitwise.band(dir, 0o077) == 0
    assert {:ok, %{mode: file}} = File.stat(RunnerLink.path())
    assert Bitwise.band(file, 0o077) == 0
  end

  test "an agent on this machine runs over it, and its answer comes back", ctx do
    {:ok, agent} =
      Agents.create(%{
        "folder" => System.tmp_dir!(),
        "machine_id" => ctx.machine.id,
        "account_id" => ctx.account.id
      })

    on_exit(fn -> Agents.archive(agent.id) end)

    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> Enum.any?(said(agent.id), &(&1 =~ "echo:")) end, "an answer")
    eventually(fn -> phase(agent.id) == :ready end, "the agent being ready")
    assert [text] = Enum.filter(said(agent.id), &(&1 =~ "echo:"))
    assert text =~ "turn 1"
  end

  test "the runner shows as linked over the socket" do
    [{_id, peer}] = Hermetic.peers(RunnerLink.listener())

    assert {:ok, %{link: :local, status: :up, protocol: "loopyard.wire", version: 1}} =
             Hermetic.info(peer)
  end

  test "a runner that can't prove the token is never attached", ctx do
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")

    start_supervised!(
      {LoopyardRunner.Link, Keyword.put(ctx.link, :token, String.duplicate("x", 43))}
    )

    Process.sleep(500)
    refute Machines.attached?(ctx.machine.id)
  end

  test "the machine comes back when the runner reconnects", ctx do
    stop_supervised!(LoopyardRunner.Link)
    eventually(fn -> not Machines.attached?(ctx.machine.id) end, "the machine going offline")
    start_supervised!({LoopyardRunner.Link, ctx.link})
    eventually(fn -> Machines.attached?(ctx.machine.id) end, "the machine back")
  end
end
