defmodule Loopyard.Gemini.Catalog do
  @moduledoc "What Antigravity 1.6.5 offers an API key first; a running session lists the rest."
  @behaviour Loopyard.Inference.Catalog

  @impl true
  def fallback,
    do: [
      %{value: "gemini-4-neon", title: "Gemini 4 Neon", line: "For complex coding"},
      %{value: "gemini-4-carbon", title: "Gemini 4 Carbon", line: "Larger, and costs more"},
      %{value: "gemini-4-hydrogen", title: "Gemini 4 Hydrogen", line: "Costs less"}
    ]

  @impl true
  def preferred?(%{value: value}), do: value == "gemini-4-neon"

  @impl true
  def name("gemini-" <> rest),
    do: "Gemini " <> (rest |> String.split("-") |> Enum.map_join(" ", &String.capitalize/1))

  def name(_), do: nil
end
