defmodule LoopyardWeb.RollbackOnMachineTest do
  # A machine keeps its coding agent up to date by itself. A new version that
  # does not start there is marked bad on that machine only, the agent
  # starts again on the version before, and both pages say so.
  use Loopyard.Case, async: false

  use LoopyardWeb, :verified_routes

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.{AgentVersions, FakeInstaller}
  alias LoopyardRunner.Tools

  @endpoint LoopyardWeb.Endpoint

  defp support(name), do: Path.expand("../support/#{name}", __DIR__)

  setup ctx do
    on_exit(FakeInstaller.use(self()))
    was = Application.get_env(:loopyard, :claude_cmd)
    Application.put_env(:loopyard, :claude_cmd, FakeInstaller.program())
    on_exit(fn -> Application.put_env(:loopyard, :claude_cmd, was) end)

    versions = Loopyard.Settings.get("agent_versions")
    on_exit(fn -> Loopyard.Settings.put("agent_versions", versions) end)
    Loopyard.Settings.put("agent_versions", %{})

    # 1.0.0 has worked; 1.1.0, fetched since, does not start.
    dir = Application.fetch_env!(:loopyard_runner, :tools_dir)

    for {v, script} <- [{"1.0.0", "fake_claude"}, {"1.1.0", "fake_claude_broken"}] do
      path = Path.join([dir, FakeInstaller.program(), v, FakeInstaller.program()])
      File.mkdir_p!(Path.dirname(path))
      File.cp!(support(script), path)
      File.chmod!(path, 0o755)
    end

    # Looked for today already: nothing is fetched while the test runs.
    File.touch!(Path.join([dir, FakeInstaller.program(), ".checked"]))
    AgentVersions.worked("claude", "1.0.0")

    # The machine's runner says what it has, as one that keeps failed
    # versions apart does.
    Machines.learned(ctx.machine.id, fn facts ->
      Map.put(
        facts,
        "acp",
        Map.merge(
          %{"command" => "/usr/bin/true", "args" => ["acp"], "env" => %{}},
          Tools.report()
        )
      )
    end)

    eventually(fn -> Loopyard.Installs.per_machine?(Machines.facts(ctx.machine.id)) end)
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  test "a version that fails to start is marked bad on its machine, and the agent goes on on the one before",
       %{conn: conn} = ctx do
    assert Loopyard.Claude.current_version(Machines.facts(ctx.machine.id)) == "1.1.0"
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")

    eventually(fn -> Enum.any?(said(agent.id), &(&1 =~ "echo:")) end, "an answer on 1.0.0", 800)

    # Marked on the machine itself: its runner passes over 1.1.0 now.
    assert Tools.bad(FakeInstaller.program()) == ["1.1.0"]
    assert Tools.find(FakeInstaller.program()) =~ "1.0.0"

    eventually(fn ->
      Loopyard.Claude.current_version(Machines.facts(ctx.machine.id)) == "1.0.0"
    end)

    # Nothing was pinned for every machine.
    assert AgentVersions.pin("claude") == nil

    {:ok, page, _} = live(conn, ~p"/agents/#{agent.id}")
    assert render(page) =~ "Claude Code 1.1.0 failed to start; using 1.0.0."

    {:ok, machine, _} = live(conn, ~p"/machines/#{ctx.machine.id}")
    row = machine |> element("#coding-agent-claude") |> render()
    assert row =~ "Claude Code 1.1.0 failed to start; using 1.0.0"
    assert row =~ "1.0.0"
    assert has_element?(machine, "#coding-agent-claude button", "Check for updates")
  end

  test "when the version before does not start either, the mark is taken back", ctx do
    dir = Application.fetch_env!(:loopyard_runner, :tools_dir)
    old = Path.join([dir, FakeInstaller.program(), "1.0.0", FakeInstaller.program()])
    File.cp!(support("fake_claude_broken"), old)
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")

    eventually(
      fn ->
        Enum.any?(
          items(agent.id, :note),
          &(&1[:text] =~ "either, so the version was not the problem")
        )
      end,
      "the second failure said",
      800
    )

    eventually(fn -> Tools.bad(FakeInstaller.program()) == [] end)
    # Once, never in a loop.
    assert Enum.count(items(agent.id, :note), &(&1[:text] =~ "failed to start; using")) == 1
  end

  test "a machine page says when it last looked for a newer version", %{conn: conn} = ctx do
    {:ok, machine, _} = live(conn, ~p"/machines/#{ctx.machine.id}")
    row = machine |> element("#coding-agent-claude") |> render()
    assert row =~ "Checked for updates"
    assert row =~ "1.1.0"
  end
end
