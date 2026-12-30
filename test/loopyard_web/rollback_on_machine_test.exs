defmodule LoopyardWeb.RollbackOnMachineTest do
  # Every machine runs the version of its coding agent the mothership names.
  # A version that does not start on a machine is held back for every
  # machine, the agent starts again on the version before, the runner is
  # told, and the pages say so. Check for updates looks once for all.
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

    # 1.0.0 has worked; 1.1.0, the newest release, does not start.
    dir = Application.fetch_env!(:loopyard_runner, :tools_dir)

    for {v, script} <- [{"1.0.0", "fake_claude"}, {"1.1.0", "fake_claude_broken"}] do
      path = Path.join([dir, FakeInstaller.program(), v, FakeInstaller.program()])
      File.mkdir_p!(Path.dirname(path))
      File.cp!(support(script), path)
      File.chmod!(path, 0o755)
    end

    AgentVersions.worked("claude", "1.0.0")

    # The machine's runner says what it has, as one that follows does.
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

    eventually(fn -> match?(%{"acp" => %{"follows" => true}}, Machines.facts(ctx.machine.id)) end)
    AgentVersions.released("claude", {:ok, "1.1.0"})
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  test "a version that fails to start is held for every machine, and the agent goes on on the one before",
       %{conn: conn} = ctx do
    assert AgentVersions.fleet("claude") == "1.1.0"
    # The runner is told the version every machine runs.
    eventually(fn -> Tools.named(FakeInstaller.program()) == "1.1.0" end)

    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")

    eventually(fn -> Enum.any?(said(agent.id), &(&1 =~ "echo:")) end, "an answer on 1.0.0", 800)

    assert %{fleet: "1.0.0", held: ["1.1.0"], pin: nil} = AgentVersions.info("claude")
    # And told again: agents asking for no version run 1.0.0 there too.
    eventually(fn -> Tools.named(FakeInstaller.program()) == "1.0.0" end)
    assert Tools.find(FakeInstaller.program()) =~ "1.0.0"

    {:ok, page, _} = live(conn, ~p"/agents/#{agent.id}")
    html = render(page)
    assert html =~ "Claude Code 1.1.0 did not start."
    assert html =~ "every machine went back to 1.0.0, the last version that worked"

    {:ok, machine, _} = live(conn, ~p"/machines/#{ctx.machine.id}/software")
    row = machine |> element("#coding-agent-claude") |> render()
    assert row =~ "Claude Code 1.1.0 did not work, so every machine went back to 1.0.0"
    # The versions are every machine's: looked for on the one page for them.
    assert has_element?(machine, ~s|a#to-software[href="/software"]|)

    {:ok, index, _} = live(conn, ~p"/software")
    harness = index |> element("#harness-claude") |> render()
    assert harness =~ "1.0.0"
    assert harness =~ "1.1.0 did not start on a machine, so every machine went back to 1.0.0"
    refute harness =~ "data-short"
  end

  test "when the version before does not start either, the hold is taken back", ctx do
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

    assert AgentVersions.info("claude").held == []
    assert AgentVersions.fleet("claude") == "1.1.0"
    # Once, never in a loop.
    assert Enum.count(items(agent.id, :note), &(&1[:text] =~ "every machine went back")) == 1
  end

  test "Check for updates looks once for every machine; a machine fetching it is said, then on it",
       %{conn: conn} = ctx do
    test = self()

    Application.put_env(:loopyard, :harness_releases, fn ->
      send(test, :looked)
      [{"claude", {:ok, "1.2.0"}}, {"node", {:error, "nodejs.org could not be reached."}}]
    end)

    on_exit(fn -> Application.delete_env(:loopyard, :harness_releases) end)

    {:ok, index, _} = live(conn, ~p"/software")
    index |> element("#check-harnesses") |> render_click()
    assert_receive :looked, 2_000

    # The runner is told, and fetches exactly 1.2.0.
    assert_receive {:installer, installer, "1.2.0"}, 5_000
    assert AgentVersions.fleet("claude") == "1.2.0"

    eventually(fn -> render(index) =~ "Looked for new versions" end)
    assert index |> element("#harness-claude") |> render() =~ "1.2.0"

    {:ok, machine, _} = live(conn, ~p"/machines/#{ctx.machine.id}/software")

    # It said what it has before the fetch: it lags, and is said to.
    Machines.tools(ctx.machine.id, Tools.report())

    eventually(fn ->
      render(machine) =~ "Has 1.1.0; fetching 1.2.0, which every machine runs"
    end)

    eventually(fn ->
      index |> element("#harness-claude") |> render() =~ "on 1.1.0"
    end)

    send(installer, :go)

    eventually(fn ->
      get_in(Machines.facts(ctx.machine.id), ["acp", "versions", FakeInstaller.program(), "1.2.0"])
    end)

    eventually(fn -> not has_element?(index, "#harness-claude [data-short]") end)

    # A new agent starts on it.
    assert Tools.find(FakeInstaller.program()) =~ "1.2.0"
  end

  test "a machine that has the named version but cannot run it is not counted as on it",
       %{
         conn: conn
       } = ctx do
    program = FakeInstaller.program()
    fleet = AgentVersions.fleet("claude")
    assert fleet in Loopyard.Installs.versions(Machines.facts(ctx.machine.id), "claude")

    {:ok, index, _} = live(conn, ~p"/software")
    # What the test before left of this machine may still be on its way.
    eventually(fn -> not has_element?(index, "#harness-claude [data-short]") end)

    # Its runner asked the version's own command, and it did not answer.
    says = fn ran ->
      Machines.learned(ctx.machine.id, fn facts ->
        put_in(facts, ["acp", "runs"], %{program => %{fleet => ran}})
      end)
    end

    says.(false)

    eventually(fn ->
      html = index |> element("#harness-claude") |> render()
      html =~ "0 of 1" and html =~ "cannot run it"
    end)

    {:ok, machine, _} = live(conn, ~p"/machines/#{ctx.machine.id}/software")

    assert machine |> element("#coding-agent-claude") |> render() =~
             "Has #{fleet}, which every machine runs, but it does not run here"

    # Put right, and asked again: on it.
    says.(true)
    eventually(fn -> not has_element?(index, "#harness-claude [data-short]") end)
    refute index |> element("#harness-claude") |> render() =~ "cannot run it"
  end

  test "a named version the machine could not fetch is said, and the machine runs its own meanwhile",
       %{conn: conn} = ctx do
    Application.put_env(:loopyard, :harness_releases, fn -> [{"claude", {:ok, "1.3.0"}}] end)
    on_exit(fn -> Application.delete_env(:loopyard, :harness_releases) end)
    Loopyard.Harnesses.check()
    assert_receive {:installer, installer, "1.3.0"}, 5_000
    send(installer, :fail)

    eventually(fn ->
      get_in(Machines.facts(ctx.machine.id), ["acp", "failed", FakeInstaller.program(), "version"]) ==
        "1.3.0"
    end)

    {:ok, machine, _} = live(conn, ~p"/machines/#{ctx.machine.id}/software")
    assert render(machine) =~ "Could not fetch 1.3.0: Claude Code 1.3.0 could not be fetched"

    {:ok, index, _} = live(conn, ~p"/software")
    assert index |> element("#harness-claude") |> render() =~ "could not fetch it"
  end
end
