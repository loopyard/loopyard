defmodule LoopyardWeb.TroubleTest do
  # An agent an error stopped is red wherever it is listed, and its page has
  # the way on: never an error with nothing to press.
  use Loopyard.Case, async: false
  use LoopyardWeb, :verified_routes

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest
  import LoopyardWeb.UI.Look, only: [status_words: 1]

  alias Loopyard.Inference.Reader

  @endpoint LoopyardWeb.Endpoint

  setup do
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  defp words(id), do: status_words(Agents.view(id).status)

  test "a turn that failed: red, Try again, and it goes on", %{conn: conn} = ctx do
    agent = agent(ctx)
    {:ok, page, _} = live(conn, ~p"/agents/#{agent.id}")
    :ok = Agents.send_message(agent.id, "fails now")
    eventually(fn -> words(agent.id) == {"Stopped on an error", :bad} end, "the badge", 800)
    eventually(fn -> has_element?(page, "#trouble", "Stopped on an error") end)

    page |> element("#try-again") |> render_click()
    eventually(fn -> words(agent.id) == {"Ready", :good} end, "it going on", 800)
    eventually(fn -> not has_element?(page, "#trouble") end)
    # Nothing is wrong any more, so a late press asks nothing.
    asked = length(Agents.Log.read(agent.id))
    :ok = Agents.try_again(agent.id)
    assert length(Agents.Log.read(agent.id)) == asked
  end

  test "a new message does as well", ctx do
    agent = agent(ctx)
    :ok = Agents.send_message(agent.id, "fails now")
    eventually(fn -> words(agent.id) == {"Stopped on an error", :bad} end, "the badge", 800)
    :ok = Agents.send_message(agent.id, "hello")
    eventually(fn -> words(agent.id) == {"Ready", :good} end, "it going on", 800)
  end

  test "one whose machine is away leads to the machine", %{conn: conn} = ctx do
    agent = agent(ctx)
    {:ok, page, _} = live(conn, ~p"/agents/#{agent.id}")
    refute has_element?(page, "#see-machine")
    Agents.machine_detached(ctx.machine.id)
    to = "/machines/#{ctx.machine.id}"
    eventually(fn -> has_element?(page, ~s|#see-machine[href="#{to}"]|) end, "the way on", 1500)
    assert has_element?(page, "#trouble", "Machine offline")
  end

  # --- what counts ---

  defp trouble(entries) do
    entries
    |> Enum.with_index(1)
    |> Enum.reduce(%Reader{}, fn {e, n}, r ->
      elem(Reader.read(r, Map.merge(%{"n" => n, "t" => n}, e)), 0)
    end)
    |> Map.fetch!(:trouble)
  end

  defp note(e, fields), do: Map.merge(%{"k" => "note", "e" => e}, fields)
  defp out(m), do: %{"k" => "out", "m" => m}

  test "what stops an agent, and what does not" do
    crashed = note("exited", %{"why" => "unexpected", "status" => 1})
    assert trouble([crashed]) == "Stopped on an error"
    assert trouble([Map.put(crashed, "then", "enough")]) == "Stopped on an error"
    assert trouble([note("start_failed", %{"reason" => "no folder"})]) == "Couldn't start"

    assert trouble([note("harness", %{"text" => "x", "stops" => "Couldn't start"})]) ==
             "Couldn't start"

    assert trouble([note("error", %{"text" => "x", "sign_in" => true})]) == "Can't sign in"
    # Seen to by itself, stopped by a person, or killed while it had nothing to do.
    assert trouble([Map.put(crashed, "then", "again")]) == nil
    assert trouble([note("exited", %{"why" => "stop", "status" => 0})]) == nil
    assert trouble([note("exited", %{"why" => "unexpected", "status" => 137})]) == nil
    assert trouble([note("start_failed", %{"reason" => "x", "wait" => true})]) == nil
    # A line in the conversation, and it works on.
    assert trouble([note("error", %{"text" => "The agent declined the effort change."})]) == nil

    limit = %{"type" => "result", "is_error" => true, "api_error_type" => "rate_limit_error"}
    assert trouble([out(limit)]) == nil
  end

  test "it is over with the next thing that happens" do
    crashed = note("exited", %{"why" => "unexpected", "status" => 1})
    assert trouble([crashed, note("starting", %{"i" => 2})]) == nil
    assert trouble([crashed, note("moved", %{"from" => "a", "to" => "b"})]) == nil
    # A message only waiting has not helped yet.
    waits = %{
      "k" => "in",
      "d" => false,
      "m" => %{"type" => "user", "message" => %{"role" => "user", "content" => "hello"}}
    }

    assert trouble([crashed, waits]) == "Stopped on an error"
    assert trouble([crashed, %{waits | "d" => true}]) == nil
  end
end
