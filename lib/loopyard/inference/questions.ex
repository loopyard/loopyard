defmodule Loopyard.Inference.Questions do
  @moduledoc "Question cards and answers in the common conversation format."
  alias Loopyard.Inference.Protocol

  def item(rid, input) do
    %{
      id: "ask:" <> rid,
      kind: :question,
      request_id: rid,
      input: input,
      questions: List.wrap(input["questions"]),
      status: :open,
      answers: %{}
    }
  end

  def reply(rid, input, answers), do: Protocol.allow(rid, Map.put(input, "answers", answers))
end
