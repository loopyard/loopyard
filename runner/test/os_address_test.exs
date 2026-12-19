defmodule LoopyardRunner.OSAddressTest do
  use ExUnit.Case, async: true

  alias LoopyardRunner.OS

  # A server with two addresses on one network, dialled at its second: the
  # page says the address the link left from, not the first in that network.
  test "the address said is the one a connection to that host leaves from" do
    {:ok, interfaces} = :inet.getifaddrs()

    own =
      for {_name, facts} <- interfaces,
          {:addr, {_, _, _, _} = ip} <- facts,
          do: ip |> :inet.ntoa() |> to_string()

    for ip <- own, do: assert(OS.address_towards(ip) == ip, ip)
    assert OS.address_towards("127.0.0.1") == "127.0.0.1"
    assert OS.address_towards("no-such-host.invalid") == nil
  end
end
