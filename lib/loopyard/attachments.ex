defmodule Loopyard.Attachments do
  @moduledoc """
  A file attached to a message, as Claude can take it. Claude reads three
  kinds of thing in a message: a picture, a PDF, and text. So a picture goes
  as a picture (`Loopyard.Images`), a PDF as it is, and any other file goes
  as text when text is what it holds (code, a CSV, a log, Markdown, JSON).
  A file that is none of these (an archive, a Word or Excel file) is turned
  away with the reason: Claude could do nothing with its bytes.
  """
  alias Loopyard.Images

  # A message with its attachments may be 32 MB once it is base64.
  @pdf_max 20_000_000
  @text_max 1_000_000

  @doc "The file at `path` as `Loopyard.Claude.user/2` takes it, or `{:error, why}` in words."
  def fit(path, type, name) do
    size = File.stat!(path).size

    cond do
      String.starts_with?(type || "", "image/") ->
        case Images.fit(path, type) do
          {:ok, image} -> {:ok, Map.put(image, :name, name)}
          :error -> {:error, "#{name} could not be made small enough to send."}
        end

      pdf?(type, name) and size > @pdf_max ->
        {:error, "#{name} is larger than 20 MB, the most Claude takes as a PDF."}

      pdf?(type, name) ->
        {:ok,
         %{
           media_type: "application/pdf",
           data: path |> File.read!() |> Base.encode64(),
           name: name
         }}

      size > @text_max ->
        {:error, "#{name} is larger than 1 MB, the most Claude takes as text."}

      true ->
        text = File.read!(path)

        if String.valid?(text) and not String.contains?(text, <<0>>),
          do: {:ok, %{media_type: "text/plain", text: text, name: name}},
          else: {:error, "#{name} is not a picture, a PDF or text, so Claude cannot read it."}
    end
  end

  defp pdf?(type, name),
    do: type == "application/pdf" or String.ends_with?(String.downcase(name || ""), ".pdf")
end
