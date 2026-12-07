defmodule LoopyardRunner.FilesTest do
  use ExUnit.Case, async: false

  alias LoopyardRunner.Files

  setup do
    was = Application.get_env(:loopyard_runner, :state_dir)
    dir = Path.join(System.tmp_dir!(), "ly-files-#{System.unique_integer([:positive])}")
    Application.put_env(:loopyard_runner, :state_dir, dir)

    on_exit(fn ->
      File.rm_rf(dir)

      if was,
        do: Application.put_env(:loopyard_runner, :state_dir, was),
        else: Application.delete_env(:loopyard_runner, :state_dir)
    end)

    %{dir: dir}
  end

  test "a file is kept under its owner and name, and removed by name or all at once", %{dir: dir} do
    assert :ok = Files.home("abc123")
    assert File.dir?(Path.join(dir, "files/abc123"))

    assert :ok = Files.put("abc123", "photo one.jpg", "bytes")
    assert :ok = Files.put("abc123", "notes.txt", "words")
    assert File.read!(Path.join(dir, "files/abc123/photo one.jpg")) == "bytes"

    assert :ok = Files.drop("abc123", "notes.txt")
    assert File.ls!(Path.join(dir, "files/abc123")) == ["photo one.jpg"]

    assert :ok = Files.drop("abc123", nil)
    refute File.exists?(Path.join(dir, "files/abc123"))
  end

  test "nothing is written or removed outside the folder", %{dir: dir} do
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "token"), "secret")

    for {owner, name} <- [
          {"..", "a"},
          {"a/b", "a"},
          {"", "a"},
          {"abc", "../token"},
          {"abc", "a/b"},
          {"abc", ".."},
          {"abc", ".hidden"},
          {"abc", ""}
        ] do
      assert Files.put(owner, name, "x") != :ok
      assert Files.drop(owner, name) != :ok
    end

    assert Files.drop("..", nil) != :ok
    assert File.read!(Path.join(dir, "token")) == "secret"
  end
end
