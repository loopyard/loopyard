defmodule LoopyardRunner.Acp.Codex.Launch do
  @moduledoc "A Codex process: its account's home, and Loopyard's tools given time to wait."
  @behaviour LoopyardRunner.Acp.Launch
  alias LoopyardRunner.Acp.{CodexApprovals, Launch}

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
  `LOOPYARD_CODEX_AUTH` unless the one already there is the same sign-in
  and as fresh (Codex refreshes it in place). Answers the environment for
  the agent: `CODEX_HOME` set, the sign-in itself taken out.
  """
  def home(opts) do
    auth = System.get_env("LOOPYARD_CODEX_AUTH")
    unset = [{~c"LOOPYARD_CODEX_AUTH", false}]

    with account when is_binary(account) <- opts[:codex_account],
         {:ok, home} <- Launch.account_home(opts, "codex", account) do
      if auth, do: keep_auth(Path.join(home, "auth.json"), auth)
      {:ok, [{~c"CODEX_HOME", String.to_charlist(home)} | unset]}
    else
      nil -> {:ok, unset}
      {:error, _} = error -> error
    end
  end

  defp keep_auth(file, given) do
    here =
      with {:ok, text} <- File.read(file), {:ok, m} <- JSON.decode(text), do: m, else: (_ -> nil)

    new = with {:ok, m} <- JSON.decode(given), do: m, else: (_ -> nil)

    unless fresher?(here, new) do
      File.write!(file, given)
      File.chmod!(file, 0o600)
    end
  end

  # The file here is the same ChatGPT sign-in, refreshed since the one given.
  defp fresher?(%{"tokens" => %{"account_id" => a}, "last_refresh" => here}, %{
         "tokens" => %{"account_id" => a},
         "last_refresh" => given
       })
       when is_binary(here) and is_binary(given),
       do: here >= given

  defp fresher?(_, _), do: false
end
