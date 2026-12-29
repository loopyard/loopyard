defmodule LoopyardRunner.Acp.Antigravity.Tokens do
  @moduledoc "Output tokens have the thinking in them already."
  alias LoopyardRunner.Acp.Usage
  def tokens(%{} = u), do: u |> Map.delete("thoughtTokens") |> Usage.tokens()
  def tokens(other), do: Usage.tokens(other)
end
