defmodule LoopyardRunner.CodexSignInTest do
  use ExUnit.Case, async: true
  alias LoopyardRunner.CodexSignIn

  setup do
    home = Path.join(System.tmp_dir!(), "ly-codex-home-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(home) end)
    {:ok, opts: %{home: home}, auth_file: Path.join([home, "codex", "acc", "auth.json"])}
  end

  defp auth(token, at, account \\ "one") do
    JSON.encode!(%{
      "tokens" => %{"account_id" => account, "refresh_token" => token},
      "last_refresh" => at
    })
  end

  defp put(file, text) do
    File.mkdir_p!(Path.dirname(file))
    File.write!(file, text)
  end

  test "the server's copy is kept, for this user alone", %{opts: opts, auth_file: file} do
    assert CodexSignIn.given("acc", auth("", "2026-12-27"), opts) == nil
    assert File.read!(file) == auth("", "2026-12-27")
    assert Bitwise.band(File.stat!(file).mode, 0o777) == 0o600
    # And in place of one as old that still renews, or of another account's.
    put(file, auth("mine", "2026-12-27"))
    assert CodexSignIn.given("acc", auth("", "2026-12-27"), opts) == nil
    assert File.read!(file) == auth("", "2026-12-27")
    put(file, auth("mine", "2026-12-30", "two"))
    assert CodexSignIn.given("acc", auth("", "2026-12-28"), opts) == nil
    assert File.read!(file) == auth("", "2026-12-28")
  end

  test "one renewed here since is kept and handed over", %{opts: opts, auth_file: file} do
    newer = auth("mine", "2026-12-27")
    put(file, newer)
    assert CodexSignIn.given("acc", auth("", "2026-12-17"), opts) == newer
    assert File.read!(file) == newer
    # Nothing to hand over once it does not renew.
    put(file, auth("", "2026-12-27"))
    assert CodexSignIn.given("acc", auth("", "2026-12-17"), opts) == nil
  end

  test "with no business here it is handed over first, then gone", %{opts: opts, auth_file: file} do
    assert CodexSignIn.given("acc", nil, opts) == nil
    refute File.exists?(Path.dirname(file))
    put(file, auth("mine", "2026-12-27"))
    assert CodexSignIn.given("acc", nil, opts) == auth("mine", "2026-12-27")
    assert CodexSignIn.given("acc", :forget, opts) == nil
    refute File.exists?(file)
    put(file, auth("", "2026-12-27"))
    assert CodexSignIn.given("acc", nil, opts) == nil
    refute File.exists?(file)
    assert CodexSignIn.given("../acc", :forget, opts) == nil
  end
end
