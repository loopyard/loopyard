defmodule LoopyardRunner.FetchUnreachedTest do
  use ExUnit.Case, async: true

  alias LoopyardRunner.Fetch

  test "a refused connection names the address and nothing more" do
    text = Fetch.unreached("10.0.0.5", 4040, %Mint.TransportError{reason: :econnrefused})
    assert text =~ "Cannot reach the server: "
    assert text =~ "(10.0.0.5:4040)"
    refute text =~ "Local Network"
  end

  test "an unreachable host on a Mac points at the Local Network setting" do
    text = Fetch.unreached("10.0.0.5", 4040, %Mint.TransportError{reason: :ehostunreach})
    assert text =~ "(10.0.0.5:4040)"

    if match?({:unix, :darwin}, :os.type()) do
      assert text =~ "Privacy & Security, Local Network"
    end
  end
end
