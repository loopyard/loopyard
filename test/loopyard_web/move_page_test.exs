defmodule LoopyardWeb.MovePageTest do
  # What the agent's page and the Move agents page say of a move: a line for
  # each stage, how far it is, and what is kept where once it is over.
  use Loopyard.Case, async: false

  import Loopyard.Moving
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias Loopyard.CutProxy
  alias Loopyard.Moves.Sources

  @endpoint LoopyardWeb.Endpoint

  setup ctx do
    {:ok, ctx |> moving() |> Map.put(:conn, Loopyard.TestSession.conn(build_conn()))}
  end

  test "each stage has its line, what is waited for and how far it is; then what was left, and what can be done with it",
       ctx do
    File.write!(Path.join(ctx.from, "big"), :crypto.strong_rand_bytes(20_000_000))
    agent = working(ctx)
    {:ok, page, _} = live(ctx.conn, "/agents/#{agent.id}")
    plan = plan(agent, ctx)
    CutProxy.cut_after(ctx.proxy, 6_000_000)

    assert :ok = Agents.move_machine(agent.id, plan, :drain)
    assert has_element?(page, "#move-line[data-stage=finishing]", "coming to a stopping place")
    assert has_element?(page, "#move-hurry")
    page |> element("#move-hurry") |> render_click()
    at(agent.id, :paused)
    eventually(fn -> has_element?(page, "#move-line", "Waiting for #{ctx.second.name}") end)
    assert has_element?(page, "#move-line", "everything is put back")
    assert has_element?(page, "[data-how-far]", "of 20 MB")
    assert has_element?(page, "#move-cancel")

    CutProxy.mend(ctx.proxy)
    at(agent.id, :starting, 1_600)
    eventually(fn -> has_element?(page, "#move-line[data-stage=starting]") end)
    assert has_element?(page, "#move-cancel")
    up_there(agent.id, ctx)
    eventually(fn -> has_element?(page, "[data-move=done]") end)

    eventually(fn -> has_element?(page, "[data-source=kept]", "It is removed in 24 hours.") end)
    assert has_element?(page, "[data-source] a", "Move it back")
    [entry] = Sources.for_agent(agent.id)

    # The same on the page of all of them.
    {:ok, moves, _} = live(ctx.conn, "/moves")
    assert has_element?(moves, "#moves-sources [data-source=kept]", ctx.machine.name)
    moves |> element("#source-moves-#{entry["id"]} button", "Keep it") |> render_click()
    eventually(fn -> has_element?(page, "[data-source=stays]", "It stays, as you asked.") end)
    refute has_element?(page, "[data-source] button", "Keep it")

    moves |> element("#source-moves-#{entry["id"]} button", "Remove it now") |> render_click()
    eventually(fn -> has_element?(page, "[data-source=gone]", "was removed") end)
    eventually(fn -> not File.exists?(ctx.from) end)
  end

  test "one that is put back says what happened, and that everything is where it was", ctx do
    agent = working(ctx)
    {:ok, page, _} = live(ctx.conn, "/agents/#{agent.id}")
    assert :ok = Agents.move_machine(agent.id, plan(agent, ctx), :now)
    at(agent.id, :starting)
    eventually(fn -> has_element?(page, "#move-line[data-stage=starting]") end)
    page |> element("#move-cancel") |> render_click()

    assert has_element?(
             page,
             "[data-move=failed]",
             "it is still on #{ctx.machine.name}, as it was"
           )

    refute has_element?(page, "#move-cancel")
  end
end
