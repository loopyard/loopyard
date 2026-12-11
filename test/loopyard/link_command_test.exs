defmodule Loopyard.LinkCommandTest do
  # Changes LOOPYARD_EXE, which the whole VM shares: not alongside others.
  use ExUnit.Case, async: false

  test "the sign-in link command is this program and this home, ready to paste" do
    was = System.get_env("LOOPYARD_EXE")

    on_exit(fn ->
      if was, do: System.put_env("LOOPYARD_EXE", was), else: System.delete_env("LOOPYARD_EXE")
    end)

    home = Loopyard.home()
    # A home of its own is named, as typed in a shell.
    System.delete_env("LOOPYARD_EXE")
    assert Loopyard.CLI.command("open") =~ ~r/\Aloopyard open --home \S+\z/

    # A program that is not `loopyard` on the PATH is named by its path.
    exe = Path.join(System.user_home!(), ".local/bin/loopyard-next")
    System.put_env("LOOPYARD_EXE", exe)

    assert String.starts_with?(
             Loopyard.CLI.command("open"),
             "~/.local/bin/loopyard-next open"
           )

    # A path with a space is quoted.
    System.put_env("LOOPYARD_EXE", "/Applications/Loop Yard/loopyard")

    assert String.starts_with?(
             Loopyard.CLI.command("open"),
             "'/Applications/Loop Yard/loopyard' open"
           )

    # And `server link` finds the port the server in this home wrote.
    File.write!(Path.join(home, "port"), "4050")
    on_exit(fn -> File.rm(Path.join(home, "port")) end)
    assert Loopyard.CLI.running_port() == 4050
  end
end
