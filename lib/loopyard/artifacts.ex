defmodule Loopyard.Artifacts do
  @moduledoc """
  Images and documents from the agent stream and files delivered through
  attach_file, kept next to the agent's record.

  The stream carries them as base64 inside a line. They are moved out to
  `agents/<id>/artifacts/<sha256>.<ext>` and the line keeps a reference, so
  the record stays small and each image is stored once. A file is only ever
  addressed by its hash: no request can name a path on the machine.
  """

  @types %{
    "image/png" => "png",
    "image/jpeg" => "jpg",
    "image/gif" => "gif",
    "image/webp" => "webp",
    "application/pdf" => "pdf",
    "application/zip" => "zip",
    "application/vnd.openxmlformats-officedocument.wordprocessingml.document" => "docx",
    "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" => "xlsx",
    "application/vnd.openxmlformats-officedocument.presentationml.presentation" => "pptx",
    "text/csv" => "csv",
    "text/plain" => "txt",
    "audio/mpeg" => "mp3",
    "audio/wav" => "wav",
    "audio/mp4" => "m4a",
    "video/mp4" => "mp4",
    "video/quicktime" => "mov",
    "application/octet-stream" => "bin"
  }
  @max 30_000_000
  # Enough of a file for its size: a JPEG's comes after whatever it carries
  # before its frame (EXIF, a thumbnail), which is rarely past this.
  @head 262_144

  def attachment(id, name, data) do
    with true <- LoopyardRunner.Outbox.valid?(name),
         true <- is_binary(data) and byte_size(data) <= 40_000_000,
         {:ok, bytes} when byte_size(bytes) in 1..@max <- Base.decode64(data) do
      ext = name |> Path.extname() |> String.trim_leading(".") |> String.downcase()

      type =
        Enum.find_value(@types, "application/octet-stream", fn {mime, ending} ->
          if ext == ending, do: mime
        end)

      {:ok, put(id, bytes, type)}
    else
      _ -> :error
    end
  rescue
    File.Error -> :error
  end

  @doc "Store bytes for an agent. Returns the reference kept in the record."
  def put(agent_id, bytes, media_type) when is_binary(bytes) do
    sha = :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)
    path = Path.join(dir(agent_id), sha <> "." <> Map.get(@types, media_type, "bin"))

    unless File.exists?(path) do
      File.mkdir_p!(dir(agent_id))
      File.write!(path, bytes)
    end

    ref = %{
      "type" => "artifact",
      "sha" => sha,
      "media_type" => media_type,
      "bytes" => byte_size(bytes)
    }

    case size(bytes) do
      {w, h} -> Map.merge(ref, %{"width" => w, "height" => h})
      nil -> ref
    end
  end

  @doc """
  A picture's width and height in pixels, from its file's header, or nil.
  The page reserves the picture's room with them before it has loaded, so
  nothing under it jumps as it arrives.
  """
  def dimensions(agent_id, sha) do
    with {:ok, path, _type} <- find(agent_id, sha),
         {:ok, file} <- File.open(path, [:read, :binary]) do
      try do
        case IO.binread(file, @head) do
          bytes when is_binary(bytes) -> size(bytes)
          _ -> nil
        end
      after
        File.close(file)
      end
    else
      _ -> nil
    end
  end

  @doc "A picture's width and height from its bytes (PNG, JPEG, GIF, WebP), or nil."
  def size(<<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, _::32, "IHDR", w::32, h::32, _::binary>>),
    do: sized(w, h)

  def size(<<"GIF8", _, "a", w::little-16, h::little-16, _::binary>>), do: sized(w, h)

  def size(
        <<"RIFF", _::32, "WEBP", "VP8 ", _::32, _::binary-size(6), w::little-16, h::little-16,
          _::binary>>
      ),
      do: sized(Bitwise.band(w, 0x3FFF), Bitwise.band(h, 0x3FFF))

  def size(<<"RIFF", _::32, "WEBP", "VP8L", _::32, 0x2F, bits::little-32, _::binary>>),
    do: sized(Bitwise.band(bits, 0x3FFF) + 1, Bitwise.band(Bitwise.bsr(bits, 14), 0x3FFF) + 1)

  def size(
        <<"RIFF", _::32, "WEBP", "VP8X", _::32, _::32, w::little-24, h::little-24, _::binary>>
      ),
      do: sized(w + 1, h + 1)

  def size(<<0xFF, 0xD8, rest::binary>>), do: jpeg(rest)
  def size(_bytes), do: nil

  # A JPEG's segments, to the frame that says its size (SOF0 to SOF15, but
  # not the markers that share the range: DHT, JPG, DAC).
  defp jpeg(<<0xFF, 0xFF, rest::binary>>), do: jpeg(<<0xFF, rest::binary>>)

  defp jpeg(<<0xFF, marker, _len::16, _precision, h::16, w::16, _::binary>>)
       when marker in 0xC0..0xCF and marker not in [0xC4, 0xC8, 0xCC],
       do: sized(w, h)

  defp jpeg(<<0xFF, marker, rest::binary>>) when marker in 0xD0..0xD9 or marker == 0x01,
    do: jpeg(rest)

  defp jpeg(<<0xFF, _marker, len::16, rest::binary>>) when len >= 2 do
    skip = len - 2

    case rest do
      <<_::binary-size(^skip), next::binary>> -> jpeg(next)
      _ -> nil
    end
  end

  defp jpeg(_bytes), do: nil

  defp sized(w, h) when w > 0 and h > 0, do: {w, h}
  defp sized(_w, _h), do: nil

  @doc """
  The file for a hash made at most `side` pixels wide, kept beside the
  picture once made (`<sha>.w<side>.<ext>`), by `Hyperkit.Images`. The
  picture itself for a side not on Hyperkit's list (`Hyperkit.Images.side/1`),
  anything but a PNG or JPEG, or a picture no bigger than that.
  """
  def sized(agent_id, sha, side) do
    with {:ok, path, type} <- find(agent_id, sha) do
      case Hyperkit.Images.side(side) do
        nil -> {:ok, path, type}
        side -> {:ok, Hyperkit.Images.sized(path, side), type}
      end
    end
  end

  @doc "The file and media type for a hash, if this agent has it."
  def find(agent_id, sha) do
    with true <- Loopyard.id?(agent_id) and Regex.match?(~r/\A[0-9a-f]{64}\z/, sha || ""),
         {type, ext} <-
           Enum.find(@types, fn {_type, ext} -> File.regular?(file(agent_id, sha, ext)) end) do
      {:ok, file(agent_id, sha, ext), type}
    else
      _ -> :error
    end
  end

  @doc "Whether Claude reads this kind of picture as it is."
  def image?(media_type),
    do: is_map_key(@types, media_type) and String.starts_with?(media_type, "image/")

  @doc """
  Move every inline image in a decoded message out to a file, leaving a
  reference. Also drops the second copy of a file the CLI puts under a
  `base64` key in `tool_use_result`, which nothing reads.
  """
  def externalize(
        agent_id,
        %{"type" => kind, "source" => %{"type" => "base64", "data" => data} = source} = block
      )
      when kind in ["image", "document"] do
    with true <- byte_size(data) <= @max * 4 / 3,
         {:ok, bytes} <- Base.decode64(data, ignore: :whitespace) do
      %{
        block
        | "source" => put(agent_id, bytes, source["media_type"] || "application/octet-stream")
      }
    else
      _ -> %{block | "source" => %{"type" => "dropped", "reason" => "not a readable #{kind}"}}
    end
  end

  def externalize(agent_id, %{} = map) do
    Map.new(map, fn
      {"base64", value} when is_binary(value) -> {"base64", "[not kept]"}
      {key, value} -> {key, externalize(agent_id, value)}
    end)
  end

  def externalize(agent_id, list) when is_list(list),
    do: Enum.map(list, &externalize(agent_id, &1))

  def externalize(_agent_id, other), do: other

  @doc "The reverse of `externalize/2`: put stored images back inline, to send a kept message again."
  def inline(
        agent_id,
        %{"type" => kind, "source" => %{"type" => "artifact", "sha" => sha}} = block
      )
      when kind in ["image", "document"] do
    with {:ok, path, type} <- find(agent_id, sha), {:ok, bytes} <- File.read(path) do
      %{
        block
        | "source" => %{"type" => "base64", "media_type" => type, "data" => Base.encode64(bytes)}
      }
    else
      _ -> %{"type" => "text", "text" => "[an attached #{kind} could not be read back]"}
    end
  end

  def inline(agent_id, %{} = map),
    do: Map.new(map, fn {key, value} -> {key, inline(agent_id, value)} end)

  def inline(agent_id, list) when is_list(list), do: Enum.map(list, &inline(agent_id, &1))
  def inline(_agent_id, other), do: other

  defp dir(agent_id), do: Loopyard.path(["agents", agent_id, "artifacts"])
  defp file(agent_id, sha, ext), do: Path.join(dir(agent_id), sha <> "." <> ext)
end
