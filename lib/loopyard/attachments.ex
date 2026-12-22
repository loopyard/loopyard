defmodule Loopyard.Attachments do
  @moduledoc """
  A file attached to a message, as Claude can take it. Claude reads three
  kinds of thing in a message: a picture, a PDF, and text. So a picture goes
  as a picture (`Loopyard.Images`), a PDF as it is, and any other file goes
  as text when text is what it holds (code, a CSV, a log, Markdown, JSON).
  A file that is none of these (a video, an archive, a Word or Excel file),
  or is too big to go in the message, is not put in the message at all: it
  is only saved on the agent's machine (`Loopyard.Uploads`), and the message
  says where, so Claude can open it with its own tools.
  """
  alias Loopyard.Images

  # A message with its attachments may be 32 MB once it is base64.
  @pdf_max 20_000_000
  @text_max 1_000_000

  @doc "The file at `path` as `Loopyard.Inference.Protocol.user/2` takes it, or `{:error, why}` in words."
  def fit(path, type, name) do
    size = File.stat!(path).size

    cond do
      String.starts_with?(type || "", "image/") ->
        case Images.fit(path, type) do
          {:ok, image} -> {:ok, Map.put(image, :name, name)}
          :error -> {:error, "#{name} could not be made small enough to send."}
        end

      pdf?(type, name) and size > @pdf_max ->
        saved_only(path, type, name)

      pdf?(type, name) ->
        {:ok,
         %{
           media_type: "application/pdf",
           data: path |> File.read!() |> Base.encode64(),
           name: name
         }}

      size > @text_max ->
        saved_only(path, type, name)

      true ->
        text = File.read!(path)

        if String.valid?(text) and not String.contains?(text, <<0>>),
          do: {:ok, %{media_type: "text/plain", text: text, name: name}},
          else: saved_only(path, type, name)
    end
  end

  @doc """
  Whether `bytes` would go in the message itself (`fit/3`): a picture, a
  PDF or text small enough. Anything else is only saved on the machine.
  """
  def inline?(bytes, type, name) do
    cond do
      String.starts_with?(type || "", "image/") ->
        true

      pdf?(type, name) ->
        byte_size(bytes) <= @pdf_max

      true ->
        byte_size(bytes) <= @text_max and String.valid?(bytes) and
          not String.contains?(bytes, <<0>>)
    end
  end

  # Kept as a file on the agent's machine and nowhere in the message.
  defp saved_only(path, type, name),
    do: {:ok, %{file: File.read!(path), media_type: type, name: name}}

  @doc "Whether a fitted file goes only to the agent's machine, not in the message."
  def saved_only?(file), do: is_map_key(file, :file)

  defp pdf?(type, name),
    do: type == "application/pdf" or String.ends_with?(String.downcase(name || ""), ".pdf")
end
