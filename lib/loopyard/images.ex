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

  defp run(program, args) do
    match?({_, 0}, System.cmd(program, args, stderr_to_stdout: true))
  rescue
    _ -> false
  end
end
