defmodule LoopyardWeb.ActionsTest do
  # What an agent's Claude asks to change, or to be allowed to do, shown to
  # the person in the message box's place over a real agent; the runner's
  # message is played in as the agent's own process would send it.
  use Loopyard.Case, async: false

  use LoopyardWeb, :verified_routes

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.Agents

  @endpoint LoopyardWeb.Endpoint

  setup do
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  # An agent with its process up, and its page open.
  defp running(conn, ctx, attrs \\ %{}) do
    agent = agent(ctx, Map.merge(%{"name" => "Bugs"}, attrs))
    {:ok, view, _html} = live(conn, ~p"/agents/#{agent.id}")
    view |> form("#composer", %{text: "hello"}) |> render_submit()
    eventually(fn -> phase(agent.id) == :ready end, "its first turn over")
    {Agents.get(agent.id), view}
  end

  defp propose(agent, ref, request),
    do: Agents.from_runner(agent.machine_id, {:propose, Agents.proc_id(agent), ref, request})

  test "a rename Claude asks for waits in the box's place until it is approved",
       %{conn: conn} = ctx do
    {agent, view} = running(conn, ctx)

    propose(agent, "r1", %{
      "kind" => "do",
      "action" => "rename",
      "value" => "Design",
      "why" => "You asked"
    })

    eventually(fn -> has_element?(view, "#proposal-r1") end, "the card")
    assert has_element?(view, "#proposal-r1", "Rename this agent")
    assert has_element?(view, "#proposal-r1 dd", "Bugs")
    assert has_element?(view, "#proposal-r1 dd", "Design")
    assert has_element?(view, "#proposal-r1", "You asked")
    # The box is out of the way; the agent says it needs the person.
    assert has_element?(view, "#composer.hidden")
    assert Agents.status(Agents.get(agent.id)).waiting

    view |> element(~s(#proposal-r1 button[phx-value-answer="yes"])) |> render_click()
    eventually(fn -> Agents.get(agent.id).name == "Design" end, "renamed")
    refute has_element?(view, "#proposal-r1")

    # What was decided is in the conversation now, and who decided it.
    eventually(fn -> has_element?(view, "[data-decision]", "Rename this agent") end, "the record")
    assert has_element?(view, "[data-decision]", "Approved by Pat")
    refute has_element?(view, "#composer.hidden")
    refute Agents.status(Agents.get(agent.id)).waiting
  end

  test "manual restart refreshes a ready harness without sending a turn", %{conn: conn} = ctx do
    {agent, _chat} = running(conn, ctx)
    {:ok, page, _} = live(conn, ~p"/agents/#{agent.id}/details?view=machine")
    assert has_element?(page, "#agent-restart[data-confirm]:not([disabled])")
    old = Agents.proc_id(agent)
    page |> element("#agent-restart") |> render_click()

    eventually(fn ->
      Agents.get(agent.id).incarnation == agent.incarnation + 1 and phase(agent.id) == :ready
    end)

    assert Agents.get(agent.id).session_id == agent.session_id
    assert {:error, _} = Agents.control(agent.id, :stop, old)
    refute render(page) =~ "Asked the agent to continue."
    eventually(fn -> has_element?(page, "#agent-stop:not([disabled])") end)
    page |> element("#agent-stop") |> render_click()
    eventually(fn -> phase(agent.id) == :idle end)
    assert :ok = Agents.send_message(agent.id, "hello again")
    eventually(fn -> phase(agent.id) == :ready end)
    assert Agents.get(agent.id).session_id == agent.session_id
  end

  test "a restart always waits for approval, then resumes the same session once",
       %{conn: conn} = ctx do
    {agent, view} = running(conn, ctx)
    :ok = Agents.set_auto_approve(agent.id, true)
    assert Loopyard.Actions.describe(agent, []) =~ "restart"

    request = %{
      "kind" => "do",
      "action" => "restart",
      "value" => "now",
      "routine" => true,
      "why" => "Pick up image support."
    }

    assert {:error, _} = Loopyard.Actions.plan(agent, %{request | "value" => "other-agent"}, [])
    assert :ok = Agents.send_message(agent.id, "slow work")
    eventually(fn -> phase(agent.id) == :working end)
    propose(agent, "restart", request)
    eventually(fn -> has_element?(view, "#proposal-restart", "Restart Bugs?") end)
    assert has_element?(view, "#proposal-restart", "Needs your approval")
    assert has_element?(view, "#proposal-restart", "Your conversation and settings stay saved")
    assert has_element?(view, "#proposal-restart", "Pick up image support.")
    view |> element(~s(#proposal-restart button[phx-value-answer="no"])) |> render_click()
    assert Agents.get(agent.id).incarnation == agent.incarnation
    assert phase(agent.id) == :working

    propose(agent, "retry", request)
    eventually(fn -> has_element?(view, "#proposal-retry") end)
    [%{generation: generation}] = Agents.summary(agent.id).proposals
    view |> element(~s(#proposal-retry button[phx-value-answer="yes"])) |> render_click()

    eventually(fn ->
      Agents.get(agent.id).incarnation == agent.incarnation + 1 and phase(agent.id) == :ready
    end)

    assert Agents.get(agent.id).session_id == agent.session_id
    assert Agents.get(agent.id).account_id == agent.account_id
    assert {:error, _} = Agents.decide(agent.id, "retry", true, nil, generation)
    eventually(fn -> has_element?(view, "#items", "Asked the agent to continue.") end)
    assert has_element?(view, "#items", "slow work")
    assert has_element?(view, "[data-decision]", "Approved by Pat")
  end

  test "a browser cannot approve a different proposal that reused a ref", %{conn: conn} = ctx do
    {agent, view} = running(conn, ctx)
    request = %{"kind" => "do", "action" => "rename", "value" => "Design"}
    propose(agent, "again", request)
    eventually(fn -> has_element?(view, "#proposal-again") end)
    [%{generation: generation}] = Agents.summary(agent.id).proposals
    view |> element(~s(#proposal-again button[phx-value-answer="no"])) |> render_click()
    propose(agent, "again", %{request | "value" => "Release"})
    eventually(fn -> has_element?(view, "#proposal-again", "Release") end)
    assert {:error, _} = Agents.decide(agent.id, "again", true, nil, generation)
    assert Agents.get(agent.id).name == "Bugs"
    assert [%{ref: "again"}] = Agents.summary(agent.id).proposals
  end

  test "declined, nothing changes", %{conn: conn} = ctx do
    {agent, view} = running(conn, ctx)
    propose(agent, "r2", %{"kind" => "do", "action" => "effort", "value" => "high"})
    eventually(fn -> has_element?(view, "#proposal-r2") end, "the card")

    view |> element(~s(#proposal-r2 button[phx-value-answer="no"])) |> render_click()
    eventually(fn -> not has_element?(view, "#proposal-r2") end, "the card gone")
    assert Agents.get(agent.id).effort == nil
    eventually(fn -> has_element?(view, "[data-decision]", "Declined by Pat") end, "the record")
  end

  test "routine changes can be made without asking; what is not routine always asks",
       %{conn: conn} = ctx do
    {agent, view} = running(conn, ctx)
    :ok = Agents.set_auto_approve(agent.id, true)

    propose(agent, "r3", %{"kind" => "do", "action" => "group", "value" => "Design work"})
    eventually(fn -> Agents.get(agent.id).group == "Design work" end, "grouped at once")
    refute has_element?(view, "[data-proposal]")

    eventually(
      fn -> has_element?(view, "[data-decision]", "Made without asking") end,
      "the record"
    )

    propose(agent, "r4", %{"kind" => "confirm", "what" => "Deploy to production"})
    eventually(fn -> has_element?(view, "#proposal-r4") end, "the deploy still asks")
    assert has_element?(view, "#proposal-r4", "Needs your approval")
    assert has_element?(view, "#proposal-r4", "Deploy to production")

    # The same proposal said again (after the runner reconnects) is one card.
    propose(agent, "r4", %{"kind" => "confirm", "what" => "Deploy to production"})
    Process.sleep(50)
    assert view |> render() |> String.split(~s(id="proposal-r4")) |> length() == 2

    # Stopping the agent ends what was waiting.
    :ok = Agents.interrupt(agent.id)
    eventually(fn -> not has_element?(view, "#proposal-r4") end, "the card gone on Stop")
  end

  test "the settings column turns routine approval on and off", %{conn: conn} = ctx do
    {agent, view} = running(conn, ctx)
    render_change(view, "auto_approve", %{"auto" => "true"})
    eventually(fn -> Agents.get(agent.id).auto_approve end, "on")
    render_change(view, "auto_approve", %{"auto" => "false"})
    eventually(fn -> not Agents.get(agent.id).auto_approve end, "off")

    render_change(view, "never_ask", %{"never" => "true"})
    eventually(fn -> Agents.get(agent.id).never_ask end, "never asks")
    eventually(fn -> render(view) =~ "Never ask" end, "said in its settings")
    render_change(view, "never_ask", %{"never" => "false"})
    eventually(fn -> not Agents.get(agent.id).never_ask end, "asks again")

    # From the card itself: this one allowed, and no more asked.
    :ok = Agents.send_message(agent.id, "run mix test && rm -rf x")
    eventually(fn -> has_element?(view, "button", "Allow, never ask again") end, "a card")
    refute render(view) =~ "Ran 1 command"
    view |> element("#items button", "Allow, never ask again") |> render_click()
    eventually(fn -> Agents.get(agent.id).never_ask end, "never asks")
    eventually(fn -> not has_element?(view, "#items button", "Deny") end, "the card closed")
  end

  test "what Claude asks for is checked before it is shown" do
    agent = %Loopyard.Agent{name: "Bugs", effort: nil, model: nil, account_id: nil}
    models = [%{value: "opus", name: "Opus"}]

    assert {:error, "A name cannot be empty."} =
             Loopyard.Actions.plan(
               agent,
               %{"kind" => "do", "action" => "rename", "value" => " "},
               models
             )

    assert {:error, _} =
             Loopyard.Actions.plan(
               agent,
               %{"kind" => "do", "action" => "model", "value" => "gpt"},
               models
             )

    assert {:error, _} =
             Loopyard.Actions.plan(
               agent,
               %{"kind" => "do", "action" => "nope", "value" => "x"},
               models
             )

    assert {:ok, %{rows: [{"Model", "Default", "Opus"}], change: {:model, "opus"}, routine: true}} =
             Loopyard.Actions.plan(
               agent,
               %{"kind" => "do", "action" => "model", "value" => "opus"},
               models
             )

    assert {:ok, %{routine: false, change: nil}} =
             Loopyard.Actions.plan(agent, %{"kind" => "confirm", "what" => "Push main"}, models)

    assert Loopyard.Actions.describe(agent, models) =~ "rename"
  end
end
