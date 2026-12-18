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

    # Requests arriving together must all see the same complete rendition.
    results =
      1..12
      |> Task.async_stream(
        fn _ ->
          {:ok, path, "image/png"} = Artifacts.sized(id, sha, "320")
          {File.stat!(path).inode, Artifacts.size(File.read!(path))}
        end,
        max_concurrency: 12
      )
      |> Enum.uniq()

    assert [{:ok, {_, {320, 180}}}] = results
    assert :error = Artifacts.sized(Loopyard.new_id(), sha, "320")
    assert {:ok, ^original, _} = Artifacts.sized(id, sha, nil)
    assert File.read!(original) == png(1600, 900)

    # A size not on the list, and a picture no bigger than the size, are the picture.
    assert {:ok, ^original, _} = Artifacts.sized(id, sha, 123)
    %{"sha" => tiny} = Artifacts.put(id, png(100, 50), "image/png")
    {:ok, tiny_path, _} = Artifacts.find(id, tiny)
    assert {:ok, ^tiny_path, _} = Artifacts.sized(id, tiny, 480)
  end

  test "a picture's size is read from its header, kept with it, and read again from its file" do
    assert Artifacts.size(png(1600, 900)) == {1600, 900}
    assert Artifacts.size(<<"GIF89a", 320::little-16, 200::little-16, 0, 0>>) == {320, 200}

    # A JPEG's frame comes after whatever it carries first (here an APP1).
    jpeg =
      <<0xFF, 0xD8, 0xFF, 0xE1, 10::16, "Exif", 0, 0, 0, 0, 0xFF, 0xC4, 4::16, 0, 0, 0xFF, 0xC0,
        17::16, 8, 768::16, 1024::16, 3, 0::size(96)>>

    assert Artifacts.size(jpeg) == {1024, 768}

    webp_lossless =
      <<"RIFF", 0::32, "WEBP", "VP8L", 0::32, 0x2F,
        Bitwise.bor(639, Bitwise.bsl(479, 14))::little-32>>

    assert Artifacts.size(webp_lossless) == {640, 480}

    assert Artifacts.size(
             <<"RIFF", 0::32, "WEBP", "VP8X", 0::32, 0::32, 799::little-24, 599::little-24>>
           ) == {800, 600}

    assert Artifacts.size("not a picture") == nil
    assert Artifacts.size(<<0xFF, 0xD8, 0xFF, 0xE1, 200::16, "short">>) == nil

    id = Loopyard.new_id()
    ref = Artifacts.put(id, png(640, 480), "image/png")
    assert %{"width" => 640, "height" => 480} = ref
    assert Artifacts.dimensions(id, ref["sha"]) == {640, 480}
    assert Artifacts.dimensions(id, String.duplicate("0", 64)) == nil
    refute Map.has_key?(Artifacts.put(id, "%PDF-1.4", "application/pdf"), "width")
  end
end
