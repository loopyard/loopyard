defmodule LoopyardRunner.Acp.Failures do
  @moduledoc "An agent that fails a turn with an error, as ACP has it."
  @doc "What went wrong, when a piece of text is the agent saying that the turn failed."
  @callback said(chunk :: map()) :: binary() | nil
  def said(_chunk), do: nil
end
