defmodule LoopyardRunner.Acp.Codex.Questions do
  @moduledoc """
  Codex marks a question's free text with a field of its own, and takes it
  only beside the choice "None of the above". It says which fields are secret.
  """
  @behaviour LoopyardRunner.Acp.Form
  @none "None of the above"

  @impl true
  def notes(props) do
    for {key, %{"_meta" => %{"codex" => %{"role" => "user_note", "questionId" => q}}}} <- props,
        into: %{},
        do: {q, key}
  end

  @impl true
  def secret?(prop), do: get_in(prop, ["_meta", "codex", "isSecret"]) == true

  @impl true
  def other(field, _picked, text) do
    if @none in field.values, do: %{field.key => @none, field.note => text}
  end
end
