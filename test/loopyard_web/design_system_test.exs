defmodule LoopyardWeb.DesignSystemTest do
  # The rules of the type, held by the build rather than by review (see
  # .claude/skills/ui-build): five sizes, two weights, one breakpoint, and
  # mono only through `.literal`, the voice of machine text.
  use ExUnit.Case, async: true

  @sources Path.wildcard("lib/loopyard_web/**/*.{ex,heex}")

  @rules [
    {~r/\bfont-(thin|extralight|light|normal|medium|bold|extrabold|black)\b/,
     "two weights only: regular (no class) and font-semibold"},
    {~r/\btext-(xs|sm|base|lg|[2-9]?xl)\b/,
     "a raw size: use text-meta, text-body, text-lead, text-title or text-hero"},
    {~r/\btext-\[[\d.]+(px|rem|em)\]/, "a raw size in brackets: use one of the five tokens"},
    {~r/\b(sm|md|lg|xl|2xl|wide):text-(meta|body|lead|title|hero)\b/,
     "a responsive size flip: the scale shifts at one breakpoint, an element does not"},
    {~r/\bfont-mono\b/, "mono written by hand: machine text takes the `literal` class"}
  ]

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
