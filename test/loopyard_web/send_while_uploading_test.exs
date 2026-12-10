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
    conn = Plug.Test.init_test_session(build_conn(), %{"name" => "Pat"})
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
    assert_push_event(chat, "sent", %{})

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
end
