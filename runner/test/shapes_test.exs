defmodule Loopyard.Wire.ShapesTest do
  use ExUnit.Case, async: true

  alias Loopyard.Wire.Shapes

  test "a runner's hello is its machine, and perhaps its run and rejoin, nothing else" do
    assert Shapes.hello?(%{machine: "mac"})
    assert Shapes.hello?(%{machine: "mac", run: "abc", rejoin: true})
    assert Shapes.hello?(%{machine: "mac", run: nil, rejoin: nil})

    refute Shapes.hello?(%{})
    refute Shapes.hello?(%{machine: :binary.copy("a", 257)})
    refute Shapes.hello?(%{machine: <<0xC3>>})
    refute Shapes.hello?(%{machine: "mac", run: :binary.copy("a", 65)})
    refute Shapes.hello?(%{machine: "mac", run: 1})
    refute Shapes.hello?(%{machine: "mac", rejoin: "yes"})
    refute Shapes.hello?(%{machine: "mac", other: 1})
    refute Shapes.hello?(%{"machine" => "mac"})
    refute Shapes.hello?(machine: "mac")
  end

  test "plain data is what JSON holds, bounded" do
    assert Shapes.plain?(%{"load" => [0.5, 1, nil, true], "os" => %{"name" => "darwin"}})

    refute Shapes.plain?(%{os: "darwin"})
    refute Shapes.plain?(%{"os" => :darwin})
    refute Shapes.plain?(%{"os" => <<0xC3>>})
    refute Shapes.plain?({"a", "b"})
    refute Shapes.plain?(Bitwise.bsl(1, 63))
    refute Shapes.plain?(Enum.to_list(1..10_000))
    refute Shapes.plain?(Enum.reduce(1..17, 1, fn _, inner -> [inner] end))
    refute Shapes.plain?(["a" | "b"])
  end
end
