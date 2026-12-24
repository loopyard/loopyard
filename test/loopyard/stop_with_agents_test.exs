defmodule Loopyard.StopWithAgentsTest do
  # `loopyard server stop --agents` says this machine's agents have
  # stopped. Their processes are held by keepers, which outlive the runner
  # by design: found in a real run, where three real agents ran on after
  # those words. A real keeper here, in a folder of its own.
  use ExUnit.Case, async: true

  alias LoopyardRunner.Keeper

  defp alive?(pid),
    do: match?({_, 0}, System.cmd("kill", ["-0", Integer.to_string(pid)], stderr_to_stdout: true))

  test "the processes this server's runner left with their keepers are ended" do
    state_dir = Path.join("/tmp", "ly-stop-#{System.unique_integer([:positive])}")
    File.mkdir_p!(state_dir)
    {:ok, keep} = Keeper.dir(state_dir)

    on_exit(fn ->
      Keeper.end_all(keep)
      File.rm_rf(state_dir)
    end)

    spec = %{
      exe: "/bin/cat",
      args: [],
      cwd: state_dir,
      stderr: Path.join(state_dir, "err"),
      env: %{}
    }

    started =
      for key <- ["one", "two"] do
        {:ok, _socket, keeper, child} = Keeper.start_pipes(keep, key, %{"id" => key}, spec)
        {keeper, child}
      end

    assert Enum.all?(started, fn {keeper, child} -> alive?(keeper) and alive?(child) end)
    assert Loopyard.LocalRunner.end_kept(state_dir) == 2

    for _ <- 1..50,
        Enum.any?(started, fn {k, c} -> alive?(k) or alive?(c) end),
        do: Process.sleep(100)

    refute Enum.any?(started, fn {keeper, child} -> alive?(keeper) or alive?(child) end)
    assert Keeper.list(keep) == []
    # Nothing there, or no folder at all: nothing to end.
    assert Loopyard.LocalRunner.end_kept(state_dir) == 0
    assert Loopyard.LocalRunner.end_kept(Path.join(state_dir, "never")) == 0
  end
end
