defmodule Loopyard.UploadsTest do
  use ExUnit.Case, async: true

  alias Loopyard.{Claude, Uploads}

  test "a message says where its files were kept, and they are read back from it by name" do
    files = [
      %{media_type: "image/png", data: Base.encode64("png"), name: "shot.png"},
      %{media_type: "application/pdf", data: Base.encode64("pdf"), name: "paper.pdf"},
      %{media_type: "text/plain", text: "words", name: "notes.md"}
    ]

    message =
      Claude.user("Use these", files, ["/f/a1/shot.png", "/f/a1/paper.pdf", "/f/a1/notes.md"])

    note = List.last(message["message"]["content"])

    assert Uploads.note?(note["text"])
    assert note["text"] =~ "/f/a1/paper.pdf"

    assert Uploads.carried(message) == [
             {"shot.png", "png"},
             {"paper.pdf", "pdf"},
             {"notes.md", "words"}
           ]
  end

  test "a file from before notes were written is not sent anywhere" do
    old = Claude.user("Look", [%{media_type: "image/png", data: Base.encode64("old")}])

    new =
      Claude.user("And this", [%{media_type: "image/png", data: Base.encode64("new")}], [
        "/f/a1/b.png"
      ])

    assert Uploads.carried(old) == []
    assert Uploads.carried(Loopyard.Claude.Reader.together([old, new])) == [{"b.png", "new"}]
  end

  test "two files of one name are both kept, the second under its hash" do
    id = Loopyard.new_id()

    [one] =
      Uploads.keep(id, "/f/x", [
        %{media_type: "image/png", data: Base.encode64("1"), name: "image.png"}
      ])

    [again] =
      Uploads.keep(id, "/f/x", [
        %{media_type: "image/png", data: Base.encode64("1"), name: "image.png"}
      ])

    [two] =
      Uploads.keep(id, "/f/x", [
        %{media_type: "image/png", data: Base.encode64("2"), name: "image.png"}
      ])

    [odd] =
      Uploads.keep(id, "/f/x", [%{media_type: "text/plain", text: "x", name: "../../.ssh/key"}])

    assert one == "/f/x/image.png"
    assert again == one
    assert two =~ ~r|\A/f/x/image-[0-9a-f]{8}\.png\z|
    assert odd == "/f/x/key"
    assert length(Uploads.list(id)) == 3

    Uploads.forget(id, "image.png")
    assert length(Uploads.list(id)) == 2
    assert Uploads.keep(id, nil, [%{media_type: "text/plain", text: "x", name: "a"}]) == []
  end
end
