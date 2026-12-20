defmodule LoopyardWeb.BrowserStartTest do
  # Where a browser starts: on a phone the agents are the first page, the way
  # the app's sidebar is; Home is one step in from their top, and an agent's
  # way back is to them. The app keeps Home as its start.
  use Loopyard.Case, async: false

  use LoopyardWeb, :verified_routes

  import Plug.Conn, only: [put_req_header: 3]
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint LoopyardWeb.Endpoint

  setup do
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  defp app(conn), do: put_req_header(conn, "user-agent", "Mozilla/5.0 (iPhone) LoopyardShell/40")

  test "a browser starts on the agents, and their top leads to Home", %{conn: conn} = ctx do
    agent = agent(ctx, %{"name" => "billing"})
    {:ok, _view, html} = live(conn, "/")

    # The column is the page on a phone (shown below a tablet's width), and
    # the overview beside it stands down there.
    assert html =~ ~s(data-list-first)
    assert html =~ ~s(href="/agents/#{agent.id}")
    assert html =~ ~r/href="\/home"[^>]*id="rail-home"/

    # Home on its own, with the way back to the agents across a phone's top.
    {:ok, _view, html} = live(conn, "/home")
    refute html =~ ~s(data-list-first)
    assert html =~ "Remote access"
    assert html =~ ~s(href="/settings")
    assert html =~ ~r/href="\/"[^>]*>.*Agents/s
  end

  test "an agent's way back in a browser is to the agents it was picked from",
       %{conn: conn} = ctx do
    agent = agent(ctx)
    {:ok, _view, html} = live(conn, ~p"/agents/#{agent.id}")
    assert html =~ ~r/href="\/"[^>]*data-shell-item="back"/
  end

  test "the app keeps Home as its start, with its own switcher", %{conn: conn} = ctx do
    agent = agent(ctx)
    {:ok, _view, html} = live(app(conn), "/")
    refute html =~ ~s(data-list-first)
    assert html =~ ~r/href="\/"[^>]*id="rail-home"/

    {:ok, _view, html} = live(app(conn), ~p"/agents/#{agent.id}")
    assert html =~ ~r/href="\/agents"[^>]*data-shell-item="back"/
  end

  test "the empty sidebar has a single setup action and no sorting controls", %{conn: conn} do
    {:ok, view, _} = live(conn, "/")
    rail = find_live_child(view, "rail")
    assert has_element?(rail, "#rail-empty", "No agents yet")
    assert has_element?(rail, ~s|#rail-empty a[href="/agents/new"]|, "Start a new agent")
    refute has_element?(rail, "#rail-new-agent, #new-agent")
    refute has_element?(rail, "#rail-sort")
    assert has_element?(rail, "#rail-app")
  end

  test "with no account the list asks for one before an agent" do
    html =
      rendered_to_string(LoopyardWeb.UI.Rail.rail_empty(%{need: :account, __changed__: nil}))

    assert html =~ "Add an account"
    assert html =~ ~s(href="/accounts/new")
    refute html =~ "Start a new agent"

    html = rendered_to_string(LoopyardWeb.UI.Rail.rail_empty(%{need: :agent, __changed__: nil}))
    assert html =~ ~s(href="/agents/new")
  end
end
