defmodule Loopyard.StoreTest do
  @moduledoc "What cannot be written ends whoever asked, never the records."
  use Loopyard.Case, async: false

  alias Loopyard.{Account, Accounts, Settings, Store}

  test "a record that cannot be kept is the caller's error, and the store stays up", ctx do
    store = Process.whereis(Store)
    file = Store.file(Account, ctx.a.id)
    dir = Path.dirname(file)
    mode = File.stat!(dir).mode
    on_exit(fn -> File.chmod!(dir, mode) end)
    File.chmod!(dir, 0o500)

    assert_raise File.Error, fn -> Store.put(%{ctx.a | name: "not kept"}) end
    assert_raise File.Error, fn -> Accounts.rename(ctx.a.id, "not kept") end

    assert Process.whereis(Store) == store
    assert Accounts.get(ctx.a.id).name == ctx.a.name
    File.chmod!(dir, mode)
    assert {:ok, %{name: "kept"}} = Accounts.rename(ctx.a.id, "kept")
    Accounts.rename(ctx.a.id, ctx.a.name)
  end

  test "choices that cannot be read now are not written over" do
    Settings.put("store_test", "stays")
    file = Loopyard.path("settings.json")
    mode = File.stat!(file).mode
    on_exit(fn -> File.chmod(file, mode) end)
    File.chmod!(file, 0o000)

    assert_raise MatchError, fn -> Settings.put("store_test", "other") end
    File.chmod!(file, mode)
    assert Settings.get("store_test") == "stays"
  end
end
