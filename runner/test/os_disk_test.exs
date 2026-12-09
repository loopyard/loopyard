defmodule LoopyardRunner.OSDiskTest do
  use ExUnit.Case, async: true
  alias LoopyardRunner.OS

  test "df's answer is read as the disk's size and what is free" do
    text = """
    Filesystem     1024-blocks      Used Available Capacity  Mounted on
    /dev/disk3s5    1942700360 1870000000  57700000    98%    /System/Volumes/Data
    """

    assert OS.df(text) == %{"disk_total_kb" => 1_942_700_360, "disk_free_kb" => 57_700_000}
    assert OS.df("nonsense") == %{}
  end

  test "this machine's disk is read" do
    assert %{"disk_total_kb" => total, "disk_free_kb" => free} = OS.disk()
    assert total > 0 and free >= 0
  end
end
