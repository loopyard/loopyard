defmodule Loopyard.InferenceListedTest do
  use Loopyard.Case, async: false

  alias Loopyard.{AgentVersions, Inference.Listed}

  test "an agent moved to another provider gets a model that account is given" do
    alias Loopyard.{Accounts, Agent, Inference.Session}
    {:ok, account} = Accounts.connect("gemini", "", "AIza" <> String.duplicate("x", 35))
    on_exit(fn -> Accounts.remove(account.id) end)
    agent = %Agent{account_id: nil, model: "opus", session_id: "s"}

    # Nothing heard from it yet: the one preferred for coding.
    assert %{model: "gemini-4-neon", session_id: nil} = Session.move(agent, account.id)

    Listed.keep("gemini", account.id, "1.6.5", [
      %{value: "gemini-helium", name: "Gemini Helium"},
      %{value: "gemini-4-hydrogen", name: "Gemini 4 Hydrogen"}
    ])

    assert %{model: "gemini-helium"} = Session.move(agent, account.id)

    # Another account's list says nothing of this one.
    Listed.keep("gemini", "other", "1.6.6", [%{value: "gemini-4-neon", name: "Gemini 4 Neon"}])
    assert %{model: "gemini-helium"} = Session.move(agent, account.id)
  end

  setup do
    was = Loopyard.Settings.get("agent_versions")
    :ets.delete_all_objects(Listed)

    on_exit(fn ->
      Loopyard.Settings.put("agent_versions", was)
      :ets.delete_all_objects(Listed)
    end)

    Loopyard.Settings.put("agent_versions", %{})
    :ok
  end

  defp model(name),
    do: %{value: "opus", name: "Opus", description: name <> " · For work", resolved: nil}

  defp titles(models), do: Enum.map(models, &Loopyard.Inference.Catalog.title/1)

  test "the version every machine runs is the one listed from, this account's first" do
    assert Listed.models("claude", "a") == []
    Listed.keep("claude", "a", "2.1.99", [model("Opus 5.5")])
    Listed.keep("claude", "b", "2.1.357", [model("Opus 5.6")])
    Listed.keep("codex", "c", "9.0.0", [model("Astra")])
    # The newest heard from, compared as versions, whoever heard it.
    assert titles(Listed.models("claude", "a")) == ["Opus 5.6"]
    Listed.keep("claude", "a", "2.1.357", [model("Opus 5.6 mine")])
    assert titles(Listed.models("claude", "a")) == ["Opus 5.6 mine"]
    # Held at an older version: what that one lists.
    AgentVersions.pin("claude", "2.1.99")
    assert titles(Listed.models("claude", "b")) == ["Opus 5.5"]
    # Nothing without a version, and no empty list over a good one.
    Listed.keep("claude", "a", nil, [model("x")])
    Listed.keep("claude", "a", "2.1.99", [])
    assert titles(Listed.models("claude", "a")) == ["Opus 5.5"]
    # Codex lists what the account may use: never another account's.
    assert titles(Listed.models("codex", "c")) == ["Astra"]
    assert Listed.models("codex", "a") == []
  end

  test "an agent that is not running offers what a newer version listed, and may be set to it",
       ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> phase(agent.id) == :ready end, "the agent being ready")
    newer = [model("Opus 5.6"), %{model("Nova 1") | value: "nova"}]
    Listed.keep("claude", "someone-else", "99.0.0", newer)
    # Running: its own process's list.
    assert [%{value: "default"}, %{value: "opus"}] = Agents.view(agent.id).models

    Agents.stop(agent.id)
    eventually(fn -> phase(agent.id) == :idle end, "the agent being stopped")
    assert titles(Agents.view(agent.id).models) == ["Opus 5.6", "Nova 1"]
    Agents.set_model(agent.id, "nova")
    assert Agents.get(agent.id).model == "nova"
  end
end
