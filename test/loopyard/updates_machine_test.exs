defmodule Loopyard.UpdatesMachineTest do
  # A machine brought up to date for real (`Loopyard.Updates` with its own
  # steps, `Loopyard.Updates.Machine`): the test machine's real runner
  # link, agents running the stand-in for Claude, and a newer Claude Code
  # named for every machine. One runner link per VM, so not async.
  use Loopyard.Case, async: false

  alias Loopyard.{AgentVersions, Updates}
  alias Loopyard.Updates.Machine

  setup do
    was = Loopyard.Settings.get("agent_versions")
    on_exit(fn -> Loopyard.Settings.put("agent_versions", was) end)
    Loopyard.Settings.put("agent_versions", %{})

    for {key, ms} <- [
          update_finish_ms: 300,
          update_wind_ms: 300,
          update_interrupt_ms: 1_500,
          update_drain_ms: 4_000,
          update_retry_grace_ms: 2_000
        ] do
      Application.put_env(:loopyard, key, ms)
      on_exit(fn -> Application.delete_env(:loopyard, key) end)
    end

    :ok
  end

  defp support(name), do: Path.expand("../support/#{name}", __DIR__)

  # A stand-in Claude Code that says it is `version`.
  defp claude_saying(version) do
    path = Path.join(System.tmp_dir!(), "ly-update-claude-#{System.unique_integer([:positive])}")

    File.write!(
      path,
      "#!/bin/sh\nFAKE_CLAUDE_VERSION=#{version} exec '#{support("fake_claude")}' \"$@\"\n"
    )

    File.chmod!(path, 0o755)
    on_exit(fn -> File.rm(path) end)
    path
  end

  # What the machine's runner says it has, and whether each runs.
  defp versions_here(ctx, versions, runs \\ nil) do
    acp = %{"versions" => %{"claude" => versions}}
    acp = if runs, do: Map.put(acp, "runs", %{"claude" => runs}), else: acp
    Machines.learned(ctx.machine.id, &Map.put(&1, "acp", acp))
    eventually(fn -> Machines.facts(ctx.machine.id)["acp"] == acp end)
  end

  defp answers(id), do: Enum.filter(said(id), &(&1 =~ "echo:"))
  defp status(id), do: Agents.status(Agents.get(id))
  defp pass, do: Updates.view().pass

  defp working(ctx, text) do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, text)
    eventually(fn -> status(agent.id).phase == :working end, "the agent working", 800)
    eventually(fn -> status(agent.id)[:version] == "2.1.346" end, "its version said", 800)
    agent
  end

  # The pass moved along now rather than at its next look.
  defp until_pass(fun, what) do
    eventually(
      fn ->
        Updates.look()
        fun.(pass())
      end,
      what,
      600
    )
  end

  defp behind(ctx) do
    old = claude_saying("2.1.346")
    versions_here(ctx, %{"2.1.346" => old})
    AgentVersions.released("claude", {:ok, "2.1.346"})
    old
  end

  test "how a machine stands: up to date, then behind on a version it lacks", ctx do
    behind(ctx)
    assert %{attached: true, behind: [], back: nil} = Machine.look(ctx.machine.id)

    AgentVersions.released("claude", {:ok, "2.1.355"})
    assert %{behind: ["Claude Code 2.1.355"]} = Machine.look(ctx.machine.id)
    assert Machine.proof(ctx.machine.id) == :waiting
    Updates.look()
    assert is_integer(Updates.view().machines[ctx.machine.id].since)
  end

  test "Update: an agent mid-turn leaves a note, the machine shows the version runs, and the agent carries on on it",
       ctx do
    old = behind(ctx)
    agent = working(ctx, "slow build")
    first = Agents.get(agent.id).session_id
    AgentVersions.released("claude", {:ok, "2.1.355"})

    assert :ok = Updates.update(ctx.machine.id)
    assert %{at: at, step: :draining, by: :hand} = pass()
    assert at == ctx.machine.id
    eventually(fn -> status(agent.id)[:update] == :held end, "the agent held", 800)
    assert [note] = answers(agent.id)
    assert note =~ "session " <> first

    # Held until the machine has the version: it is not there yet.
    until_pass(&(&1.step == :switching), "the machine switching")
    Process.sleep(300)
    Updates.look()
    assert pass().step == :switching
    assert status(agent.id)[:update] == :held

    # Fetched, and it answers its version command.
    versions_here(
      ctx,
      %{"2.1.346" => old, "2.1.355" => claude_saying("2.1.355")},
      %{"2.1.355" => true}
    )

    until_pass(&(&1.state == :done), "the pass being done")
    assert pass().moved == [ctx.machine.id]
    eventually(fn -> length(answers(agent.id)) == 2 end, "the agent carrying on", 800)
    eventually(fn -> status(agent.id).phase == :ready end)

    assert Enum.at(answers(agent.id), 1) =~ "session " <> first
    assert status(agent.id)[:version] == "2.1.355"
    assert status(agent.id)[:update] == nil
    assert Agents.get(agent.id).incarnation == 2
    assert %{behind: []} = Machine.look(ctx.machine.id)
    Updates.look()
    assert Updates.view().machines[ctx.machine.id].since == nil
  end

  test "one agent working and one waiting on an approval: the first is drained, the second still waits on the same request",
       ctx do
    old = behind(ctx)
    busy = working(ctx, "sub look around")
    asking = agent(ctx)
    :ok = Agents.send_message(asking.id, "run rm -rf build")

    open = fn ->
      Enum.filter(Agents.view(asking.id).items, &(&1[:status] == :open))
    end

    [ask] = eventually(fn -> if(open.() != [], do: open.()) end, "the approval", 800)
    proc = Agents.proc_id(Agents.get(asking.id))
    AgentVersions.released("claude", {:ok, "2.1.355"})

    versions_here(
      ctx,
      %{"2.1.346" => old, "2.1.355" => claude_saying("2.1.355")},
      %{"2.1.355" => true}
    )

    :ok = Updates.update_all()
    until_pass(&(&1.state == :done), "the pass being done")
    eventually(fn -> length(answers(busy.id)) == 2 end, "the working agent carrying on", 800)
    assert status(busy.id)[:version] == "2.1.355"

    # The one that waited: same process, same card, nothing said to it.
    assert Agents.proc_id(Agents.get(asking.id)) == proc
    assert [^ask] = open.()
    assert status(asking.id)[:update] == nil
    assert answers(asking.id) == []
    "ask:" <> request = ask.id
    :ok = Agents.answer(asking.id, request, :allow)
    eventually(fn -> "you answered" in said(asking.id) end, "its answer arriving", 800)
  end

  test "only a coding agent's version changes: an agent already on it is left alone", ctx do
    old = behind(ctx)
    busy = working(ctx, "slow build")
    AgentVersions.released("claude", {:ok, "2.1.355"})

    versions_here(
      ctx,
      %{"2.1.346" => old, "2.1.355" => claude_saying("2.1.355")},
      %{"2.1.355" => true}
    )

    # Started after the version was named: on it from its first turn.
    fresh = agent(ctx)
    :ok = Agents.send_message(fresh.id, "hello")
    eventually(fn -> status(fresh.id).phase == :ready end, "the new agent ready", 800)
    assert status(fresh.id)[:version] == "2.1.355"
    proc = Agents.proc_id(Agents.get(fresh.id))
    incarnation = Agents.get(fresh.id).incarnation

    :ok = Updates.update(ctx.machine.id)
    until_pass(&(&1.state == :done), "the pass being done")
    eventually(fn -> status(busy.id)[:version] == "2.1.355" end, "the working agent moved", 800)

    assert Agents.proc_id(Agents.get(fresh.id)) == proc
    assert Agents.get(fresh.id).incarnation == incarnation
    assert length(answers(fresh.id)) == 1
  end

  test "a version that is there is not proven until its runner has said whether it runs", ctx do
    old = behind(ctx)
    AgentVersions.released("claude", {:ok, "2.1.355"})
    new = claude_saying("2.1.355")

    # A runner that says whether versions run, and has not for this one:
    # what it said of the version before is no proof of this one.
    versions_here(ctx, %{"2.1.346" => old, "2.1.355" => new}, %{"2.1.346" => true})
    assert Machine.proof(ctx.machine.id) == :waiting
    versions_here(ctx, %{"2.1.346" => old, "2.1.355" => new}, %{})
    assert Machine.proof(ctx.machine.id) == :waiting

    versions_here(ctx, %{"2.1.346" => old, "2.1.355" => new}, %{"2.1.355" => true})
    assert Machine.proof(ctx.machine.id) == :proven

    # A runner from before it said so is taken at its word that it is there.
    versions_here(ctx, %{"2.1.346" => old, "2.1.355" => new})
    assert Machine.proof(ctx.machine.id) == :proven
  end

  test "a version that is there but does not run stops the pass, and the agent carries on all the same",
       ctx do
    old = behind(ctx)
    agent = working(ctx, "slow build")
    AgentVersions.released("claude", {:ok, "2.1.355"})

    versions_here(
      ctx,
      %{"2.1.346" => old, "2.1.355" => claude_saying("2.1.355")},
      %{"2.1.355" => false}
    )

    assert {:failed, why} = Machine.proof(ctx.machine.id)
    assert why == "Claude Code 2.1.355 is not ready: It is there, but does not run."

    :ok = Updates.update(ctx.machine.id)
    until_pass(&(&1.state == :stopped), "the pass stopping")
    assert %{machine: id, why: ^why} = pass().stopped
    assert id == ctx.machine.id
    assert pass().moved == []

    eventually(fn -> length(answers(agent.id)) == 2 end, "the agent carrying on", 800)
    assert status(agent.id)[:update] == nil
  end

  test "Try again once the version was put right: what its runner said before is not held against it",
       ctx do
    old = behind(ctx)
    agent = working(ctx, "slow build")
    AgentVersions.released("claude", {:ok, "2.1.355"})
    here = %{"2.1.346" => old, "2.1.355" => claude_saying("2.1.355")}
    versions_here(ctx, here, %{"2.1.355" => false})

    :ok = Updates.update(ctx.machine.id)
    until_pass(&(&1.step == :switching), "the machine switching")
    Updates.look()
    assert pass().state == :going

    # Its runner, named the version again, asked afresh: it runs now.
    versions_here(ctx, here, %{"2.1.355" => true})
    until_pass(&(&1.state == :done), "the pass being done")
    eventually(fn -> status(agent.id)[:version] == "2.1.355" end, "the agent on it", 800)
  end

  test "an agent that will not settle does not hold the machine up for ever", ctx do
    old = behind(ctx)
    agent = working(ctx, "slow ignore once")
    AgentVersions.released("claude", {:ok, "2.1.355"})

    versions_here(
      ctx,
      %{"2.1.346" => old, "2.1.355" => claude_saying("2.1.355")},
      %{"2.1.355" => true}
    )

    :ok = Updates.update(ctx.machine.id)
    until_pass(&(&1.state == :done), "the pass being done")

    assert Enum.any?(items(agent.id, :note), &(&1.text =~ "it did not settle in time"))
    eventually(fn -> answers(agent.id) != [] end, "the agent carrying on", 800)
  end

  describe "only what has to start again is stopped" do
    # The server offers the machine another program, and the machine says
    # its processes are `kept` or not.
    defp offered(ctx) do
      downloads = Loopyard.path("downloads")
      File.mkdir_p!(downloads)
      served = Path.join(downloads, LoopyardRunner.Update.build_name())
      File.write!(served, "#!/bin/sh\nid=\"srv-B\"\nexit 0\n")
      on_exit(fn -> File.rm(served) end)
      facts = %{"build" => "run-A", "program" => LoopyardRunner.Update.build_name()}
      Machines.learned(ctx.machine.id, &Map.merge(&1, facts))
      eventually(fn -> match?(%{software: %{}}, Machine.look(ctx.machine.id)) end, "being behind")
    end

    defp vitals(ctx, rows) do
      Machines.vitals(ctx.machine.id, %{"procs" => rows})
      m = fn -> Enum.find(Machines.list(), &(&1.machine.id == ctx.machine.id)) end
      eventually(fn -> m.().vitals["procs"] == rows end, "its vitals")
    end

    defp row(agent, more), do: Map.merge(%{"id" => Agents.proc_id(Agents.get(agent.id))}, more)

    defp idle(ctx) do
      agent = agent(ctx)
      :ok = Agents.send_message(agent.id, "hello")
      eventually(fn -> status(agent.id).phase == :ready end, "the agent ready", 800)
      agent
    end

    test "a switch every keeper carries stops nobody, by hand too, working or not", ctx do
      behind(ctx)
      busy = working(ctx, "slow build")
      still = idle(ctx)
      offered(ctx)
      vitals(ctx, [row(busy, %{"kept" => true}), row(still, %{"kept" => true, "keeper" => 1})])

      assert %{stops: [], stays: [_, _], cut: 0} = Machine.plan(ctx.machine.id)
      assert Machine.ready?(ctx.machine.id)
      assert Machine.quiet?(ctx.machine.id)
      assert :ok = Machine.drain(ctx.machine.id, :hand)
      assert status(busy.id).phase == :working and status(busy.id)[:update] == nil
      assert status(still.id)[:update] == nil
      assert Machine.drained?(ctx.machine.id)
    end

    test "only the one no keeper carries is stopped, and the machine says how many it would cut",
         ctx do
      behind(ctx)
      kept = idle(ctx)
      loose = idle(ctx)
      offered(ctx)
      vitals(ctx, [row(kept, %{"kept" => true}), row(loose, %{"kept" => false})])

      id = loose.id
      assert %{stops: [%{id: ^id, why: why}], cut: 1} = Machine.plan(ctx.machine.id)
      assert why =~ "an update of its machine to Loopyard srv-B"
      assert Machine.waits_on(ctx.machine.id) == {:cut, 1}
      refute Machine.ready?(ctx.machine.id)

      assert :ok = Machine.drain(ctx.machine.id, :hand)
      eventually(fn -> status(loose.id)[:update] == :held end, "it being held", 800)
      assert status(kept.id)[:update] == nil and status(kept.id).phase == :ready
      Machine.pick_up(ctx.machine.id)
    end

    test "a keeper the new runner no longer speaks with has to change: its agent is stopped",
         ctx do
      behind(ctx)
      agent = idle(ctx)
      offered(ctx)
      vitals(ctx, [row(agent, %{"kept" => true, "keeper" => 999})])
      assert %{stops: [_], cut: 1} = Machine.plan(ctx.machine.id)
      refute Machine.ready?(ctx.machine.id)
    end

    test "up to date: Update does nothing to anyone there", ctx do
      behind(ctx)
      busy = working(ctx, "slow build")
      proc = Agents.proc_id(Agents.get(busy.id))
      :ok = Updates.update_all()
      until_pass(&(&1.state == :done), "the pass being done")
      assert Agents.proc_id(Agents.get(busy.id)) == proc
      assert status(busy.id).phase == :working and answers(busy.id) == []
      assert Updates.history(ctx.machine.id, 1) |> Enum.all?(&(&1["until"] != nil))
    end

    test "a newer version than the one named, or one never said, is no reason to stop", ctx do
      old = behind(ctx)
      agent = idle(ctx)
      versions_here(ctx, %{"2.1.346" => old, "2.1.340" => claude_saying("2.1.340")})
      AgentVersions.released("claude", {:ok, "2.1.340"})
      assert %{stops: [], stays: [%{id: id}]} = Machine.plan(ctx.machine.id)
      assert id == agent.id
    end
  end
end
