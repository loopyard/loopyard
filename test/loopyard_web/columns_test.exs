defmodule LoopyardWeb.ColumnsTest do
  # The columns beside a page are as wide as this browser last dragged them:
  # the widths come back in cookies, and the server writes them on the page
  # before anything is drawn. The app's split sizes its own panes.
  use Loopyard.Case, async: false

  import Plug.Conn, only: [put_req_header: 3, put_req_cookie: 3]
  import Phoenix.ConnTest

  @endpoint LoopyardWeb.Endpoint

  setup do
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  test "a page opens at the widths this browser left its columns", %{conn: conn} do
    html =
      conn
      |> put_req_cookie("ly-rail-w", "320")
      |> put_req_cookie("ly-side-w", "400")
      |> get("/home")
      |> html_response(200)

    assert html =~ ~s(style="--rail-w: 320px; --side-w: 400px;")
    assert html =~ ~s(data-resize="rail")
  end

  test "a width out of bounds, or not a width, is the column's own", %{conn: conn} do
    html =
      conn
      |> put_req_cookie("ly-rail-w", "9000")
      |> put_req_cookie("ly-side-w", "wide")
      |> get("/home")
      |> html_response(200)

    refute html =~ "--rail-w:"
    refute html =~ "--side-w:"
  end

  test "the app is marked, so its columns hide the edge (app.css)", %{conn: conn} do
    html =
      conn
      |> put_req_header("user-agent", "Mozilla/5.0 (iPhone) LoopyardShell/40")
      |> get("/home")
      |> html_response(200)

    assert html =~ ~s(class="app")
  end
end
