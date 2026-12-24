defmodule Loopyard.HarnessesTest do
  # The server looks for releases itself and tells every machine. A runner
  # from before the `harness` message is fetched for, the way the machine
  # page's Install does it, and keeps working as before.
  use Loopyard.Case, async: false

  alias Loopyard.{AgentVersions, Harnesses, Installs}

  setup do
    was = Loopyard.Settings.get("agent_versions")
    on_exit(fn -> Loopyard.Settings.put("agent_versions", was) end)
    Loopyard.Settings.put("agent_versions", %{})
    on_exit(fn -> Application.delete_env(:loopyard, :harness_releases) end)
    :ok
  end

  defp releases(list) do
    test = self()

    Application.put_env(:loopyard, :harness_releases, fn ->
      send(test, :looked)
      list
    end)
  end

  test "a look keeps each release, and a failed look says why without losing the last" do
    releases([
      {"claude", {:ok, "2.1.354"}},
      {"codex", {:ok, "0.9.4"}},
      {"node", {:ok, "v24.2.0"}}
    ])

    Harnesses.check()
    assert_receive :looked, 2_000
    eventually(fn -> not Harnesses.checking?() end)
    assert AgentVersions.fleet("claude") == "2.1.354"
    assert AgentVersions.fleet("codex") == "0.9.4"
    assert AgentVersions.fleet("node") == "v24.2.0"

    assert Harnesses.versions() == %{
             "claude" => "2.1.354",
             "codex-acp" => "0.9.4",
             "node" => "v24.2.0"
           }

    releases([{"claude", {:error, "Anthropic's release server could not be reached."}}])
    Harnesses.check()
    assert_receive :looked, 2_000
    eventually(fn -> AgentVersions.info("claude").error != nil end)
    assert AgentVersions.fleet("claude") == "2.1.354"
  end

  test "one look at a time" do
    gate = self()

    Application.put_env(:loopyard, :harness_releases, fn ->
      send(gate, {:looking, self()})

      receive do
        :go -> [{"claude", {:ok, "2.1.354"}}]
      end
    end)

    Harnesses.check()
    assert_receive {:looking, looker}, 2_000
    assert Harnesses.checking?()
    Harnesses.check()
    refute_receive {:looking, _}, 200
    send(looker, :go)
    eventually(fn -> not Harnesses.checking?() end)
  end

  test "a runner from before is fetched for with install-agent NAME@VERSION", ctx do
    Machines.learned(ctx.machine.id, fn facts ->
      Map.put(facts, "acp", %{
        "command" => "/usr/bin/true",
        "args" => ["acp"],
        "env" => %{},
        "versions" => %{"claude" => %{"2.1.346" => "/t/claude"}}
      })
    end)

    eventually(fn -> get_in(Machines.facts(ctx.machine.id), ["acp", "versions"]) end)
    refute get_in(Machines.facts(ctx.machine.id), ["acp", "follows"])

    AgentVersions.released("claude", {:ok, "2.1.354"})
    eventually(fn -> Installs.state(ctx.machine.id, "claude@2.1.354") != nil end)
    # Codex is not on it: nothing is fetched for it.
    AgentVersions.released("codex", {:ok, "0.9.4"})
    Process.sleep(200)
    assert Installs.state(ctx.machine.id, "codex@0.9.4") == nil
  end
end
