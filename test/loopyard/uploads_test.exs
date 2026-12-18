defmodule Loopyard.UploadsTest do
  use ExUnit.Case, async: true

  alias Loopyard.{Inference.Protocol, Uploads}

  test "a message says where its files were kept, and they are read back from it by name" do
    files = [
      %{media_type: "image/png", data: Base.encode64("png"), name: "shot.png"},
      %{media_type: "application/pdf", data: Base.encode64("pdf"), name: "paper.pdf"},
      %{media_type: "text/plain", text: "words", name: "notes.md"}
    ]

    message =
      Protocol.user("Use these", files, ["/f/a1/shot.png", "/f/a1/paper.pdf", "/f/a1/notes.md"])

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
    old = Protocol.user("Look", [%{media_type: "image/png", data: Base.encode64("old")}])

    new =
      Protocol.user("And this", [%{media_type: "image/png", data: Base.encode64("new")}], [
        "/f/a1/b.png"
      ])

    assert Uploads.carried(old) == []
    assert Uploads.carried(Loopyard.Inference.Reader.together([old, new])) == [{"b.png", "new"}]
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

  test "a file Claude cannot take in a message is only saved, and said by its path" do
    dir = Path.join(System.tmp_dir!(), "ly-" <> Loopyard.new_id())
    File.mkdir_p!(dir)
    video = Path.join(dir, "clip.mp4")
    File.write!(video, <<0, 1, 2>> <> :binary.copy("x", 2_000_000))
    big_text = Path.join(dir, "big.log")
    File.write!(big_text, :binary.copy("line\n", 300_000))

    assert {:ok, %{file: _, name: "clip.mp4"} = clip} =
             Loopyard.Attachments.fit(video, "video/mp4", "clip.mp4")

    assert {:ok, %{file: _}} = Loopyard.Attachments.fit(big_text, "text/plain", "big.log")

    id = Loopyard.new_id()
    shot = %{media_type: "image/png", data: Base.encode64("png"), name: "shot.png"}
    files = [shot, clip]
    saved = Uploads.keep(id, "/f/#{id}", files)
    message = Protocol.user("Look", files, saved)
    content = message["message"]["content"]

    # The video is in no block; only its path is said.
    assert Enum.count(content, &(&1["type"] in ["image", "document"])) == 1
    assert List.last(content)["text"] =~ "/f/#{id}/clip.mp4"

    assert Uploads.carried(message, id) == [{"shot.png", "png"}, {"clip.mp4", clip.file}]

    {_reader, items} =
      Loopyard.Inference.Reader.read(%Loopyard.Inference.Reader{}, %{
        "k" => "in",
        "m" => message,
        "n" => 1,
        "t" => 0
      })

    assert [put: %{kind: :user, files: [%{name: "clip.mp4", sha: nil}]}, turn: :open] = items

    Uploads.forget(id, "clip.mp4")
    assert Uploads.carried(message, id) == [{"shot.png", "png"}]
  end
end
