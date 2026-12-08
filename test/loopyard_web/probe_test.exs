defmodule LoopyardWeb.ProbeTest do
  use Loopyard.Case, async: false
  import Phoenix.ConnTest
  import Plug.Conn
  @endpoint LoopyardWeb.Endpoint

  setup do
    {:ok, conn: Plug.Test.init_test_session(build_conn(), %{"name" => "Pat"})}
  end

  defp report(url, nodes) do
    %{"v" => 1, "url" => url, "dom" => %{"nodes" => nodes}, "hotspots" => []}
  end

  test "the app's probe reports are kept without a forgery token, newest per page", %{conn: conn} do
    conn = put_req_header(conn, "content-type", "application/json")
    assert post(conn, "/probe", Jason.encode!(report("http://x/agents/a?x=1", 100))).status == 204
    assert post(conn, "/probe", Jason.encode!(report("http://x/agents/a", 900))).status == 204
    assert post(conn, "/probe", Jason.encode!(report("http://x/fleet", 50))).status == 204
    assert post(conn, "/probe", Jason.encode!(%{"v" => 2})).status == 422

    latest = json_response(get(conn, "/probe"), 200)
    assert Enum.map(latest, &get_in(&1, ["dom", "nodes"])) == [50, 900]
    assert hd(latest)["by"] == "Pat"
  end

  test "a page tells the app where to send them only while developing", %{conn: conn} do
    was = Application.get_env(:loopyard, :probe)
    on_exit(fn -> Application.put_env(:loopyard, :probe, was) end)

    Application.put_env(:loopyard, :probe, true)

    assert html_response(get(conn, "/settings"), 200) =~
             ~s(<meta name="shell:probe" content="/probe">)

    # A packaged server (prod config) says nothing unless settings.json asks.
    Application.put_env(:loopyard, :probe, false)
    refute html_response(get(conn, "/settings"), 200) =~ "shell:probe"
  end

  test "someone the door has not let in sends nothing" do
    assert redirected_to(post(build_conn(), "/probe", %{"v" => 1})) == "/hello"
  end
end
