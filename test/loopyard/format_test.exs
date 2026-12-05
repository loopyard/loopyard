defmodule Loopyard.FormatTest do
  use ExUnit.Case, async: true

  alias Loopyard.Format

  setup do
    home = Path.join(System.tmp_dir!(), "ly-format-" <> Loopyard.new_id())
    File.mkdir_p!(home)
    on_exit(fn -> File.rm_rf!(home) end)
    %{home: home}
  end

  defp touch(name), do: fn home -> File.write!(Path.join(home, name), "") end

  test "a home with no number is format 1, and is stamped", %{home: home} do
    assert Format.of(home) == 1
    assert Format.upgrade(home, []) == :ok
    assert File.read!(Path.join(home, "format")) == "1\n"
  end

  test "an older home runs only the steps it has not had, in order", %{home: home} do
    steps = [touch("two"), touch("three"), touch("four")]
    File.write!(Path.join(home, "format"), "2\n")

    assert Format.upgrade(home, steps) == :ok
    refute File.exists?(Path.join(home, "two"))
    assert File.exists?(Path.join(home, "three"))
    assert File.exists?(Path.join(home, "four"))
    assert Format.of(home) == 4
  end

  test "a step that fails stops there and keeps the number it reached", %{home: home} do
    steps = [touch("two"), fn _ -> {:error, "The disk is full."} end, touch("four")]

    assert {:error, text} = Format.upgrade(home, steps)
    assert text =~ "format 3" and text =~ "The disk is full."
    assert Format.of(home) == 2
    refute File.exists?(Path.join(home, "four"))
  end

  test "a home from a newer build is refused and left alone", %{home: home} do
    File.write!(Path.join(home, "format"), "9\n")

    assert {:error, text} = Format.upgrade(home, [touch("two")])
    assert text =~ "newer Loopyard"
    assert Format.of(home) == 9
    refute File.exists?(Path.join(home, "two"))
  end

  test "this build's steps leave a new home at its own format", %{home: home} do
    assert Format.upgrade(home) == :ok
    assert Format.of(home) == Format.current()
  end
end
