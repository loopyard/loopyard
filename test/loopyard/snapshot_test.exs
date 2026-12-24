defmodule Loopyard.SnapshotTest do
  # The home's files through migrate steps that say what they touch: kept
  # before, restored when the new code does not prove itself, and right
  # after a crash at any point.
  use ExUnit.Case, async: true

  alias Loopyard.{Format, Snapshot}

  defmodule Loud do
    # Format 1 to 2: a.txt is shouted, and a file is added.
    def touches, do: ["a.txt", "more"]

    def run(home) do
      File.write!(Path.join(home, "a.txt"), String.upcase(File.read!(Path.join(home, "a.txt"))))
      File.mkdir_p!(Path.join(home, "more"))
      File.write!(Path.join(home, "more/new"), "new")
      :ok
    end
  end

  # The runner's folder is in the home of a server with a machine of its
  # own. Its formats are the boot layer's (`Keel.State`), never a server's.
  test "no migrate step of the server touches a machine's files" do
    {:ok, modules} = :application.get_key(:loopyard, :modules)
    steps = for m <- modules, match?(["Loopyard", "Format", _], Module.split(m)), do: m
    assert steps != []

    for step <- steps,
        Code.ensure_loaded?(step) and function_exported?(step, :touches, 0),
        path <- step.touches() do
      first = path |> Path.split() |> hd()
      refute first == "runner" or first =~ ~r/[*?\[{]/, "#{inspect(step)} touches #{path}"
    end
  end

  defmodule Undoes do
    defdelegate touches, to: Loud
    defdelegate run(home), to: Loud

    def undo(home) do
      File.write!(Path.join(home, "a.txt"), String.downcase(File.read!(Path.join(home, "a.txt"))))
      File.rm_rf!(Path.join(home, "more"))
      :ok
    end
  end

  defmodule Fails do
    def touches, do: ["b.txt"]

    def run(home) do
      File.write!(Path.join(home, "b.txt"), "half")
      raise "no more"
    end
  end

  setup do
    home = Path.join(System.tmp_dir!(), "snapshot-#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    on_exit(fn -> File.rm_rf!(home) end)
    File.write!(Path.join(home, "a.txt"), "quiet")
    File.write!(Path.join(home, "b.txt"), "whole")
    File.chmod!(Path.join(home, "a.txt"), 0o600)
    {:ok, home: home}
  end

  defp read(home, file), do: File.read!(Path.join(home, file))
  defp state(home), do: Snapshot.read(home)["state"]

  test "on trial until it is good; then back is still possible", %{home: home} do
    assert Format.upgrade(home, [&Loud.run/1]) == :ok
    assert {read(home, "a.txt"), Format.of(home), state(home)} == {"QUIET", 2, "trying"}
    assert Format.good(home) == :ok
    assert state(home) == "good"

    assert Format.back(home, [&Loud.run/1]) == {:ok, :restored}
    assert {read(home, "a.txt"), Format.of(home), state(home)} == {"quiet", 1, "restored"}
    # When, so a page can tell this undo from an older one.
    assert (System.os_time(:second) - Loopyard.Snapshot.read(home)["marked"]) in 0..60
    refute File.exists?(Path.join(home, "more/new"))
    # What the newer code had is not thrown away.
    assert read(home, "snapshot/after/a.txt") == "QUIET"
    assert File.stat!(Path.join(home, "a.txt")).mode |> Bitwise.band(0o777) == 0o600
    assert Format.back(home, [&Loud.run/1]) == {:ok, :nothing}
  end

  test "a step with an undo goes back on what the home holds by then", %{home: home} do
    assert Format.upgrade(home, [&Undoes.run/1]) == :ok
    File.write!(Path.join(home, "a.txt"), "SINCE")
    assert Format.back(home, [&Undoes.run/1]) == {:ok, :undone}
    assert {read(home, "a.txt"), Format.of(home)} == {"since", 1}
  end

  test "a step that fails leaves the home as it was, the ones before it too", %{home: home} do
    assert {:error, text} = Format.upgrade(home, [&Loud.run/1, &Fails.run/1])
    assert text =~ "no more"

    assert {read(home, "a.txt"), read(home, "b.txt"), Format.of(home)} == {"quiet", "whole", 1}
    refute File.exists?(Path.join(home, "more/new"))
  end

  test "a crash part way: restored, and run again from the start", %{home: home} do
    :ok = Snapshot.take(home, ["format" | Loud.touches()], %{"from" => 1, "to" => 2})
    File.write!(Path.join(home, "a.txt"), "HAL")
    assert state(home) == "migrating"
    assert Format.upgrade(home, [&Loud.run/1]) == :ok
    assert read(home, "a.txt") == "QUIET"
    assert state(home) == "trying"
    # Started once more: nothing left to do.
    assert Format.upgrade(home, [&Loud.run/1]) == :ok
    assert read(home, "a.txt") == "QUIET"
  end

  test "a crash while the snapshot itself is taken leaves the home alone", %{home: home} do
    File.mkdir_p!(Path.join(home, "snapshot.part/files"))
    File.write!(Path.join(home, "snapshot.part/files/a.txt"), "ha")
    assert Snapshot.read(home) == nil
    assert Format.upgrade(home, [&Loud.run/1]) == :ok
    assert read(home, "snapshot/files/a.txt") == "quiet"
  end

  test "the build before, finding a home a newer one was trying, restores it", %{home: home} do
    assert Format.upgrade(home, [&Loud.run/1]) == :ok
    assert Format.upgrade(home, []) == :ok
    assert {read(home, "a.txt"), Format.of(home)} == {"quiet", 1}
  end

  test "but not once it was good: that is refused, as ever", %{home: home} do
    assert Format.upgrade(home, [&Loud.run/1]) == :ok
    Format.good(home)
    assert {:error, text} = Format.upgrade(home, [])
    assert text =~ "newer Loopyard"
    assert read(home, "a.txt") == "QUIET"
  end

  test "too much to copy: nothing is touched", %{home: home} do
    assert {:error, text} = Snapshot.take(home, ["a.txt"], %{}, 3)
    assert text =~ "too many to keep a copy of"
    assert Snapshot.read(home) == nil
  end
end
