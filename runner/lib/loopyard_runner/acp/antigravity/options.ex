defmodule LoopyardRunner.Acp.Antigravity.Options do
  @moduledoc "Thinking is its option `thought_level`."
  @behaviour LoopyardRunner.Acp.Options

  @impl true
  def read(options) do
    Enum.map(options, fn
      %{"id" => "thought_level"} = o -> %{o | "id" => "reasoning_effort"}
      o -> o
    end)
  end

  @impl true
  def wire_id("reasoning_effort"), do: "thought_level"
  def wire_id(id), do: id
end
