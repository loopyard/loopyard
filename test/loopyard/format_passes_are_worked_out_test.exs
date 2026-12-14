defmodule Loopyard.Format.PassesAreWorkedOutTest do
  use ExUnit.Case, async: true

  alias Loopyard.Format.PassesAreWorkedOut

  setup do
    home = Path.join(System.tmp_dir!(), "ly-format-passes-#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    on_exit(fn -> File.rm_rf(home) end)
    %{home: home}
  end

  test "what was kept of passes and the password is removed, and nothing else", %{home: home} do
    File.mkdir_p!(Path.join(home, "passes"))
    File.write!(Path.join([home, "passes", "abc.json"]), "{}")
    File.write!(Path.join(home, "password"), "hunter2")
    File.mkdir_p!(Path.join(home, "people"))
    File.write!(Path.join([home, "people", "p.json"]), "{}")

    assert PassesAreWorkedOut.run(home) == :ok
    refute File.exists?(Path.join(home, "passes"))
    refute File.exists?(Path.join(home, "password"))
    assert File.exists?(Path.join([home, "people", "p.json"]))
  end

  test "a home that never had either is left as it is, and it can run again", %{home: home} do
    assert PassesAreWorkedOut.run(home) == :ok
    assert PassesAreWorkedOut.run(home) == :ok
  end
end
