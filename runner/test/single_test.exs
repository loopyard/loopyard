defmodule LoopyardRunner.SingleTest do
  use ExUnit.Case, async: true

  alias LoopyardRunner.Single

  # Socket paths are short on purpose: the OS limits them to about 100 bytes.
  setup do
    path = Path.join("/tmp", "lyr-#{System.unique_integer([:positive])}.sock")
    on_exit(fn -> File.rm(path) end)
    {:ok, path: path}
  end

  test "the first runner takes the directory; a second finds it taken", %{path: path} do
    assert {:ok, socket} = Single.claim(path)
    assert :taken = Single.claim(path)
    assert :taken = Single.claim(path)
    :gen_tcp.close(socket)
  end

  test "what a dead runner left behind does not keep the next one out", %{path: path} do
    {:ok, socket} = Single.claim(path)
    :gen_tcp.close(socket)
    assert File.exists?(path)
    assert {:ok, again} = Single.claim(path)
    :gen_tcp.close(again)
  end
end
