defmodule LoopyardWeb.AgentSettingsPagesTest do
  # The approval card's Always allow and the list of rules on Machines, over
  # a real agent with the stand-in Claude behind it.
  use Loopyard.Case, async: false
  use LoopyardWeb, :verified_routes

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.AgentSettings

  @endpoint LoopyardWeb.Endpoint

  setup do
    was = Loopyard.Settings.get("agent_settings")
    on_exit(fn -> Loopyard.Settings.put("agent_settings", was) end)
    Loopyard.Settings.put("agent_settings", %{})
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  defp say(view, text), do: view |> form("#composer", %{text: text}) |> render_submit()

  defp shows(view, what),
    do: eventually(fn -> render(view) =~ what end, "the page showing #{inspect(what)}")

  test "the card says the rule Always allow keeps, and keeps it", %{conn: conn} = ctx do
    agent = agent(ctx)
    {:ok, view, _} = live(conn, ~p"/agents/#{agent.id}")
    say(view, "run mix test test/a_test.exs")
    shows(view, "Always allow")

    [rid] = for %{kind: :permission, request_id: rid} <- Agents.view(agent.id).items, do: rid
    card = ~s(#items [data-keep])
    assert has_element?(view, card, "never ask for")
    assert has_element?(view, card <> " .literal", "mix test …")

    # Three buttons in one row: Allow filled, the other two plain.
    assert has_element?(view, ~s(#items button[phx-value-answer=allow][phx-value-id="#{rid}"]))
    assert has_element?(view, ~s(#items button[phx-click=always_allow][phx-value-id="#{rid}"]))
    assert has_element?(view, ~s(#items button[phx-value-answer=deny][phx-value-id="#{rid}"]))

    view
    |> element(~s(#items button[phx-click=always_allow][phx-value-id="#{rid}"]))
    |> render_click()

    shows(view, "Allowed.")
    refute has_element?(view, "#items [data-keep]")

    assert %{"tool" => "Bash", "command" => "mix test"} in AgentSettings.get("claude")[
             "never_ask"
           ]
  end

  test "no Always allow for a deletion", %{conn: conn} = ctx do
    agent = agent(ctx)
    {:ok, view, _} = live(conn, ~p"/agents/#{agent.id}")
    say(view, "permit this")
    shows(view, "Remove x")
    refute has_element?(view, "#items button[phx-click=always_allow]")
    refute has_element?(view, "#items [data-keep]")
  end

  test "Permissions lists each kind's rules, and a rule can be removed and reading put back", %{
    conn: conn
  } do
    :ok = AgentSettings.add("claude", "never_ask", %{"tool" => "Bash", "command" => "mix test"})
    :ok = AgentSettings.add("codex", "refuse", %{"tool" => "Bash", "command" => "git push"})

    # Reached from the agents and from Settings; not from the machines.
    {:ok, fleet, _} = live(conn, ~p"/activity")
    assert has_element?(fleet, ~s(#fleet-permissions[href="/permissions"]), "rules")
    {:ok, settings, _} = live(conn, ~p"/settings")
    assert has_element?(settings, ~s(#settings-permissions[href="/permissions"]))
    {:ok, machines, _} = live(conn, ~p"/machines")
    refute has_element?(machines, "#agent-rules-claude")

    {:ok, view, _} = live(conn, ~p"/permissions")
    assert has_element?(view, "#agent-rules-claude h2", "Claude Code")
    assert has_element?(view, "#agent-rules-codex h2", "Codex")
    assert has_element?(view, "#agent-rules-codex", "Refused")
    assert has_element?(view, "#agent-rules-claude", "Reading and measuring")
    assert has_element?(view, "#agent-rules-claude .literal", "mix test …")

    view
    |> element(
      ~s(#agent-rules-claude button[phx-click=remove_rule][phx-value-list=never_ask][phx-value-rule*="mix test"])
    )
    |> render_click()

    refute has_element?(view, "#agent-rules-claude", "mix test")
    assert AgentSettings.get("claude")["never_ask"] == [AgentSettings.reading()]

    view
    |> element(~s(#agent-rules-claude button[phx-click=remove_rule][phx-value-rule*="reading"]))
    |> render_click()

    assert has_element?(view, "#agent-rules-claude", "Every command asks first.")
    view |> element(~s(button[phx-click=add_reading][phx-value-kind=claude])) |> render_click()
    assert has_element?(view, "#agent-rules-claude", "Reading and measuring")
  end

  test "a rule sent that is not one is refused", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/permissions")

    render_click(view, "remove_rule", %{
      "kind" => "claude",
      "list" => "never_ask",
      "rule" => ~s({"reading":true})
    })

    render_click(view, "remove_rule", %{"kind" => "claude", "list" => "nope", "rule" => "{}"})
    render_click(view, "remove_rule", %{"kind" => "claude", "list" => "refuse", "rule" => "x"})
    assert AgentSettings.get("claude")["never_ask"] == []
  end
end
