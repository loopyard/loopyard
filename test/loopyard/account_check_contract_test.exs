defmodule Loopyard.AccountCheckContractTest do
  @moduledoc """
  Checking an account against Claude itself: a working token comes back with
  its limits, a made-up one is refused. Spends one token of the account in
  LOOPYARD_CHECK_TOKEN:

      LOOPYARD_CHECK_TOKEN=sk-ant-… mix test --only claude_cli
  """
  use ExUnit.Case, async: false
  alias Loopyard.Accounts

  @moduletag :claude_cli

  test "a working token is checked and its limits are read" do
    token = System.get_env("LOOPYARD_CHECK_TOKEN") || flunk("set LOOPYARD_CHECK_TOKEN")
    {:ok, account} = Accounts.add("check-#{System.unique_integer([:positive])}", token)
    on_exit(fn -> Accounts.remove(account.id) end)

    assert :ok = Accounts.check(account.id)
    account = Accounts.get(account.id)
    assert account.check["ok"] == true
    assert [%{name: _, used: used} | _] = Accounts.windows(account)
    assert is_number(used)
  end

  test "a made-up token is refused" do
    {:ok, account} =
      Accounts.add(
        "bad-#{System.unique_integer([:positive])}",
        "sk-ant-oat01-" <> String.duplicate("x", 60)
      )

    on_exit(fn -> Accounts.remove(account.id) end)
    assert {:error, text} = Accounts.check(account.id)
    assert text =~ "refused"
    assert Accounts.refused?(Accounts.get(account.id))
  end
end
