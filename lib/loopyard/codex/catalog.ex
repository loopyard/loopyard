defmodule Loopyard.Codex.Catalog do
  @moduledoc "The installed Codex client supplies the live catalog in account order."
  @behaviour Loopyard.Inference.Catalog

  @models [
    %{value: "gpt-6.3-astra", title: "GPT-6.3 Astra", line: "Most capable, for complex work"},
    %{value: "gpt-6.2-sol", title: "GPT-6.2 Sol", line: "Fast, for everyday coding"}
  ]

  @impl true
  def fallback, do: @models

  @impl true
  def preferred?(_model), do: false

  @impl true
  def name("gpt-" <> rest) do
    [version | words] = String.split(rest, "-")
    Enum.join(["GPT-" <> version | Enum.map(words, &String.capitalize/1)], " ")
  end

  def name(_), do: nil
end
