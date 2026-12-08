defmodule Loopyard.Images do
  @moduledoc """
  An attached image as Claude can take it. Claude reads PNG, JPEG, GIF and
  WebP, a few megabytes each, and looks at about 1,600 pixels a side whatever
  it is sent. A phone's photo is often larger than that, or in a format of
  its own, so anything too big or of another kind is made a JPEG of at most
  2,000 pixels a side here, with the tools the machine already has
  (ImageMagick, or macOS's `sips`). Nothing else is done to it.
  """
  alias Loopyard.Artifacts

  # Under the 5 MB an image may be once it is base64 in a message.
  @max 3_500_000
  @side "2000"

  @doc "The image at `path` as `%{media_type:, data:}` (base64), or `:error`."
  def fit(path, type) do
    size = File.stat!(path).size

    if Artifacts.image?(type) and size <= @max do
      {:ok, %{media_type: type, data: path |> File.read!() |> Base.encode64()}}
    else
      out = path <> ".fit.jpg"

      try do
        with true <- shrink(path, out),
             {:ok, bytes} when byte_size(bytes) <= @max <- File.read(out) do
          {:ok, %{media_type: "image/jpeg", data: Base.encode64(bytes)}}
        else
          _ -> :error
        end
      after
        File.rm(out)
      end
    end
  end

  # ImageMagick first: it turns the picture the way its camera held it.
  defp shrink(path, out) do
    cond do
      magick = System.find_executable("magick") ->
        run(magick, [
          path <> "[0]",
          "-auto-orient",
          "-resize",
          "#{@side}x#{@side}>",
          "-quality",
          "82",
          out
        ])

      sips = System.find_executable("sips") ->
        run(
          sips,
          ["-Z", @side, "-s", "format", "jpeg", "-s", "formatOptions", "82", path] ++
            ["--out", out]
        )

      true ->
        false
    end
  end

  @doc """
  A copy of the picture at `path` at most `side` pixels on its longer side,
  written to `out` in the same format (PNG stays PNG, so a screenshot keeps
  its edges and any see-through part). For the page, which draws a picture a
  few hundred points wide: a phone decoding full-size screenshots by the
  dozen drops frames. True when `out` was written; false when the picture is
  no bigger than that already, or nothing here can resize it.
  """
  def smaller(path, side, out) when is_integer(side) and side > 0 do
    tmp = out <> ".part" <> Path.extname(out)

    made =
      cond do
        magick = System.find_executable("magick") ->
          larger?(magick, path, side) and
            run(magick, [
              path <> "[0]",
              "-auto-orient",
              "-resize",
              "#{side}x#{side}>",
              "-strip",
              tmp
            ])

        sips = System.find_executable("sips") ->
          larger_sips?(sips, path, side) and
            run(sips, ["-Z", Integer.to_string(side), path, "--out", tmp])

        true ->
          false
      end

    made and File.rename(tmp, out) == :ok
  after
    File.rm(out <> ".part" <> Path.extname(out))
  end

  defp larger?(magick, path, side) do
    case System.cmd(magick, ["identify", "-format", "%w %h", path <> "[0]"],
           stderr_to_stdout: true
         ) do
      {dims, 0} -> dims |> String.split() |> Enum.map(&String.to_integer/1) |> Enum.max() > side
      _ -> false
    end
  rescue
    _ -> false
  end

  defp larger_sips?(sips, path, side) do
    case System.cmd(sips, ["-g", "pixelWidth", "-g", "pixelHeight", path], stderr_to_stdout: true) do
      {text, 0} ->
        Regex.scan(~r/pixel(?:Width|Height):\s*(\d+)/, text, capture: :all_but_first)
        |> Enum.map(fn [n] -> String.to_integer(n) end)
        |> Enum.max(fn -> 0 end) > side

      _ ->
        false
    end
  rescue
    _ -> false
  end

  defp run(program, args) do
    match?({_, 0}, System.cmd(program, args, stderr_to_stdout: true))
  rescue
    _ -> false
  end
end
