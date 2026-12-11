defmodule LoopyardWeb.GuideTest do
  use ExUnit.Case, async: false
  import Plug.Test

  alias Loopyard.Links

  defp call(path, ua \\ "Mozilla/5.0 (iPhone; CPU iPhone OS 19_0) Safari/604.1") do
    conn(:get, path)
    |> Map.put(:host, "10.0.1.77")
    |> Plug.Conn.put_req_header("user-agent", ua)
    |> LoopyardWeb.Guide.call(LoopyardWeb.Guide.init([]))
  end

  test "an asking code shows the warnings and goes on to the server, and says it was opened" do
    code = Links.mint("ask", %{person_id: "someone"}, 60_000)
    Loopyard.subscribe(LoopyardWeb.JoinController.topic(code))

    conn = call("/add/#{code}")
    assert conn.status == 200
    assert conn.resp_body =~ "Next, your browser warns you"
    assert conn.resp_body =~ "Show Details" and conn.resp_body =~ "Visit Website"
    port = Application.get_env(:loopyard, :port)
    assert conn.resp_body =~ ~s(href="https://10.0.1.77:#{port}/join/#{code}")
    # Nothing of the app comes over plain http: no session, no cookie, no script.
    assert Plug.Conn.get_resp_header(conn, "set-cookie") == []
    refute conn.resp_body =~ "<script"
    assert_receive {:link, :guided, "Safari on iPhone"}
  end

  test "a link that signs someone in is never shown over plain http" do
    for kind <- ["device", "person", "owner"] do
      code = Links.mint(kind, %{person_id: "someone"}, 60_000)
      conn = call("/add/#{code}")
      assert conn.status == 410
      refute conn.resp_body =~ code
      Links.cancel(code)
    end
  end

  test "it serves nothing else" do
    for path <- ["/", "/welcome", "/people", "/join/abc", "/live"] do
      assert call(path).status == 404
    end
  end
end
