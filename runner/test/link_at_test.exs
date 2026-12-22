defmodule LoopyardRunner.LinkAtTest do
  # The machine link's addresses a runner keeps (`LoopyardRunner.LinkAt`):
  # in its folder, in order, bounded, read back as they were kept.
  use ExUnit.Case, async: false

  alias LoopyardRunner.LinkAt

  setup do
    dir = Path.join(System.tmp_dir!(), "link-at-#{System.unique_integer([:positive])}")
    was = Application.get_env(:loopyard_runner, :state_dir)
    Application.put_env(:loopyard_runner, :state_dir, dir)

    on_exit(fn ->
      Application.put_env(:loopyard_runner, :state_dir, was)
      File.rm_rf(dir)
    end)

    {:ok, dir: dir}
  end

  test "kept in order, and read back the same after a start", %{dir: dir} do
    assert LinkAt.kept() == []

    :ok = LinkAt.keep([{"10.0.1.196", 4042}, {"10.0.1.77", 4042}, {"fe80::1", 4042}])

    assert File.read!(Path.join(dir, "links")) ==
             "10.0.1.196:4042\n10.0.1.77:4042\n[fe80::1]:4042\n"

    assert LinkAt.kept() == [{"10.0.1.196", 4042}, {"10.0.1.77", 4042}, {"fe80::1", 4042}]

    :ok = LinkAt.keep([])
    assert LinkAt.kept() == []
    refute File.exists?(Path.join(dir, "links"))
  end

  test "what the server says is read in its order, without the unreadable or the same twice" do
    assert LinkAt.parse(["10.0.1.77:4042", "nonsense", "10.0.1.77:4042", "mac.local:4042", 7]) ==
             [{"10.0.1.77", 4042}, {"mac.local", 4042}]
  end

  test "bounded: a long list keeps its first few" do
    many = for n <- 1..40, do: "10.0.0.#{n}:4042"
    parsed = LinkAt.parse(many)
    assert length(parsed) == LinkAt.most() + 1
    :ok = LinkAt.keep(Enum.map(1..40, &{"10.0.0.#{&1}", 4042}))
    assert LinkAt.kept() == parsed
  end

  test "a file that is not one it wrote is read as nothing it cannot use", %{dir: dir} do
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "links"), "garbage\n10.0.1.77:4042\n")
    assert LinkAt.kept() == [{"10.0.1.77", 4042}]
    File.write!(Path.join(dir, "links"), :binary.copy("10.0.1.77:4042\n", 400))
    assert LinkAt.kept() == []
  end
end
