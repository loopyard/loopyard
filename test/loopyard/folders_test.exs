defmodule Loopyard.FoldersTest do
  use ExUnit.Case, async: true

  alias Loopyard.Folders

  setup do
    dir = Path.join(System.tmp_dir!(), "loopyard-folders-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(dir) end)

    for {name, age} <- [{"apps", 300}, {"Projects", 10}, {"photos", 200}, {".hidden", 1}] do
      path = Path.join(dir, name)
      File.mkdir_p!(path)
      File.touch!(path, System.os_time(:second) - age)
    end

    File.write!(Path.join(dir, "notes.txt"), "a file, not a folder")
    {:ok, dir: dir}
  end

  test "folders only, the most recently changed first", %{dir: dir} do
    assert Folders.suggest(dir <> "/") |> Enum.map(&Path.basename/1) ==
             ["Projects", "photos", "apps"]
  end

  test "what has been typed narrows them, whatever its case", %{dir: dir} do
    assert Folders.suggest(Path.join(dir, "p")) |> Enum.map(&Path.basename/1) ==
             ["Projects", "photos"]
  end

  test "a folder that is not there suggests nothing", %{dir: dir} do
    assert Folders.suggest(Path.join(dir, "nowhere/else")) == []
  end
end
