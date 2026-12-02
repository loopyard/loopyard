defmodule LoopyardRunner.PeekTest do
  use ExUnit.Case, async: true

  alias LoopyardRunner.Peek

  setup do
    dir = Path.join(System.tmp_dir!(), "peek-#{System.unique_integer([:positive])}/tasks")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(Path.dirname(dir)) end)
    {:ok, dir: dir}
  end

  test "the end of a task's output file is read", %{dir: dir} do
    path = Path.join(dir, "b1.output")
    File.write!(path, "one\ntwo\n")
    assert Peek.tail(path) == "one\ntwo\n"
  end

  test "a long file gives only its last part, from the start of a line", %{dir: dir} do
    path = Path.join(dir, "b2.output")
    File.write!(path, Enum.map_join(1..20_000, "\n", &"line #{&1}"))
    tail = Peek.tail(path)
    assert byte_size(tail) <= 32_000
    assert String.starts_with?(tail, "line ")
    assert String.ends_with?(tail, "line 20000")
  end

  test "bytes that are not text come back as text all the same", %{dir: dir} do
    path = Path.join(dir, "b3.output")
    File.write!(path, <<"ok ", 0xFF, 0xFE, " done">>)
    assert String.valid?(Peek.tail(path))
  end

  test "nothing else is read: another name, another folder, a link, a way up", %{dir: dir} do
    secret = Path.join(Path.dirname(dir), "secret.txt")
    File.write!(secret, "not for anyone")

    assert Peek.tail(secret) == nil
    assert Peek.tail("/etc/hosts") == nil
    assert Peek.tail("/etc/tasks/../hosts") == nil
    assert Peek.tail(Path.join(dir, "../tasks/../secret.txt")) == nil
    assert Peek.tail("tasks/b1.output") == nil
    assert Peek.tail(Path.join(dir, "missing.output")) == nil

    # A file with the right name that is really a link to something else.
    link = Path.join(dir, "b4.output")
    File.ln_s!(secret, link)
    assert Peek.tail(link) == nil

    # A folder with the right name.
    File.mkdir_p!(Path.join(dir, "b5.output"))
    assert Peek.tail(Path.join(dir, "b5.output")) == nil
  end
end
