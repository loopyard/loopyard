defmodule LoopyardRunner.OSPathTest do
  # Changes the environment: not async.
  use ExUnit.Case, async: false

  alias LoopyardRunner.OS

  setup do
    path = System.get_env("PATH")
    build = System.get_env("LOOPYARD_BUILD")

    on_exit(fn ->
      System.put_env("PATH", path)

      if build,
        do: System.put_env("LOOPYARD_BUILD", build),
        else: System.delete_env("LOOPYARD_BUILD")
    end)

    root = to_string(:code.root_dir())

    System.put_env(
      "PATH",
      Enum.join([root <> "/erts-1.2.3/bin", root <> "/bin", "/usr/bin"], ":")
    )

    {:ok, root: root}
  end

  test "the packed program's own Erlang is not on the PATH an agent gets", %{root: root} do
    System.put_env("LOOPYARD_BUILD", "2.0.0-test")
    entries = String.split(OS.path(), ":")

    refute Enum.any?(entries, &String.starts_with?(&1, root))
    assert "/usr/bin" in entries
    assert "/opt/homebrew/bin" in entries
  end

  test "from a checkout the machine's own Erlang stays", %{root: root} do
    System.delete_env("LOOPYARD_BUILD")
    assert (root <> "/bin") in String.split(OS.path(), ":")
  end
end
