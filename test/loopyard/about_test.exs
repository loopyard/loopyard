defmodule Loopyard.AboutTest do
  use ExUnit.Case, async: true

  alias Loopyard.Inference.{About, Protocol}
  alias Loopyard.Uploads

  @picture %{
    media_type: "image/png",
    data: Base.encode64("seen"),
    about: %{"picture" => String.duplicate("a", 64)}
  }

  test "a message written at a picture carries it after a line that says so" do
    message = Protocol.user("Make this one darker", [@picture])

    assert [
             %{"type" => "text", "text" => "Make this one darker"},
             %{"type" => "text", "text" => line},
             %{"type" => "image", "source" => %{"type" => "base64", "data" => data}}
           ] = message["message"]["content"]

    assert About.note?(line)
    assert line =~ "from earlier in this conversation"
    assert data == Base.encode64("seen")
    refute About.note?("Make this one darker")
  end

  test "it is not one of the files given: they are named before it, and it is not kept" do
    given = %{media_type: "image/png", data: Base.encode64("new"), name: "new.png"}
    message = Protocol.user("Like this instead", [@picture, given], ["/f/a1/new.png"])

    kinds = Enum.map(message["message"]["content"], & &1["type"])
    assert kinds == ["text", "image", "text", "text", "image"]
    assert Uploads.carried(message) == [{"new.png", "new"}]
  end

  test "the page is given the picture marked, and none of the line" do
    stored =
      Protocol.user("Make this one darker", [@picture])
      |> update_in(["message", "content"], fn content ->
        Enum.map(content, fn
          %{"type" => "image"} = block ->
            %{
              block
              | "source" => %{"type" => "artifact", "sha" => "abc", "media_type" => "image/png"}
            }

          block ->
            block
        end)
      end)

    {_reader, ops} =
      Loopyard.Inference.Reader.read(%Loopyard.Inference.Reader{}, %{
        "k" => "in",
        "n" => 1,
        "m" => stored
      })

    assert {:put, item} = Enum.find(ops, &match?({:put, %{kind: :user}}, &1))
    assert item.text == "Make this one darker"
    assert [%{sha: "abc", about: true}] = item.images
  end
end
