defmodule Loopyard.ArtifactsSizedTest do
  use ExUnit.Case, async: true

  alias Loopyard.Artifacts

  # A grey PNG of the given size, made here: no image file in the repository.
  defp png(w, h) do
    chunk = fn type, data ->
      <<byte_size(data)::32>> <> type <> data <> <<:erlang.crc32(type <> data)::32>>
    end

    rows = :binary.copy(<<0>> <> :binary.copy(<<128>>, w), h)

    <<137, 80, 78, 71, 13, 10, 26, 10>> <>
      chunk.("IHDR", <<w::32, h::32, 8, 0, 0, 0, 0>>) <>
      chunk.("IDAT", :zlib.compress(rows)) <> chunk.("IEND", "")
  end

  @tag skip: !(System.find_executable("magick") || System.find_executable("sips"))
  test "a picture larger than a size asked for is drawn from a smaller copy, made once" do
    id = Loopyard.new_id()
    %{"sha" => sha} = Artifacts.put(id, png(1600, 900), "image/png")
    {:ok, original, "image/png"} = Artifacts.find(id, sha)

    assert {:ok, small, "image/png"} = Artifacts.sized(id, sha, 480)
    assert small != original
    assert small =~ ".w480.png"
    assert {:ok, ^small, _} = Artifacts.sized(id, sha, 480)

    # A size not on the list, and a picture no bigger than the size, are the picture.
    assert {:ok, ^original, _} = Artifacts.sized(id, sha, 123)
    %{"sha" => tiny} = Artifacts.put(id, png(100, 50), "image/png")
    {:ok, tiny_path, _} = Artifacts.find(id, tiny)
    assert {:ok, ^tiny_path, _} = Artifacts.sized(id, tiny, 480)
  end
end
