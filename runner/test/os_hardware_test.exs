defmodule LoopyardRunner.OSHardwareTest do
  use ExUnit.Case, async: true
  alias LoopyardRunner.OS

  test "what the system says the machine is, read" do
    assert OS.boottime("{ sec = 1796693343, usec = 878662 } Mon Dec  7 17:29:03 2026") ==
             1_796_693_343

    assert OS.boottime("nonsense") == nil

    assert OS.cpuinfo_model("processor\t: 0\nmodel name\t: AMD EPYC 7763 64-Core Processor\n") ==
             "AMD EPYC 7763 64-Core Processor"

    assert OS.os_release(~s|NAME="Ubuntu"\nPRETTY_NAME="Ubuntu 24.04.1 LTS"\nID=ubuntu|) ==
             "Ubuntu 24.04.1 LTS"
  end

  test "this machine says when it started and what system it runs" do
    hardware = OS.hardware()
    assert is_integer(hardware["booted_at"])
    assert hardware["booted_at"] < System.system_time(:second)
    assert is_binary(hardware["system"])
  end
end
