defmodule LoopyardRunner.Acp.MessagesTest do
  use ExUnit.Case, async: true
  alias LoopyardRunner.Acp.Translate

  defp chunk(t, id, text, kind \\ "agent_message_chunk") do
    Translate.stream_update(t, %{
      "sessionUpdate" => kind,
      "messageId" => id,
      "content" => %{"type" => "text", "text" => text}
    })
  end

  defp blocks(frames) do
    for {:loopyard, %{"type" => "assistant", "message" => message}} <- frames do
      [block] = message["content"]
      {message["id"], block[block["type"]]}
    end
  end

  test "one turn can send commentary and an answer with no tool call between them" do
    t = %Translate{harness: LoopyardRunner.Acp.Codex.harness(), session: "root"}
    {t, [{:loopyard, %{"api_message_id" => first}}]} = chunk(t, "update", "I’ll use ")
    {t, [{:loopyard, %{"api_message_id" => ^first}}]} = chunk(t, "update", "lowercase.")
    {t, frames} = chunk(t, "answer", "gr")
    assert [{^first, "I’ll use lowercase."}] = blocks(frames)
    assert {:loopyard, %{"api_message_id" => last}} = List.last(frames)
    refute first == last
    {t, [{:loopyard, %{"api_message_id" => ^last}}]} = chunk(t, "answer", "een")
    assert [{^last, "green"}] = blocks(Translate.finish_stream(t))
  end

  test "anonymous fragments keep their order around a thought and an empty chunk" do
    t = %Translate{harness: LoopyardRunner.Acp.Codex.harness(), session: "child"}
    {t, first} = chunk(t, nil, "Caf")
    {t, next} = chunk(t, nil, "é")
    {t, thinking} = chunk(t, nil, "Considering", "agent_thought_chunk")
    {t, empty} = chunk(t, "unused", "")
    {t, answer} = chunk(t, nil, "Done")
    frames = first ++ next ++ thinking ++ empty ++ answer ++ Translate.finish_stream(t)
    assert [{a, "Café"}, {b, "Considering"}, {c, "Done"}] = blocks(frames)
    assert length(Enum.uniq([a, b, c])) == 3
    assert [^a, ^a, ^c] = for({:loopyard, %{"api_message_id" => id}} <- frames, do: id)
  end
end
