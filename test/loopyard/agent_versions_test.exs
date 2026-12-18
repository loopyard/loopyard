defmodule Loopyard.AgentVersionsTest do
  use Loopyard.Case, async: false

  alias Loopyard.AgentVersions

  setup do
    was = Loopyard.Settings.get("agent_versions")
    on_exit(fn -> Loopyard.Settings.put("agent_versions", was) end)
    Loopyard.Settings.put("agent_versions", %{})
    :ok
  end

  test "versions that worked are kept newest first, and a roll back goes to the newest older one" do
    for v <- ["2.1.9", "2.1.10", "2.1.8"], do: AgentVersions.worked("codex", v)
    assert AgentVersions.info("codex").good == ["2.1.10", "2.1.9", "2.1.8"]

    # 2.2.0 did not start: back to 2.1.10, pinned, saying from what.
    assert {:rolled_back, "2.1.10"} = AgentVersions.roll_back("codex", "2.2.0")
    assert %{pin: "2.1.10", auto: true, from: "2.2.0"} = AgentVersions.info("codex")

    # And that did not start either: the version was not the problem.
    assert :unpinned = AgentVersions.roll_back("codex", "2.1.10")
    assert AgentVersions.pin("codex") == nil
  end

  test "a pin the person chose is left alone" do
    AgentVersions.worked("claude", "2.1.300")
    AgentVersions.pin("claude", "2.1.340")
    assert :none = AgentVersions.roll_back("claude", "2.1.340")
    assert AgentVersions.pin("claude") == "2.1.340"
    AgentVersions.unpin("claude")
    assert AgentVersions.pin("claude") == nil
  end

  test "nothing older that worked: nothing to go back to" do
    AgentVersions.worked("claude", "2.1.346")
    assert :none = AgentVersions.roll_back("claude", "2.1.346")
    assert :none = AgentVersions.roll_back("codex", "1.0.0")
  end

  test "an agent that will not come up on a new Claude Code goes back to the last one that worked, and says so",
       ctx do
    AgentVersions.worked("claude", "2.1.300")
    agent = agent(ctx)

    was = Application.get_env(:loopyard, :claude_cmd)
    broken = Path.expand("../support/fake_claude_broken", __DIR__)
    Application.put_env(:loopyard, :claude_cmd, broken)
    on_exit(fn -> Application.put_env(:loopyard, :claude_cmd, was) end)

    :ok = Agents.send_message(agent.id, "hello")

    # It went back, tried there (the stand-in is broken at every version),
    # and let the pin go again: the version was not what was wrong.
    eventually(
      fn -> Enum.any?(items(agent.id, :note), &(&1.text =~ "did not start either")) end,
      "the second note",
      # Two starts, each ending, and the record of each: slow on a busy machine.
      800
    )

    notes = for %{text: t} when is_binary(t) <- items(agent.id, :note), do: t
    assert Enum.any?(notes, &(&1 =~ "Went back to 2.1.300"))
    assert AgentVersions.pin("claude") == nil
  end

  test "the version an agent says it is, as it starts, is read from its record" do
    for m <- [
          %{"type" => "system", "subtype" => "init", "claude_code_version" => "2.1.329"},
          %{"type" => "system", "subtype" => "init", "agent_version" => "2.16.0"}
        ] do
      {_reader, ops} =
        Loopyard.Inference.Reader.read(%Loopyard.Inference.Reader{}, %{"k" => "out", "m" => m})

      assert Enum.any?(ops, &match?({:version, _}, &1))
    end
  end
end
