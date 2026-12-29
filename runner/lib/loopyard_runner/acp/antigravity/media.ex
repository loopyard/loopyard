defmodule LoopyardRunner.Acp.Antigravity.Media do
  @moduledoc "Gemini reads a document whole: a PDF as it is, a file of text as its text."

  def document(%{"source" => %{"type" => "base64", "media_type" => type, "data" => data}} = doc) do
    name = doc["title"] || "document"
    uri = "file:///" <> URI.encode(name, &URI.char_unreserved?/1)
    [%{"type" => "resource", "resource" => %{"uri" => uri, "mimeType" => type, "blob" => data}}]
  end

  def document(%{"source" => %{"type" => "text", "data" => text}} = doc),
    do: [%{"type" => "text", "text" => "The file \"#{doc["title"]}\":\n\n#{text}"}]

  def document(doc), do: LoopyardRunner.Acp.Prompt.document(doc)

  @doc """
  The CLI puts texts that follow each other together with nothing between
  them, so messages sent at once would run into one another.
  """
  def together([%{"type" => "text"} = one, %{"type" => "text"} = next | rest]),
    do: [Map.update!(one, "text", &(&1 <> "\n\n")) | together([next | rest])]

  def together([block | rest]), do: [block | together(rest)]
  def together([]), do: []
end
