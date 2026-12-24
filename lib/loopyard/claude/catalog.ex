defmodule Loopyard.Claude.Catalog do
  @moduledoc "Claude model aliases, fallback choices and the preferred family for coding."
  @behaviour Loopyard.Inference.Catalog

  @models [
    %{value: "opus", title: "Opus 5.6", line: "Best for everyday, complex tasks"},
    %{value: "sonnet", title: "Sonnet 5.6", line: "Efficient for routine tasks"},
    %{
      value: "claude-fable-5-2[1m]",
      title: "Fable 5.2",
      line: "Most capable, for the hardest and longest tasks"
    },
    %{value: "haiku", title: "Haiku 5.5", line: "Fastest for quick answers"}
  ]

  @impl true
  def fallback, do: @models

  @impl true
  def by_version?, do: true

  @impl true
  def preferred?(model),
    do: String.contains?(String.downcase("#{model.value} #{model.title}"), "opus")

  @impl true
  def name(model) do
    parts =
      model
      |> String.replace_prefix("claude-", "")
      |> String.replace(~r/\[.*\]\z/, "")
      |> String.replace(~r/-\d{8}\z/, "")
      |> String.split("-")

    case Enum.split_with(parts, &(not (&1 =~ ~r/\A\d+\z/))) do
      {[family], []} when family in ~w(opus sonnet haiku fable) ->
        String.capitalize(family)

      {[family], version} when family in ~w(opus sonnet haiku fable) ->
        String.capitalize(family) <> " " <> Enum.join(version, ".")

      _ ->
        nil
    end
  end
end
