defmodule LoopyardRunner.Acp.Launch do
  @moduledoc "The process of an agent that needs nothing of its own set up."

  @doc "The session's tools, the environment and arguments put before the given ones."
  @callback configure(opts :: map(), mcp :: list()) ::
              {:ok, mcp :: list(), env :: list(), args :: [binary()]} | {:error, binary()}

  def configure(_opts, mcp), do: {:ok, mcp, [], []}

  @doc """
  An account's own folder on this machine, private to it, under the runner's:
  `kind` is the agent's, and only a plain id names one.
  """
  def account_home(opts, kind, account) do
    if account =~ ~r/\A[A-Za-z0-9_-]+\z/ do
      home = Path.join([opts[:home] || LoopyardRunner.state_dir(), kind, account])
      File.mkdir_p!(home)
      File.chmod!(home, 0o700)
      {:ok, home}
    else
      {:error, "--#{kind}-account takes an account id"}
    end
  end
end
