defmodule LoopyardWeb.MenuTest do
  use ExUnit.Case, async: true

  import Phoenix.Component, only: [sigil_H: 2]
  import Phoenix.LiveViewTest
  import LoopyardWeb.UI.Panel

  # A menu's words line up with the row that opened it: nothing is held open
  # at the leading edge for the tick, which goes at the trailing edge.
  test "a choice's tick is at its trailing edge, after its words" do
    html =
      render_component(&menu_choice/1,
        on: true,
        inner_block: [%{inner_block: fn _, _ -> "Opus 5.6" end, __slot__: :inner_block}]
      )

    {words, _} = :binary.match(html, "Opus 5.6")
    {tick, _} = :binary.match(html, "<svg")
    assert words < tick
  end

  # A menu of one group has no heading on screen: the row that opened it
  # says what it is. Two groups keep theirs.
  test "a lone group's heading is for screen readers only" do
    assigns = %{}

    one =
      rendered_to_string(~H"""
      <.menu_group label="Effort">
        <.menu_choice>Low</.menu_choice>
      </.menu_group>
      """)

    assert one =~ "[[role=group]:only-child&gt;&amp;]:sr-only"
    assert one =~ ~s(aria-label="Effort")
  end

  test "an effort choice is drawn with its bars, and a model with what it is for" do
    html =
      render_component(&menu_choice/1,
        sub: "Most capable, for complex work",
        icon: [%{inner_block: fn _, _ -> "bars" end, __slot__: :icon}],
        inner_block: [%{inner_block: fn _, _ -> "High" end, __slot__: :inner_block}]
      )

    assert html =~ "bars"
    assert html =~ "Most capable, for complex work"

    assert LoopyardWeb.Models.model_line(
             [%{value: "opus", description: "Opus 5.6 · Most capable, for complex work"}],
             "opus"
           ) == "Most capable, for complex work"

    # Listed with no word about it: our own line for the same model.
    assert LoopyardWeb.Models.model_line([%{value: "opus", title: "Opus 5.6"}], "opus") ==
             "Best for everyday, complex tasks"

    assert LoopyardWeb.Models.model_line([%{value: "x", title: "Alder 2"}], "x") == nil
  end
end
