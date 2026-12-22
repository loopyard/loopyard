defmodule Loopyard.RunnerLinkAddressesTest do
  # What the server tells runners its machine link is at
  # (`Loopyard.RunnerLink.addresses/3`): only where it listens.
  use ExUnit.Case, async: true

  alias Loopyard.RunnerLink

  defp ifs do
    fn ->
      {:ok,
       [
         {~c"lo0",
          [
            flags: [:up, :loopback, :running],
            addr: {127, 0, 0, 1},
            addr: {0, 0, 0, 0, 0, 0, 0, 1}
          ]},
         {~c"utun4", [flags: [:up, :pointtopoint], addr: {100, 101, 7, 8}]},
         {~c"en0",
          [flags: [:up, :broadcast], addr: {10, 0, 1, 77}, addr: {0xFE80, 0, 0, 0, 0, 0, 0, 1}]},
         {~c"en1", [flags: [:up, :broadcast], addr: {10, 0, 1, 196}]},
         {~c"en5", [flags: [:broadcast], addr: {192, 168, 2, 9}]}
       ]}
    end
  end

  test "listening on every address: each of this machine's, LAN first, none on loopback or down" do
    assert RunnerLink.addresses({0, 0, 0, 0}, 4042, ifs()) ==
             ["10.0.1.77:4042", "10.0.1.196:4042", "100.101.7.8:4042"]

    assert RunnerLink.addresses({0, 0, 0, 0, 0, 0, 0, 0}, 4042, ifs()) ==
             ["10.0.1.77:4042", "10.0.1.196:4042", "100.101.7.8:4042"]
  end

  test "bound to one address: that one only; on loopback or not listening: none" do
    assert RunnerLink.addresses({10, 0, 1, 196}, 4042, ifs()) == ["10.0.1.196:4042"]
    assert RunnerLink.addresses({0xFD00, 0, 0, 0, 0, 0, 0, 7}, 4042, ifs()) == ["[fd00::7]:4042"]
    assert RunnerLink.addresses({127, 0, 0, 1}, 4042, ifs()) == []
    assert RunnerLink.addresses({0, 0, 0, 0, 0, 0, 0, 1}, 4042, ifs()) == []
    assert RunnerLink.addresses(nil, nil, ifs()) == []
    assert RunnerLink.addresses({0, 0, 0, 0}, 4042, fn -> {:error, :enotsup} end) == []
  end

  test "bounded" do
    many = fn ->
      {:ok, [{~c"en0", [flags: [:up]] ++ for(n <- 1..30, do: {:addr, {10, 0, 0, n}})}]}
    end

    assert length(RunnerLink.addresses({0, 0, 0, 0}, 4042, many)) == 8
  end
end
