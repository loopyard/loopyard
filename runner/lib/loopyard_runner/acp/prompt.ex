defmodule LoopyardRunner.Acp.Prompt do
  @moduledoc "Translate text, attachments and the session brief into ACP blocks."
  @doc "Loopyard message content as ACP prompt blocks."
  def prompt_blocks(text) when is_binary(text), do: [%{"type" => "text", "text" => text}]

  def prompt_blocks(content) when is_list(content) do
    Enum.flat_map(content, fn
      %{"type" => "text", "text" => text} ->
        [%{"type" => "text", "text" => text}]

      %{
        "type" => "image",
        "source" => %{"type" => "base64", "media_type" => type, "data" => data}
      } ->
        [%{"type" => "image", "mimeType" => type, "data" => data}]

      %{"type" => "document", "source" => %{"media_type" => type}} = doc ->
        [
          %{
            "type" => "text",
            "text" => "(A #{type} file#{named(doc)} was attached; it is saved on this machine.)"
          }
        ]

      _ ->
        []
    end)
  end

  defp named(%{"title" => t}) when is_binary(t), do: " \"#{t}\""
  defp named(_), do: ""

  def system_prompt(text) when is_binary(text) and text != "",
    do: %{"mode" => "append", "content" => [%{"type" => "text", "text" => text}]}

  def system_prompt(_), do: nil
end
