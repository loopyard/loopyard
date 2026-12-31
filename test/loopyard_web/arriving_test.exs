defmodule LoopyardWeb.ArrivingTest do
  @moduledoc "A file's way up, a piece at a time (`LoopyardWeb.ArrivingController`)."
  use Loopyard.Case, async: false
  import Phoenix.ConnTest
  import Plug.Conn, only: [put_req_header: 3]

  alias Loopyard.Arriving

  @endpoint LoopyardWeb.Endpoint

  setup do
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  test "goes on from what is here, and a different file starts again", ctx do
    %{id: id} = agent(ctx, %{"name" => "Files"})
    key = Arriving.key("a.mov", 6, 1)
    ask = fn print -> ctx.conn |> put_req_header("x-file-print", print) end
    url = "/agents/#{id}/arriving/#{key}"

    put = fn print, at, bytes ->
      ask.(print)
      |> put_req_header("content-type", "application/octet-stream")
      |> put(url <> "?at=#{at}", bytes)
    end

    assert json_response(get(ask.("p1"), url), 200) == %{"have" => 0}
    assert json_response(put.("p1", 0, "abc"), 200) == %{"have" => 3}
    # Sent again after its answer was lost: not written twice.
    assert json_response(put.("p1", 0, "abc"), 409) == %{"have" => 3}
    assert json_response(put.("p1", 3, "def"), 200) == %{"have" => 6}
    [path] = Path.wildcard(Loopyard.path(["agents", id, "arriving", "*", key]))
    assert File.read!(path) == "abcdef"

    assert json_response(get(ask.("p2"), url), 200) == %{"have" => 0}
    refute File.exists?(path)

    assert response(get(ctx.conn, url), 404)
    assert response(get(ask.("p1"), "/agents/#{id}/arriving/..%2Fsecrets"), 404)
    assert response(get(ask.("p1"), "/agents/nobody/arriving/#{key}"), 404)
  end

  test "two files that look alike get a name each" do
    first = Arriving.key("image.png", 5, 1)
    second = Arriving.key("image.png", 5, 1, [first])
    assert first == Arriving.key("image.png", 5, 1)
    assert first != second
    assert Arriving.key?(first) and Arriving.key?(second)
  end

  test "what nobody came back for goes after two days" do
    path = Arriving.path("sweeping", "p", Arriving.key("a", 1, 1))
    Arriving.have("sweeping", "p", Path.basename(path), "x")
    File.write!(path, "a")
    Arriving.sweep("sweeping", "p")
    assert File.exists?(path)
    File.touch!(path, System.os_time(:second) - 3 * 86_400)
    Arriving.sweep("sweeping", "p")
    refute File.exists?(path)
  end
end
