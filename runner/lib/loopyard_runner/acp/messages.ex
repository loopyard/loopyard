defmodule LoopyardRunner.Acp.Messages do
  @moduledoc """
  Settle one assistant message at a time for each root or child stream.
  Codex may send commentary and a final answer back to back. The upstream
  ID separates their chunks. The local ID ties live deltas to the saved
  message, even when a provider reuses IDs in other sessions.
  """

  def chunk(t, kind, %{"content" => %{"type" => "text", "text" => text}} = update)
      when is_binary(text) and text != "" do
    source = update["messageId"]
    source = if is_binary(source) and source != "", do: source

    {t, out} =
      case t.msg do
        %{kind: ^kind, source: previous}
        when is_nil(source) or is_nil(previous) or source == previous ->
          {t, []}

        _ ->
          flush(t)
      end

    {t, msg} = current(t, kind)
    msg = %{msg | source: source || msg.source, parts: [text | msg.parts]}
    delta = if kind == "text", do: [{:loopyard, stream(msg.id, text)}], else: []
    {%{t | msg: msg}, out ++ delta}
  end

  def chunk(t, _, _), do: {t, []}

  defp current(%{msg: nil} = t, kind) do
    seq = t.seq + 1
    label = if kind == "text", do: "msg", else: "thought"
    id = "acp-#{label}-#{t.session}-#{seq}"
    {%{t | seq: seq}, %{id: id, source: nil, kind: kind, parts: []}}
  end

  defp current(t, _), do: {t, t.msg}

  def flush(%{msg: nil} = t), do: {t, []}

  def flush(%{msg: msg} = t) do
    text = msg.parts |> Enum.reverse() |> IO.iodata_to_binary()
    block = %{"type" => msg.kind, msg.kind => text}

    frame = %{
      "type" => "assistant",
      "parent_tool_use_id" => nil,
      "message" => %{"id" => msg.id, "role" => "assistant", "content" => [block]}
    }

    {%{t | msg: nil}, [{:loopyard, frame}]}
  end

  defp stream(id, text),
    do: %{
      "type" => "stream_event",
      "api_message_id" => id,
      "parent_tool_use_id" => nil,
      "event" => %{
        "type" => "content_block_delta",
        "index" => 0,
        "delta" => %{"type" => "text_delta", "text" => text}
      }
    }
end
