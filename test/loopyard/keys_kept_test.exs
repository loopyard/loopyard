defmodule Loopyard.KeysKeptTest do
  @moduledoc """
  Every device knows this server by its key, and every app's pass is
  worked out from it. A key that is there but cannot be read is never
  quietly replaced: the server stops and says so, rather than turning
  every device away as a stranger.
  """
  use ExUnit.Case, async: false

  alias Loopyard.ServerKey

  setup do
    was = Application.fetch_env!(:loopyard, :home)
    home = Path.join(System.tmp_dir!(), "ly-keys-#{System.unique_integer([:positive])}")
    File.mkdir_p!(home)
    Application.put_env(:loopyard, :home, home)

    on_exit(fn ->
      Application.put_env(:loopyard, :home, was)
      File.rm_rf!(home)
    end)

    %{home: home}
  end

  test "a key is made once, with a copy beside it, and kept" do
    :ok = ServerKey.ensure!()
    key = File.read!(ServerKey.keyfile())
    assert File.read!(ServerKey.keyfile() <> ".1") == key

    :ok = ServerKey.ensure!()
    assert File.read!(ServerKey.keyfile()) == key
  end

  test "a key file that cannot be read stops the server instead of being replaced" do
    :ok = ServerKey.ensure!()
    File.write!(ServerKey.keyfile(), "not a key")

    assert_raise RuntimeError, ~r/not replaced/, fn -> ServerKey.ensure!() end
    assert File.read!(ServerKey.keyfile()) == "not a key"
  end

  test "a secret worked out from the key is the same each time, and another for another key" do
    :ok = ServerKey.ensure!()
    one = ServerKey.secret("app pass")
    assert byte_size(one) == 32
    assert ServerKey.secret("app pass") == one
    refute ServerKey.secret("something else") == one

    File.rm!(ServerKey.keyfile())
    :ok = ServerKey.ensure!()
    refute ServerKey.secret("app pass") == one
  end
end
