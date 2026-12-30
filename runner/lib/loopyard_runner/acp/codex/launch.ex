defmodule LoopyardRunner.Acp.Codex.Launch do
  @moduledoc "A Codex process: its account's home, and Loopyard's tools given time to wait."
  @behaviour LoopyardRunner.Acp.Launch
  alias LoopyardRunner.Acp.{CodexApprovals, Launch}
  alias LoopyardRunner.CodexSignIn

  @impl true
  def configure(opts, mcp) do
    with {:ok, env} <- home(opts) do
      {mcp, env} =
        if opts[:codex_account],
          do: CodexApprovals.configure(mcp, env, System.get_env("CODEX_CONFIG")),
          else: {mcp, env}

      {:ok, mcp, env, []}
    end
  end

  @doc """
  The Codex home of an account on this machine (`--codex-account`), under
  the runner's folder: made private, and given the account's sign-in from
  `LOOPYARD_CODEX_AUTH` (`LoopyardRunner.CodexSignIn`). Answers the
  environment for the agent: `CODEX_HOME` set, the sign-in itself taken out.
  """
  def home(opts) do
    auth = System.get_env("LOOPYARD_CODEX_AUTH")
    unset = [{~c"LOOPYARD_CODEX_AUTH", false}]

    with account when is_binary(account) <- opts[:codex_account],
         {:ok, home} <- Launch.account_home(opts, "codex", account) do
      if auth, do: CodexSignIn.keep(home, auth)
      {:ok, [{~c"CODEX_HOME", String.to_charlist(home)} | unset]}
    else
      nil -> {:ok, unset}
      {:error, _} = error -> error
    end
  end
end
