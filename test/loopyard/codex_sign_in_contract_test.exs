defmodule Loopyard.CodexSignInContractTest do
  @moduledoc """
  Run with mix test --only codex_cli after a Codex update. Request one real
  device code and cancel the attempt without displaying or redeeming the code.
  The installed CLI runs in a private home. No test account is required.
  """
  use ExUnit.Case, async: false
  alias Loopyard.CodexSignIn
  @moduletag :codex_cli
  @moduletag timeout: 90_000

  test "the installed client offers a complete code and cleans up on cancel" do
    assert is_binary(CodexSignIn.codex()), "Install Codex before running this check"
    before = Loopyard.Accounts.list() |> Enum.map(& &1.id)
    target = {:new, "test-#{Loopyard.new_id()}"}
    on_exit(fn -> CodexSignIn.cancel(target) end)
    assert :ok = CodexSignIn.start(target)

    Loopyard.Case.eventually(
      fn -> CodexSignIn.state().phase in [:awaiting, :failed] end,
      "Codex device prompt",
      2_000
    )

    %{phase: phase, code: code, url: url} = CodexSignIn.state()
    assert phase == :awaiting
    complete = is_binary(code) and Regex.match?(~r/\A[A-Z0-9]{4}-[A-Z0-9]{4,6}\z/, code)
    assert complete
    assert URI.parse(url).host == "auth.openai.com"
    home = :sys.get_state(CodexSignIn).home
    assert File.dir?(home)
    assert :ok = CodexSignIn.cancel(target)
    refute File.exists?(home)
    assert CodexSignIn.state().phase == :idle
    assert Enum.map(Loopyard.Accounts.list(), & &1.id) == before
  end
end
