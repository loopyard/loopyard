defmodule LoopyardWeb.SheetsTest do
  # The native app's + and model sheets: pages of their own, whose choices
  # reach the chat under them.
  use Loopyard.Case, async: false

  use LoopyardWeb, :verified_routes

  import Plug.Conn, only: [put_req_header: 3]
  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint LoopyardWeb.Endpoint

  setup do
    {:ok, conn: Plug.Test.init_test_session(build_conn(), %{"name" => "Pat"})}
  end

  defp app(conn), do: put_req_header(conn, "user-agent", "Mozilla/5.0 (iPhone) LoopyardShell/40")

  test "in the app, + and the model open sheets; in a browser, menus over the box",
       %{conn: conn} = ctx do
    agent = agent(ctx)
    {:ok, _view, html} = live(app(conn), ~p"/agents/#{agent.id}")
    assert html =~ ~s(href="/agents/#{agent.id}/attach" data-shell="sheet")
    assert html =~ ~s(href="/agents/#{agent.id}/model" data-shell="sheet")

    {:ok, _view, html} = live(conn, ~p"/agents/#{agent.id}")
    refute html =~ ~s(data-shell="sheet" class)
    assert html =~ ~s(id="attach-menu")
  end

  test "a file chosen in the Attach sheet waits in the chat's box and goes with the next message",
       %{conn: conn} = ctx do
    agent = agent(ctx)
    {:ok, chat, _html} = live(conn, ~p"/agents/#{agent.id}")
    {:ok, sheet, html} = live(conn, ~p"/agents/#{agent.id}/attach")
    assert html =~ ~s(<meta name="shell:sheet" content="fit")

    file =
      file_input(sheet, "#attach-form", :files, [
        %{name: "notes.md", content: "hello from the sheet", type: "text/markdown"}
      ])

    render_upload(file, "notes.md")
    assert_push_event(sheet, "dismiss", %{})

    eventually(fn -> render(chat) =~ "notes.md" end, "the file in the chat's box")

    chat |> form("#composer", %{text: "read this"}) |> render_submit()

    eventually(
      fn ->
        Enum.any?(Agents.view(agent.id).items, fn item ->
          item.kind == :user and Enum.any?(item[:files] || [], &(&1.name == "notes.md"))
        end)
      end,
      "the message carrying the file"
    )

    assert Loopyard.Attached.list(agent.id, "Pat") == []
  end

  test "the Model sheet ticks the model in force and changes it at once", %{conn: conn} = ctx do
    agent = agent(ctx)
    {:ok, sheet, html} = live(conn, ~p"/agents/#{agent.id}/model")
    assert html =~ ~s(<meta name="shell:sheet" content="fit")
    assert html =~ "Effort"

    sheet |> element(~s(button[phx-value-effort], button), "Extra high") |> render_click()
    eventually(fn -> Agents.get(agent.id).effort == "xhigh" end, "the effort set")
    assert render(sheet) =~ ~r/aria-checked="true"[^>]*>\s*<span[^>]*>\s*Extra high/
  end
end
