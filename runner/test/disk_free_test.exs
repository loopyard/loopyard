defmodule LoopyardRunner.DiskFreeTest do
  use ExUnit.Case, async: true

  alias LoopyardRunner.OS

  test "what macOS clears by itself counts as free, never past the disk nor under df's" do
    df = %{"disk_total_kb" => 1_000, "disk_free_kb" => 95}

    assert OS.with_purgeable(df, 500) ==
             %{"disk_total_kb" => 1_000, "disk_free_kb" => 500, "disk_now_kb" => 95}

    assert OS.with_purgeable(df, 50)["disk_free_kb"] == 95
    assert OS.with_purgeable(df, 5_000)["disk_free_kb"] == 1_000
    # Not a Mac, or it would not say.
    assert OS.with_purgeable(df, nil) == df
    assert OS.with_purgeable(df, 0) == df
    assert OS.with_purgeable(%{}, 500) == %{}
  end

  test "this machine's own figure" do
    disk = OS.disk()
    assert disk["disk_free_kb"] in 1..disk["disk_total_kb"]

    if :os.type() == {:unix, :darwin},
      do: assert(disk["disk_free_kb"] >= disk["disk_now_kb"])
  end
end
