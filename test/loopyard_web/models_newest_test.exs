defmodule LoopyardWeb.ModelsNewestTest do
  use ExUnit.Case, async: true

  alias LoopyardWeb.Models

  defp c(title), do: %{title: title, value: String.downcase(title)}

  test "the newest of each family leads, in the catalog's order; the rest by name" do
    choices =
      Enum.map(
        [
          "Opus 5.6",
          "Fable 5.2",
          "Sonnet 5.6",
          "Haiku 5.5",
          "Opus 5.5",
          "Sonnet 5.5",
          "Fable 5.1"
        ] ++
          ["Haiku 4.5", "Sonnet 5", "Opus 5", "Fable 5", "Opus 4.8", "Opus 4.10"],
        &c/1
      )

    {newest, older} = Models.newest_first(choices, "opus 5.6")

    assert Enum.map(newest, & &1.title) == ["Opus 5.6", "Fable 5.2", "Sonnet 5.6", "Haiku 5.5"]

    assert Enum.map(older, & &1.title) ==
             ["Fable 5.1", "Fable 5", "Haiku 4.5", "Opus 5.5", "Opus 5", "Opus 4.10", "Opus 4.8"] ++
               ["Sonnet 5.5", "Sonnet 5"]
  end

  test "an older model in use stays on top, where its check can be seen" do
    {newest, older} = Models.newest_first([c("Opus 5.6"), c("Opus 5.5")], "opus 5.5")
    assert Enum.map(newest, & &1.title) == ["Opus 5.6", "Opus 5.5"]
    assert older == []
  end

  test "a name with no version is never called older" do
    {newest, older} = Models.newest_first([c("Opus 5.6"), c("Custom"), c("Opus 5")], nil)
    assert Enum.map(newest, & &1.title) == ["Opus 5.6", "Custom"]
    assert Enum.map(older, & &1.title) == ["Opus 5"]
  end
end
