defmodule LoopyardRunner.Acp.Prompt do
  @moduledoc "Translate text, attachments and the session brief into ACP blocks."
  @doc "Loopyard message content as ACP prompt blocks; `media` says how a document goes."
  def prompt_blocks(content, media \\ __MODULE__)

  def prompt_blocks(text, _) when is_binary(text), do: [%{"type" => "text", "text" => text}]

  def prompt_blocks(content, media) when is_list(content) do
    content
    |> Enum.flat_map(fn
      %{"type" => "text", "text" => text} ->
        [%{"type" => "text", "text" => text}]

      %{
        "type" => "image",
        "source" => %{"type" => "base64", "media_type" => type, "data" => data}
      } ->
        [%{"type" => "image", "mimeType" => type, "data" => data}]

      %{"type" => "document", "source" => %{"media_type" => _}} = doc ->
        media.document(doc)

      _ ->
        []
    end)
    |> media.together()
  end

  @doc "Blocks of one message, for an agent that keeps them apart by itself."
  def together(blocks), do: blocks

  @doc "A document for an agent that takes none: where to look for it."
  def document(%{"source" => %{"media_type" => type}} = doc) do
    [
      %{
        "type" => "text",
        "text" => "(A #{type} file#{named(doc)} was attached; it is saved on this machine.)"
      }
    ]
  end

  defp named(%{"title" => t}) when is_binary(t), do: " \"#{t}\""
  defp named(_), do: ""

  def system_prompt(text) when is_binary(text) and text != "",
    do: %{"mode" => "append", "content" => [%{"type" => "text", "text" => text}]}

  def system_prompt(_), do: nil
end
