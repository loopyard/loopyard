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

    x = chat |> element(~s|[data-upload-entry] button[data-drop-name="big.png"]|)
    # Hidden by the page itself, before the server answers.
    assert render(x) =~ "[data-attachment]"
    assert render(x) =~ "hide"

    render_click(x)
    refute has_element?(chat, "[data-upload-entry]")
    assert Process.alive?(chat.pid)
  end
end
