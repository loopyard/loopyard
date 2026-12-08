defmodule Loopyard.Artifacts do
  @moduledoc """
  Images and PDFs that ride in an agent's stream (a screenshot Claude read,
  a picture or a PDF the person attached), kept as files next to the agent's
  record.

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
    "application/pdf" => "pdf"
  }
  @max 30_000_000

  @doc "Store bytes for an agent. Returns the reference kept in the record."
  def put(agent_id, bytes, media_type) when is_binary(bytes) do
    sha = :sha256 |> :crypto.hash(bytes) |> Base.encode16(case: :lower)
    path = Path.join(dir(agent_id), sha <> "." <> Map.get(@types, media_type, "bin"))

    unless File.exists?(path) do
      File.mkdir_p!(dir(agent_id))
      File.write!(path, bytes)
    end

    %{"type" => "artifact", "sha" => sha, "media_type" => media_type, "bytes" => byte_size(bytes)}
  end

  # The sizes the page asks a picture for (`?s=`): a chat picture, a square
  # in a grid of them, a row's icon. Any other is the picture itself.
  @sides [160, 480, 960]

  @doc "The sizes a picture may be asked for."
  def sides, do: @sides

  @doc """
  The file for a hash made at most `side` pixels on its longer side, kept
  beside the picture once made (`<sha>.<side>.<ext>`). The picture itself
  when it is not a PNG or JPEG, is no bigger than that, or cannot be resized.
  """
  def sized(agent_id, sha, side) when side in @sides do
    with {:ok, path, type} <- find(agent_id, sha) do
      ext = Path.extname(path)
      small = Path.rootname(path) <> ".#{side}" <> ext

      cond do
        type not in ["image/png", "image/jpeg"] -> {:ok, path, type}
        File.regular?(small) -> {:ok, small, type}
        Loopyard.Images.smaller(path, side, small) -> {:ok, small, type}
        true -> {:ok, path, type}
      end
    end
  end

  def sized(agent_id, sha, _side), do: find(agent_id, sha)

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
