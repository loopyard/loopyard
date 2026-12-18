defmodule LoopyardRunner.Acp.Image do
  @moduledoc """
  Codex reports a viewed image as a local resource link. Read it on the
  agent's machine and send the same image block as a Claude tool result.
  Only a completed view_image event can request this, never chat Markdown.
  """

  # Stay within the server's artifact limit and the runner's 48 MB line limit.
  @max 30_000_000

  # Generation carries the image itself, sometimes repeated in rawOutput.
  # Never open a path supplied by a generation or a resource link.
  def generated(raw, text) do
    inline =
      Enum.find_value(List.wrap(raw["content"]), fn
        %{"type" => "content", "content" => %{"type" => "image", "data" => data}} -> data
        _ -> nil
      end)

    result =
      case raw["rawOutput"] do
        %{"result" => data} -> data
        _ -> nil
      end

    with data when is_binary(data) and byte_size(data) <= 40_000_000 <- inline || result,
         {:ok, bytes} when byte_size(bytes) <= @max <- Base.decode64(data),
         mime when is_binary(mime) <- type(bytes) do
      image = %{
        "type" => "image",
        "source" => %{"type" => "base64", "media_type" => mime, "data" => data}
      }

      if text == "", do: [image], else: [%{"type" => "text", "text" => text}, image]
    else
      _ -> text
    end
  end

  def content(path, cwd) do
    file = Path.expand(path, cwd)

    with false <- String.contains?(path, [<<0>>, "://"]),
         {:ok, %{type: :regular, size: size}} when size > 0 and size <= @max <- File.lstat(file),
         {:ok, [%{} = image]} <- File.open(file, [:read, :binary], &read(&1, size)) do
      [image]
    else
      _ -> "Image preview unavailable."
    end
  end

  defp read(file, size) do
    with bytes when is_binary(bytes) and byte_size(bytes) == size <- IO.binread(file, size + 1),
         mime when is_binary(mime) <- type(bytes) do
      [
        %{
          "type" => "image",
          "source" => %{
            "type" => "base64",
            "media_type" => mime,
            "data" => Base.encode64(bytes)
          }
        }
      ]
    else
      _ -> nil
    end
  end

  defp type(<<137, "PNG\r\n", 26, "\n", 13::32, "IHDR", _::binary>>), do: "image/png"
  defp type(<<255, 216, 255, _::binary>>), do: "image/jpeg"
  defp type(<<"GIF8", v, "a", _::binary>>) when v in [?7, ?9], do: "image/gif"
  defp type(<<"RIFF", _::32, "WEBP", _::binary>>), do: "image/webp"
  defp type(_), do: nil
end
