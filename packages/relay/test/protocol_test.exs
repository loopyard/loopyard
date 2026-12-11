defmodule Relay.ProtocolTest do
  use ExUnit.Case, async: true

  alias Relay.{Key, Protocol}

  test "a name is one DNS label" do
    assert Protocol.label?("brad")
    assert Protocol.label?("studio-2")
    refute Protocol.label?("Brad")
    refute Protocol.label?("-bad-")
    refute Protocol.label?("a.b")
    refute Protocol.label?(nil)
  end

  test "a claim binds the relay's challenge to the name, and only its key signs it" do
    dir = Path.join(System.tmp_dir!(), "relay-protocol-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf(dir) end)
    mine = Key.ensure!(Path.join(dir, "mine"), "Mine")
    other = Key.ensure!(Path.join(dir, "other"), "Other")
    nonce = :crypto.strong_rand_bytes(32)

    signature = Key.sign(Protocol.claim(nonce, "brad"), mine.key)
    assert Key.signed?(Protocol.claim(nonce, "brad"), signature, mine.cert)
    refute Key.signed?(Protocol.claim(nonce, "studio"), signature, mine.cert)
    refute Key.signed?(Protocol.claim(nonce, "brad"), signature, other.cert)
  end

  test "a forwarded port has a name of one label, and only that reads as one" do
    assert Protocol.port_label(4312, "quiet-heron-4821") == "4312-quiet-heron-4821"
    assert Protocol.port_of("4312-quiet-heron-4821") == {4312, "quiet-heron-4821"}
    assert Protocol.port_of("quiet-heron-4821") == nil
    assert Protocol.port_of("99999-brad") == nil
    assert Protocol.port_of("0123-brad") == nil
    assert Protocol.port_of("4312-") == nil
  end
end
