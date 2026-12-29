defmodule LoopyardWeb.InstallOnStartTest do
  # A machine without its agent's coding agent installs it as the agent
  # starts, through the runner on that machine, and the page says so; and a
  # machine's page updates one it has.
  use Loopyard.Case, async: false

  use LoopyardWeb, :verified_routes

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint LoopyardWeb.Endpoint

  setup do
    on_exit(Loopyard.FakeInstaller.use(self()))
    was = Application.get_env(:loopyard, :claude_cmd)
    # A bare name, as on a machine: the runner looks for it, and lacks it.
    Application.put_env(:loopyard, :claude_cmd, Loopyard.FakeInstaller.program())
    on_exit(fn -> Application.put_env(:loopyard, :claude_cmd, was) end)
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  test "an agent whose machine lacks Claude Code shows it installing, then sends the queued message",
       %{conn: conn} = ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    assert_receive {:installer, installer, _version}, 10_000

    {:ok, page, _} = live(conn, ~p"/agents/#{agent.id}")
    eventually(fn -> has_element?(page, "#working", "Installing Claude Code") end)
    assert render(page) =~ "Claude Code is not on this machine yet, so Loopyard is installing it."
    refute render(page) =~ "Could not start"
    assert [%{text: "hello"}] = items(agent.id, :user)

    send(installer, :go)

    eventually(
      fn ->
        Enum.any?(Agents.view(agent.id).items, &(is_binary(&1[:text]) and &1.text =~ "echo:"))
      end,
      "the queued message answered"
    )

    eventually(fn -> phase(agent.id) == :ready end)
    refute has_element?(page, "#working", "Installing")
  end

  test "a machine's page shows each coding agent's version and updates it", %{conn: conn} = ctx do
    # The machine has Claude Code, and says how its runner installs agents.
    Machines.learned(ctx.machine.id, fn facts ->
      facts
      |> Map.put("claude", "2.1.0 (Claude Code)")
      |> Map.put("acp", %{"command" => "/usr/bin/true", "args" => ["acp"], "env" => %{}})
    end)

    eventually(fn -> Machines.facts(ctx.machine.id)["claude"] == "2.1.0 (Claude Code)" end)
    {:ok, page, _} = live(conn, ~p"/machines/#{ctx.machine.id}/software")
    assert has_element?(page, "#coding-agent-claude", "2.1.0")
    refute has_element?(page, "#coding-agent-claude button", "Install")

    # The server looks for every machine at once.
    was = Loopyard.Settings.get("agent_versions")
    on_exit(fn -> Loopyard.Settings.put("agent_versions", was) end)
    Loopyard.Settings.put("agent_versions", %{})
    test = self()

    Application.put_env(:loopyard, :harness_releases, fn ->
      send(test, :looked)
      [{"claude", {:ok, "2.1.5"}}]
    end)

    on_exit(fn -> Application.delete_env(:loopyard, :harness_releases) end)

    {:ok, all, _} = live(conn, ~p"/machines/software")
    all |> element("#check-harnesses", "Check for updates") |> render_click()
    assert_receive :looked, 2_000
    eventually(fn -> Loopyard.AgentVersions.fleet("claude") == "2.1.5" end)
    eventually(fn -> has_element?(all, "#check-harnesses", "Check for updates") end)
  end
end
