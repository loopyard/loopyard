defmodule LoopyardRunner.UsageTest do
  use ExUnit.Case, async: true

  alias LoopyardRunner.{OS, Usage}

  describe "reading ps" do
    test "times as macOS and Linux write them" do
      assert Usage.cpu_time("0:01.23") == 1.23
      assert Usage.cpu_time("125:03.40") == 125 * 60 + 3.4
      assert Usage.cpu_time("01:02:03") == 3723.0
      assert Usage.cpu_time("2-01:02:03") == 2 * 86_400 + 3723.0
      assert Usage.cpu_time("-") == nil
      assert Usage.cpu_time("") == nil
    end

    test "a table, without zombies or what is not a row" do
      text = """
          1     0  21184  17:49.66 Ss
        103     1   2240   0:00.44 R+
        104   103      0   0:00.00 Z
        105   103   5936   0:00.45 S
        PID  PPID    RSS      TIME STAT
      """

      assert Usage.parse_ps(text) == %{
               1 => {0, 21184, 1069.66},
               103 => {1, 2240, 0.44},
               105 => {103, 5936, 0.45}
             }
    end
  end

  describe "reading /proc" do
    # A name with a space and a parenthesis in it, as a process may give itself.
    @stat "4242 (we (ird) name) S 7 4242 4242 0 -1 4194560 500 0 0 0 250 50 0 0 20 0 3 0 " <>
            "1000 900000 1200 18446744073709551615 0 0 0 0 0 0 0 0 0"

    test "one process, its fields counted from the last parenthesis" do
      assert Usage.parse_stat(@stat, 100, 4) == {4242, {7, 4800, 3.0}}
    end

    test "a zombie or a short line is nothing" do
      assert Usage.parse_stat(String.replace(@stat, ") S ", ") Z "), 100, 4) == nil
      assert Usage.parse_stat("12 (x) S 1", 100, 4) == nil
    end

    test "memory from meminfo" do
      text = "MemTotal:       16000000 kB\nMemFree:  1000000 kB\nMemAvailable:    6000000 kB\n"

      assert OS.meminfo(text) == %{
               "mem_total_kb" => 16_000_000,
               "mem_used_kb" => 10_000_000,
               "mem_available_kb" => 6_000_000
             }
    end
  end

  describe "measuring between two looks" do
    # 10 is a tree of 10 > 11 > 12; 20 stands apart.
    @before {0,
             %{
               10 => {1, 1000, 10.0},
               11 => {10, 2000, 5.0},
               12 => {11, 3000, 1.0},
               20 => {1, 500, 100.0}
             }}

    test "a tree's CPU is the time its processes used over the time between" do
      # Ten seconds later: 10 used 1 s, 11 used 4 s, 12 ended, 13 is new with
      # 0.5 s, and 20 (not in the tree) used 9 s.
      now =
        {10_000,
         %{
           10 => {1, 1100, 11.0},
           11 => {10, 2100, 9.0},
           13 => {11, 400, 0.5},
           20 => {1, 500, 109.0}
         }}

      assert Usage.trees([10], now, @before) == %{
               10 => %{
                 "rss_kb" => 1100,
                 "tree_rss_kb" => 3600,
                 "tree_procs" => 3,
                 "tree_cpu" => 55.0
               }
             }

      assert Usage.machine_cpu(now, @before) == 145.0
    end

    test "without an earlier look there is memory but no CPU; a root not running is left out" do
      assert %{10 => %{"tree_cpu" => nil, "tree_rss_kb" => 6000}} =
               Usage.trees([10, 99], @before, nil)

      assert Usage.machine_cpu(@before, nil) == nil
    end

    test "an empty process sample neither reports idle nor charges lifetimes on recovery" do
      missing = {5_000, %{}}
      restored = {10_000, elem(@before, 1)}
      later = {15_000, Map.put(elem(@before, 1), 10, {1, 1000, 12.5})}

      assert Usage.machine_cpu(missing, @before) == nil
      assert Usage.machine_cpu(restored, missing) == nil

      assert %{10 => %{"tree_cpu" => nil, "tree_rss_kb" => 6000}} =
               Usage.trees([10], restored, missing)

      assert Usage.machine_cpu(later, restored) == 50.0
      assert %{10 => %{"tree_cpu" => 50.0}} = Usage.trees([10], later, restored)
    end

    test "a pid used again counts the new process's time alone" do
      now = {10_000, %{10 => {1, 1000, 2.0}}}
      assert %{10 => %{"tree_cpu" => 20.0}} = Usage.trees([10], now, @before)
    end
  end

  test "a busy process tree on this machine reads as busy" do
    # sh starts a child that spins; the root itself sleeps. Both end on their
    # own after a few seconds, so nothing is left spinning if the cleanup
    # below cannot find them.
    spin = "perl -e '$t = time + 4; 1 while time < $t' & sleep 4"
    port = Port.open({:spawn_executable, "/bin/sh"}, args: ["-c", spin])
    {:os_pid, root} = Port.info(port, :os_pid)

    try do
      Process.sleep(200)
      before = Usage.look()
      Process.sleep(1_000)
      now = Usage.look()

      assert %{^root => %{"tree_procs" => procs, "tree_cpu" => cpu, "tree_rss_kb" => rss}} =
               Usage.trees([root], now, before)

      assert procs >= 2
      # Most of a core on a quiet machine; a busy one shares it out.
      assert cpu > 20, "a spinning shell should read as busy, got #{cpu}"
      assert rss > 0
      assert Usage.machine_cpu(now, before) >= cpu
    after
      OS.signal("KILL", [root | OS.descendants(root)])
    end
  end
end
