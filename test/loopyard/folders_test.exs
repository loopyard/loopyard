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

  test "a few letters find a folder anywhere under the home folder, its own name first", %{
    dir: dir
  } do
    for path <- [
          "Projects/shop",
          "Projects/shop/web",
          "apps/workshop",
          "Projects/node_modules/shop"
        ],
        do: File.mkdir_p!(Path.join(dir, path))

    assert Folders.search("shop", dir) |> Enum.map(&Path.relative_to(&1, "~")) ==
             ["Projects/shop", "apps/workshop", "Projects/shop/web"]

    # Every word has to be somewhere in the path.
    assert Folders.search("pro web", dir) |> Enum.map(&Path.relative_to(&1, "~")) ==
             ["Projects/shop/web"]

    # What is inside a project (a git checkout) is left out: an agent starts at its top.
    File.mkdir_p!(Path.join(dir, "apps/workshop/.git"))
    File.mkdir_p!(Path.join(dir, "apps/workshop/shop-assets"))
    :persistent_term.erase({Folders, dir})

    assert Folders.search("shop", dir) |> Enum.map(&Path.relative_to(&1, "~")) ==
             ["Projects/shop", "apps/workshop", "Projects/shop/web"]

    assert Folders.search("nothing-like-this", dir) == []
  end

  test "the folders inside one, by name, without the hidden ones", %{dir: dir} do
    assert Folders.inside(dir) == ["apps", "photos", "Projects"]
  end

  test "limited to a machine's roots, only folders inside them or on the way to them are offered",
       %{dir: dir} do
    for path <- ["Projects/shop", "Projects/shop/web", "apps/workshop"],
        do: File.mkdir_p!(Path.join(dir, path))

    roots = [LoopyardRunner.Roots.real(Path.join(dir, "Projects"))]

    assert Folders.search("shop", dir, roots) |> Enum.map(&Path.relative_to(&1, "~")) ==
             ["Projects/shop", "Projects/shop/web"]

    assert Folders.search(dir <> "/", dir, roots) |> Enum.map(&Path.basename/1) == ["Projects"]
    assert Folders.search("", dir, roots) == Enum.map(roots, &Folders.tilde(&1, dir))
    assert Folders.inside(dir, roots) == ["Projects"]
    assert Folders.inside(Path.join(dir, "Projects"), roots) == ["shop"]
    assert Folders.inside(Path.join(dir, "apps"), roots) == []

    # Nil roots are unknown, and limit nothing.
    assert Folders.inside(dir, nil) == ["apps", "photos", "Projects"]
    assert length(Folders.search("shop", dir, nil)) == 3
  end

  test "a root outside the home folder is searched too", %{dir: dir} do
    other = dir <> "-elsewhere"
    File.mkdir_p!(Path.join(other, "shop-server"))
    on_exit(fn -> File.rm_rf(other) end)
    root = LoopyardRunner.Roots.real(other)

    assert Folders.search("shop", dir, [root]) == [Path.join(root, "shop-server")]
  end

  test "a folder that is not there suggests nothing", %{dir: dir} do
    assert Folders.suggest(Path.join(dir, "nowhere/else")) == []
  end
end
