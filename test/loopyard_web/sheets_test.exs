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
    {:ok, conn: Loopyard.TestSession.conn(build_conn())}
  end

  defp app(conn), do: put_req_header(conn, "user-agent", "Mozilla/5.0 (iPhone) LoopyardShell/40")

  test "the resource item has one native destination regardless of attachment sheet preference",
       %{conn: conn} = ctx do
    agent = agent(ctx)

    item =
      ~s|header [data-shell-item="resources"][data-shell="sheet"][data-shell-href="/agents/#{agent.id}/details?view=inference"][popovertarget="using-menu"]|

    {:ok, view, html} = live(app(conn), ~p"/agents/#{agent.id}")
    refute html =~ ~s(href="/agents/#{agent.id}/attach" data-shell="sheet")
    assert has_element?(view, item)
    assert html =~ ~s(id="attach")

    Loopyard.Settings.put("native_sheets", true)
    on_exit(fn -> Loopyard.Settings.put("native_sheets", false) end)
    {:ok, view, html} = live(app(conn), ~p"/agents/#{agent.id}")
    assert html =~ ~s(href="/agents/#{agent.id}/attach" data-shell="sheet")
    assert has_element?(view, item)
    assert has_element?(view, ~s(a[href="/agents/#{agent.id}/attach"][data-shell="sheet"]))

    # By element, not by text: the order of attributes that pass through a
    # component's `rest` (the rail's New agent: `data-shell="sheet"`) follows
    # map key order, which differs from run to run.
    {:ok, view, html} = live(conn, ~p"/agents/#{agent.id}")
    refute has_element?(view, ~s(a[href="/agents/#{agent.id}/attach"][data-shell="sheet"]))
    assert has_element?(view, item)
    assert html =~ ~s(id="attach")
  end

  test "native draft previews stay private and work until removal or send", %{conn: conn} = ctx do
    a = agent(ctx)
    {:ok, chat, _} = live(app(conn), ~p"/agents/#{a.id}")
    pdf = %{name: "Notes.pdf", content: "%PDF-1.4", type: "application/pdf"}

    for action <- [:drop, :send] do
      chat |> file_input("#composer", :files, [pdf]) |> render_upload(pdf.name)

      [path] =
        render(chat)
        |> LazyHTML.from_fragment()
        |> LazyHTML.query("[data-upload-entry] a[data-preview-ref]")
        |> LazyHTML.attribute("href")

      assert get(conn, path).resp_body == pdf.content
      assert get(Loopyard.TestSession.conn(build_conn(), "Another"), path).status == 404

      case action do
        :drop ->
          chat |> element("[data-upload-entry] button[data-drop-name]") |> render_click()

        :send ->
          chat |> form("#composer", %{text: "read this"}) |> render_submit()
          assert_push_event(chat, "sent", %{files: ["Notes.pdf"]})
      end

      assert get(conn, path).status == 404
    end
  end

  test "an image from the phone sheet has a private thumbnail inside the composer",
       %{conn: conn} = ctx do
    a = agent(ctx)
    {:ok, chat, _} = live(app(conn), ~p"/agents/#{a.id}")
    {:ok, sheet, _} = live(conn, ~p"/agents/#{a.id}/attach")
    image = %{name: "Sketch.png", content: <<137, 80, 78, 71, 13, 10, 26, 10>>, type: "image/png"}
    sheet |> file_input("#attach-form", :files, [image]) |> render_upload(image.name)
    {person, _, _} = Loopyard.TestSession.device()
    [%{ref: ref}] = Loopyard.Attached.list(a.id, person.id)
    path = ~p"/agents/#{a.id}/attached/#{ref}"

    eventually(fn ->
      has_element?(
        chat,
        ~s|#composer [data-dropbox] a[href="#{path}"] img[src="#{path}"][alt="Sketch.png"]|
      )
    end)

    assert get(conn, path).resp_body == image.content
    assert get(Loopyard.TestSession.conn(build_conn(), "Another"), path).status == 404
    chat |> element("#composer-files button[data-drop-name]") |> render_click()
    assert get(conn, path).status == 404
  end

  test "a sheet preview belongs to its sender and ends when removed", %{conn: conn} = ctx do
    a = agent(ctx)
    {person, _, _} = Loopyard.TestSession.device()
    {:ok, sheet, _} = live(conn, ~p"/agents/#{a.id}/attach")
    pdf = %{name: "Notes.pdf", content: "%PDF-1.4", type: "application/pdf"}
    sheet |> file_input("#attach-form", :files, [pdf]) |> render_upload(pdf.name)
    [%{ref: ref}] = Loopyard.Attached.list(a.id, person.id)
    path = ~p"/agents/#{a.id}/attached/#{ref}"
    {:ok, chat, _} = live(app(conn), ~p"/agents/#{a.id}")
    assert has_element?(chat, ~s|a[href="#{path}"]:not([target]):not([download])|)
    assert get(conn, path).resp_body == pdf.content
    assert get(Loopyard.TestSession.conn(build_conn(), "Another"), path).status == 404
    Loopyard.Attached.drop(a.id, person.id, ref)
    assert get(conn, path).status == 404
  end

  test "a file chosen in the Attach sheet waits in the chat's box and goes with the next message",
       %{conn: conn} = ctx do
    agent = agent(ctx)
    {:ok, chat, _html} = live(conn, ~p"/agents/#{agent.id}")
    {:ok, sheet, html} = live(conn, ~p"/agents/#{agent.id}/attach")
    refute html =~ "shell:sheet"

    file =
      file_input(sheet, "#attach-form", :files, [
        %{name: "notes.md", content: "hello from the sheet", type: "text/markdown"}
      ])

    render_upload(file, "notes.md")
    back = "/agents/#{agent.id}"
    assert_push_event(sheet, "shell-close", %{to: ^back})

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

    pat = Enum.find(Loopyard.People.list(), &(&1.name == "Pat"))
    assert Loopyard.Attached.list(agent.id, pat.id) == []
  end

  test "the Model sheet ticks the model in force and changes it at once", %{conn: conn} = ctx do
    agent = agent(ctx)
    {:ok, sheet, html} = live(conn, ~p"/agents/#{agent.id}/model")
    assert has_element?(sheet, ~s|#model-sheet[data-shell-present="popover"]|)
    assert has_element?(sheet, "#model-sheet-machine summary", "Machine")
    sheet |> element("#model-sheet-machine summary") |> render_click()
    assert has_element?(sheet, "#model-sheet-usage", agent.folder)
    refute html =~ "shell:sheet"
    assert html =~ "Effort"

    sheet |> element(~s(button[phx-value-effort], button), "Extra high") |> render_click()
    eventually(fn -> Agents.get(agent.id).effort == "xhigh" end, "the effort set")
    assert render(sheet) =~ ~r/aria-checked="true"[^>]*>(?:(?!<\/button>).)*Extra high/s
  end

  test "a phone's details are the wide window's column, a sheet for each view, named for it",
       %{conn: conn} = ctx do
    agent = agent(ctx)
    {:ok, sheet, _html} = live(app(conn), ~p"/agents/#{agent.id}/details")
    assert has_element?(sheet, ~s|#details-sheet[data-shell-present="sheet"]|)
    # The conversation is not drawn again under it.
    refute has_element?(sheet, "#composer")

    assert has_element?(sheet, "#inference-side-account", ctx.a.name)
    refute has_element?(sheet, "#machine-head")

    # Each view has a button of its own in the bar: no switch in the sheet.
    assert has_element?(sheet, ~s|[data-shell-title="Inference"]|)
    refute has_element?(sheet, "#details-sheet [phx-value-view]")

    {:ok, sheet, _html} = live(app(conn), ~p"/agents/#{agent.id}/details?view=machine")
    assert has_element?(sheet, ~s|[data-shell-title="Machine"]|)
    refute has_element?(sheet, "#details-sheet [phx-value-view]")
    assert has_element?(sheet, "#machine-head")
    assert has_element?(sheet, "#agent-view-machine")
    # What a thumb presses is a finger tall there.
    assert has_element?(sheet, "#agent-view-machine [class~='coarse:min-h-11']")
    refute has_element?(sheet, "#inference-side-account")
  end
end
