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

  # 2026-12-22: a message said "Sending attachment…" for good. A file whose
  # upload stops (a read on the device that never answers, an upload that
  # errored there, which the server is not told) is not waited for without
  # limit: the page is told which files stopped, and the message goes when
  # the page takes them off (Send without it, or after giving copies).
  describe "a file that stops coming up" do
    setup do
      before = Application.get_env(:loopyard, :upload_stall_ms)
      Application.put_env(:loopyard, :upload_stall_ms, 300)
      on_exit(fn -> Application.put_env(:loopyard, :upload_stall_ms, before) end)
    end

    test "tells the page, and goes once the file is taken off", ctx do
      conn = Loopyard.TestSession.conn(build_conn())
      agent = agent(ctx)
      {:ok, chat, _html} = live(conn, ~p"/agents/#{agent.id}")

      file =
        file_input(chat, "#composer", :files, [
          %{name: "stuck.png", content: String.duplicate("x", 200_000), type: "image/png"}
        ])

      render_upload(file, "stuck.png", 10)

      chat |> form("#composer", %{text: "Which logo?"}) |> render_submit(%{stamp: "s-1"})

      refute_push_event(chat, "sent", %{})

      assert_push_event(
        chat,
        "send_stalled",
        %{stamp: "s-1", refs: [ref], pictures: true, count: 1},
        2_000
      )

      # Still waiting, and said again while nothing moves.
      refute_push_event(chat, "sent", %{}, 500)
      assert_push_event(chat, "send_stalled", %{stamp: "s-1"}, 2_000)

      # Send without it: the page takes the file off, and the message goes.
      render_hook(chat, "drop_file", %{"ref" => ref})
      assert_push_event(chat, "sent", %{refs: []})

      eventually(
        fn ->
          Enum.any?(
            Agents.view(agent.id).items,
            &(&1.kind == :user and &1[:text] =~ "Which logo?")
          )
        end,
        "the message, without the file"
      )
    end

    test "a file still moving is waited for, however long", ctx do
      conn = Loopyard.TestSession.conn(build_conn())
      agent = agent(ctx)
      {:ok, chat, _html} = live(conn, ~p"/agents/#{agent.id}")

      file =
        file_input(chat, "#composer", :files, [
          %{name: "slow.md", content: String.duplicate("x", 200_000), type: "text/markdown"}
        ])

      # Longer in all than the limit, never that long without moving.
      Application.put_env(:loopyard, :upload_stall_ms, 1_500)
      render_upload(file, "slow.md", 10)
      chat |> form("#composer", %{text: "read slowly"}) |> render_submit(%{stamp: "s-2"})

      for _ <- 1..6 do
        Process.sleep(400)
        render_upload(file, "slow.md", 5)
      end

      refute_push_event(chat, "send_stalled", %{})
      render_upload(file, "slow.md", 60)
      assert_push_event(chat, "sent", %{files: ["slow.md"]})
    end
  end

  # A ✕ pressed twice, or for a file the server never heard of (one the
  # device could not read): the page stays up.
  test "taking off a file the server does not have leaves the page as it was", ctx do
    conn = Loopyard.TestSession.conn(build_conn())
    agent = agent(ctx)
    {:ok, chat, _html} = live(conn, ~p"/agents/#{agent.id}")

    render_hook(chat, "drop_file", %{"ref" => "never-was"})
    assert Process.alive?(chat.pid)
  end

  test "files the device could not read are said in a line, through the send they missed", ctx do
    conn = Loopyard.TestSession.conn(build_conn())
    agent = agent(ctx)
    {:ok, chat, _html} = live(conn, ~p"/agents/#{agent.id}")

    render_hook(chat, "files_left_out", %{"pictures" => 1, "files" => 0})

    assert chat |> element("[data-files-note]") |> render() =~
             "A picture could not be read and was left out."

    chat |> form("#composer", %{text: "first"}) |> render_submit()
    assert has_element?(chat, "[data-files-note]")

    chat |> form("#composer", %{text: "second"}) |> render_submit()
    refute has_element?(chat, "[data-files-note]")

    render_hook(chat, "files_left_out", %{"pictures" => 2, "files" => 1})
    assert render(chat) =~ "3 files could not be read and were left out."
  end
end
