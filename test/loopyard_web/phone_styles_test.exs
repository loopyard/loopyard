defmodule LoopyardWeb.PhoneStylesTest do
  # Tailwind makes no max-* variants once a screen is `raw`, and drops the
  # classes that use one without failing: each has to be written out.
  use ExUnit.Case, async: true

  test "every max-* class used has its width written out in the Tailwind config" do
    config = File.read!("assets/tailwind.config.js")

    used =
      for file <- Path.wildcard("lib/loopyard_web/**/*.*ex"),
          [_, variant] <- Regex.scan(~r/\b(max-(?:sm|md|lg|xl|2xl|wide)):/, File.read!(file)),
          uniq: true,
          do: variant

    assert "max-md" in used
    for variant <- used, do: assert(config =~ "'#{variant}': { raw:", variant)
  end
end
