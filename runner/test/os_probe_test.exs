defmodule LoopyardRunner.OS.ProbeTest do
  use ExUnit.Case, async: true
  alias LoopyardRunner.OS
  alias LoopyardRunner.OS.Probe

  test "a probe preserves arguments, environment and exit status without leaking its output" do
    assert {:ok, {"a value:word", 3}} =
             Probe.run(
               "/bin/sh",
               ["-c", ~S(printf '%s:%s' "$1" "$MESSAGE"; exit 3), "sh", "a value"],
               2_000,
               [{"MESSAGE", "word"}]
             )

    assert :error = Probe.run("/missing-runtime/ps", [], 2_000)
    refute_received {_, {:data, _}}
  end

  @tag :tmp_dir
  test "a timed out or failed ps cannot grant ownership or report that a process died", %{
    tmp_dir: tmp
  } do
    command = Path.join(tmp, "partial ps")
    on_exit(fn -> File.rm(command) end)

    for {action, timeout} <- [{"exit 1", 2_000}, {"exec /bin/sleep 20", 500}] do
      File.write!(command, """
      #!/bin/sh
      printf '100 1 S\\n200 100 S\\n'
      #{action}
      """)

      File.chmod!(command, 0o700)
      snapshot = OS.tree_snapshot(command, timeout)
      assert snapshot == :unavailable
      assert OS.branch(snapshot, 100, []) == :unavailable
      assert OS.branch(snapshot, 300, []) == :unavailable
      assert OS.remaining(snapshot, 100, [200]) == []
    end
  end

  @tag :tmp_dir
  test "a complete snapshot still proves a live branch and distinguishes zombies", %{tmp_dir: tmp} do
    command = Path.join(tmp, "complete ps")
    on_exit(fn -> File.rm(command) end)
    File.write!(command, "#!/bin/sh\nprintf '100 1 S\\n200 100 S\\n300 100 Z\\n'\n")
    File.chmod!(command, 0o700)
    snapshot = OS.tree_snapshot(command)
    assert OS.branch(snapshot, 100, []) == {:running, [200]}
    assert OS.branch(snapshot, 300, []) == :gone
  end
end
