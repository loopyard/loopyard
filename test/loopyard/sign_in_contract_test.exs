defmodule Loopyard.SignInContractTest do
  @moduledoc """
  The contract with the real Claude Code CLI that signing in rests on: run
  `claude setup-token` in a terminal, read the sign-in address it prints, type
  the code into it, and read its answer. Run it when Claude Code is updated:

      mix test --only claude_cli

  It signs no one in: the code it types is made up, and Claude refuses it.
  """
  use ExUnit.Case, async: false
  alias Loopyard.SignIn

  @moduletag :claude_cli
  @moduletag timeout: 120_000

  # The version this was last checked with. A newer CLI may print or read
  # differently: check it here, then move this on.
  @checked "2.1.346"

  setup do
    before = Application.get_env(:loopyard, :sign_in_command)
    Application.delete_env(:loopyard, :sign_in_command)

    on_exit(fn ->
      SignIn.cancel()
      if before, do: Application.put_env(:loopyard, :sign_in_command, before)
    end)
  end

  test "the CLI is the version this contract was checked with" do
    {out, 0} = System.cmd("claude", ["--version"])

    assert out =~ @checked,
           "Claude Code is now #{String.trim(out)}; this was checked with #{@checked}. Run this file, then update @checked."
  end

  test "the sign-in address comes out, a typed code goes in, and Claude's answer is read" do
    SignIn.cancel()
    assert :ok = SignIn.start({:new, "contract-#{System.unique_integer([:positive])}"})

    state = wait(&(&1.phase in [:awaiting_code, :failed]), 60_000)
    assert state.phase == :awaiting_code, inspect(Map.take(state, [:phase, :error]))
    assert state.url =~ ~r{^https://claude\.(ai|com)/oauth/authorize\?}

    # A short paste leaves the same sign-in available for another try.
    assert :ok = SignIn.code("short")
    retry = wait(&(&1.phase in [:awaiting_code, :failed]), 30_000)
    assert retry.phase == :awaiting_code
    assert retry.error =~ "whole code"
    same_url = retry.url == state.url
    assert same_url

    # As long as a real one: a long code arrives as a paste, and Enter must
    # come apart from it to be pressed.
    assert :ok =
             SignIn.code(
               String.duplicate("madeUpCode", 5) <> "#" <> String.duplicate("madeUpState", 4)
             )

    state = wait(&(&1.phase in [:failed, :done]), 60_000)
    assert state.phase == :failed
    assert state.error =~ "did not accept"
  end

  defp wait(ok?, ms) do
    state = SignIn.state()

    cond do
      ok?.(state) -> state
      ms <= 0 -> state
      true -> Process.sleep(500) && wait(ok?, ms - 500)
    end
  end
end
