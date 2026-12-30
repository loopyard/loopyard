defmodule LoopyardRunner.CodexSignIn do
  @moduledoc """
  An account's ChatGPT sign-in on this machine: a copy of the server's, in
  the account's Codex home.

  OpenAI's renewal token works once, so only one place may renew: the
  server (`Loopyard.SignIns`). What it gives a machine has none, and is
  given again each time it is renewed. A Codex already running reads its
  file again before it would renew, and when it is refused, so it goes on
  with the new one and needs no restart.

  A machine from before that holds a sign-in it renewed itself, newer than
  the server's: it is kept, and handed over (`given/3`), as the server's
  own no longer renews.
  """
  alias LoopyardRunner.Acp.Launch

  @doc """
  The server's copy for `account`; nil when no agent here runs on it, so
  none is kept; or `:forget`, the same, once what was here was handed over.
  Answers the sign-in this machine has when it is the newer and renews, for
  the server to take; else nil.
  """
  def given(account, auth, opts \\ %{}) do
    with true <- is_binary(auth) or File.dir?(folder(account, opts)),
         {:ok, home} <- Launch.account_home(opts, "codex", account) do
      case auth do
        nil ->
          drop(home)

        :forget ->
          File.rm(Path.join(home, "auth.json"))
          nil

        auth ->
          keep(home, auth)
      end
    else
      _ -> nil
    end
  end

  @doc "Keep the server's copy in `home`, unless the one there is newer."
  def keep(home, auth) do
    file = Path.join(home, "auth.json")
    here = read(file)

    if newer?(here, decode(auth)) do
      renews(file, here)
    else
      # Beside it, then in its place: a Codex reading it meanwhile sees one
      # or the other, whole.
      part = file <> ".new"
      File.write!(part, "")
      File.chmod!(part, 0o600)
      File.write!(part, auth)
      File.rename!(part, file)
      nil
    end
  end

  defp drop(home) do
    file = Path.join(home, "auth.json")
    was = renews(file, read(file))
    if was == nil, do: File.rm(file)
    was
  end

  defp folder(account, opts),
    do: Path.join([opts[:home] || LoopyardRunner.state_dir(), "codex", account])

  defp renews(file, %{"tokens" => %{"refresh_token" => token}})
       when is_binary(token) and token != "" do
    case File.read(file) do
      {:ok, text} -> text
      _ -> nil
    end
  end

  defp renews(_file, _here), do: nil

  # The same ChatGPT sign-in, renewed since the one given.
  defp newer?(%{"tokens" => %{"account_id" => a}, "last_refresh" => here}, %{
         "tokens" => %{"account_id" => a},
         "last_refresh" => given
       })
       when is_binary(here) and is_binary(given),
       do: here > given

  defp newer?(_, _), do: false

  defp read(file) do
    case File.read(file) do
      {:ok, text} -> decode(text)
      _ -> nil
    end
  end

  defp decode(text) do
    case JSON.decode(text) do
      {:ok, m} -> m
      _ -> nil
    end
  end
end
