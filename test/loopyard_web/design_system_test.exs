defmodule LoopyardWeb.DesignSystemTest do
  # The rules of the type, held by the build rather than by review (see
  # .claude/skills/ui-build): six sizes, three weights, one breakpoint, and
  # mono only through `.literal`, the voice of machine text.
  use ExUnit.Case, async: true

  @sources Path.wildcard("lib/loopyard_web/**/*.{ex,heex}")

  @rules [
    # Medium is for a name in a list, a tad heavier than the line under it
    # (Brad, 2026-12-10); semibold for what is chosen or a heading.
    {~r/\bfont-(thin|extralight|light|normal|bold|extrabold|black)\b/,
     "three weights only: regular (no class), font-medium and font-semibold"},
    {~r/\btext-(xs|sm|base|lg|[2-9]?xl)\b/,
     "a raw size: use text-meta, text-body, text-lead, text-title, text-hero or text-display"},
    {~r/\btext-\[[\d.]+(px|rem|em)\]/, "a raw size in brackets: use one of the six tokens"},
    {~r/\b(sm|md|lg|xl|2xl|wide):text-(meta|body|lead|title|hero|display)\b/,
     "a responsive size flip: the scale shifts at one breakpoint, an element does not"},
    {~r/\bfont-mono\b/, "mono written by hand: machine text takes the `literal` class"}
  ]

  # A single-line label ends in an ellipsis: it never wraps, pushes what is
  # at the end of its row away, or widens the page. The shared components
  # hold it, so no page has to.
  describe "a long label is cut short" do
    import Phoenix.LiveViewTest

    @long String.duplicate("Acme Corporation Engineering ", 4)

    test "a group's heading" do
      html = render_component(&LoopyardWeb.UI.group_label/1, label: @long)
      assert html =~ ~r/<h2 class="[^"]*\btruncate\b/
    end

    test "a tile's lines" do
      html =
        render_component(&LoopyardWeb.UI.Display.agent_tile/1,
          id: "t",
          to: "/agents/a",
          name: @long,
          status: %{state: :idle, at: nil},
          folder: "~/code",
          account: @long
        )

      assert html =~ ~r/<p class="[^"]*\btruncate\b[^"]*">\s*Acme/
    end

    test "a pick's cards may shrink, so a long name does not widen the page" do
      html =
        render_component(&LoopyardWeb.UI.pick/1,
          label: "Account",
          name: "account",
          options: [%{value: "a", title: @long, line: "62% of the week"}]
        )

      assert html =~ ~r/class="grid grid-cols-1\b/
      assert html =~ ~r/<label class="[^"]*\bmin-w-0\b/
      assert html =~ ~r/<span class="[^"]*\bmin-w-0 flex-1 truncate\b[^"]*">#{@long}/
    end
  end

  test "the sources exist" do
    assert length(@sources) > 10
  end

  for {pattern, why} <- @rules do
    test "no source breaks the rule: #{why}" do
      offences =
        for file <- @sources,
            {line, n} <- file |> File.read!() |> String.split("\n") |> Enum.with_index(1),
            Regex.match?(unquote(Macro.escape(pattern)), line),
            do: "#{file}:#{n}: #{String.trim(line)}"

      assert offences == [], unquote(why) <> "\n" <> Enum.join(offences, "\n")
    end
  end
end
