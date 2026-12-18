defmodule LoopyardWeb.SendWhileUploadingTest do
  # Send pressed while a file is still on its way up (a busy machine, a slow
  # link): the page fell over, and every file went with it. Now the message
  # waits for the file and goes with it.
  use Loopyard.Case, async: false

  use LoopyardWeb, :verified_routes

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  @endpoint LoopyardWeb.Endpoint

  test "a message sent while its file is half up goes once the file is up", ctx do
    conn = Loopyard.TestSession.conn(build_conn())
    agent = agent(ctx)
    {:ok, chat, _html} = live(conn, ~p"/agents/#{agent.id}")

    file =
      file_input(chat, "#composer", :files, [
        %{name: "notes.md", content: String.duplicate("x", 200_000), type: "text/markdown"}
      ])

    render_upload(file, "notes.md", 50)
    chat |> form("#composer", %{text: "read this"}) |> render_submit()
    refute_push_event(chat, "sent", %{})
    assert Process.alive?(chat.pid)

    render_upload(file, "notes.md", 50)
    # The page is told which files went by their upload's ref, not only
    # their name: a pasted picture has none.
    assert_push_event(chat, "sent", %{files: ["notes.md"], refs: [ref]})
    assert is_binary(ref) and ref != ""

    eventually(
      fn ->
        Enum.any?(Agents.view(agent.id).items, fn item ->
          item.kind == :user and item[:text] =~ "read this" and
            Enum.any?(item[:files] || [], &(&1.name == "notes.md"))
        end)
      end,
      "the message, with its words and its file"
    )
  end

  # On a slow link the server's word on a ✕ came seconds after the press,
  # behind the piece of the file already on its way: the file leaves the box
  # at the press, and the server lets it go.
  test "a file half up is taken off the message at the press of its ✕", ctx do
    conn = Loopyard.TestSession.conn(build_conn())
    agent = agent(ctx)
    {:ok, chat, _html} = live(conn, ~p"/agents/#{agent.id}")

    file =
      file_input(chat, "#composer", :files, [
        %{name: "big.png", content: String.duplicate("x", 200_000), type: "image/png"}
      ])

    render_upload(file, "big.png", 30)
    assert has_element?(chat, "[data-upload-entry]")

    [ref] =
      render(chat)
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("[data-upload-entry] img[id^=phx-preview]")
      |> LazyHTML.attribute("data-phx-entry-ref")

    assert has_element?(chat, ~s(button[data-preview-ref="#{ref}"][popovertarget="see-#{ref}"]))

    x = chat |> element(~s|[data-upload-entry] button[data-drop-name="big.png"]|)
    # Hidden by the page itself, before the server answers.
    assert render(x) =~ "[data-attachment]"
    assert render(x) =~ "hide"

    render_click(x)
    refute has_element?(chat, "[data-upload-entry]")
    assert Process.alive?(chat.pid)
  end

  # 2026-12-15: three pictures the phone could no longer read sat in the
  # box, never came up, and the message sent with them waited for them for
  # good. Taken off, the message goes with what it has.
  test "a message waiting for a file that never comes up goes once the file is taken off", ctx do
    conn = Loopyard.TestSession.conn(build_conn())
    agent = agent(ctx)
    {:ok, chat, _html} = live(conn, ~p"/agents/#{agent.id}")

    file =
      file_input(chat, "#composer", :files, [
        %{name: "dead.png", content: String.duplicate("x", 200_000), type: "image/png"}
      ])

    render_upload(file, "dead.png", 10)
    chat |> form("#composer", %{text: "Logo ideas?"}) |> render_submit()
    refute_push_event(chat, "sent", %{})

    chat |> element(~s|[data-upload-entry] button[data-drop-name="dead.png"]|) |> render_click()
    assert_push_event(chat, "sent", %{})

    eventually(
      fn ->
        Enum.any?(Agents.view(agent.id).items, &(&1.kind == :user and &1[:text] =~ "Logo ideas?"))
      end,
      "the message, without the file"
    )
  end
end
