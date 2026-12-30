defmodule Loopyard.Codex.Credentials do
  @behaviour Loopyard.Inference.Credentials
  @impl true
  # A sign-in as `codex login` writes it (with the address it was made for,
  # when its id token says), or an API key.
  def parse(text) do
    text = String.trim(text)

    case Jason.decode(text) do
      {:ok, %{"tokens" => %{"refresh_token" => r} = tokens}} when is_binary(r) and r != "" ->
        {:ok, text, email(tokens["id_token"])}

      {:ok, %{"OPENAI_API_KEY" => key}} when is_binary(key) ->
        validate_key(key, text)

      _ ->
        validate_key(text, text)
    end
  end

  @doc """
  A credential as Codex's `auth.json`: kept as given when it is one already
  (a ChatGPT sign-in), or made from an API key.
  """
  def auth_json("{" <> _ = json), do: json

  def auth_json(key),
    do: Jason.encode!(%{"auth_mode" => "apikey", "OPENAI_API_KEY" => String.trim(key)})

  @doc """
  The `auth.json` a machine is given: a ChatGPT sign-in without its renewal
  token, which works once and is the server's alone to use.
  """
  def for_machine(credential) do
    case Jason.decode(credential) do
      {:ok, %{"tokens" => %{"refresh_token" => _}} = auth} ->
        Jason.encode!(put_in(auth["tokens"]["refresh_token"], ""))

      _ ->
        auth_json(credential)
    end
  end

  @doc """
  A ChatGPT sign-in's particulars, or nil for an API key: whose it is, when
  it was last renewed, and when it ends unless renewed (unix seconds, nil
  when it does not say).
  """
  def sign_in(credential) do
    with {:ok, %{"tokens" => %{"refresh_token" => renews} = tokens} = auth}
         when is_binary(renews) and renews != "" <- Jason.decode(credential) do
      %{
        account: tokens["account_id"],
        renewed: auth["last_refresh"],
        ends:
          with(
            %{"exp" => at} when is_integer(at) <- claims(tokens["access_token"]),
            do: at,
            else: (_ -> nil)
          )
      }
    else
      _ -> nil
    end
  end

  @doc "Whether `a` is the same ChatGPT account's sign-in as `b`, renewed since."
  def newer?(a, b) do
    with %{account: account, renewed: at} when is_binary(account) and is_binary(at) <- sign_in(a),
         %{account: ^account, renewed: than} when is_binary(than) <- sign_in(b),
         {:ok, at, _} <- DateTime.from_iso8601(at),
         {:ok, than, _} <- DateTime.from_iso8601(than) do
      DateTime.compare(at, than) == :gt and
        DateTime.diff(at, DateTime.utc_now()) < 86_400
    else
      _ -> false
    end
  end

  @doc """
  Whether `a` came of renewing `b`: the same account with another renewal
  token, not older than it. The token before works once, so one that takes
  its place must be kept even when it says nothing of when it was renewed.
  """
  def replaces?(a, b) do
    with %{account: account} when is_binary(account) <- sign_in(a),
         %{account: ^account} <- sign_in(b) do
      renews(a) != renews(b) and not newer?(b, a)
    else
      _ -> false
    end
  end

  defp renews(credential), do: Jason.decode!(credential)["tokens"]["refresh_token"]

  defp validate_key(key, text) do
    if not String.starts_with?(key, "sk-ant-") and key =~ ~r/\Ask-[A-Za-z0-9_-]{20,}\z/,
      do: {:ok, text, nil},
      else: {:error, "That is neither a Codex sign-in nor an OpenAI API key."}
  end

  # The email an OpenAI id token was issued for. Read, not verified: it is
  # only a label for the owner.
  defp email(jwt) do
    case claims(jwt) do
      %{"email" => email} when is_binary(email) -> email
      _ -> nil
    end
  end

  defp claims(jwt) when is_binary(jwt) do
    with [_, body, _] <- String.split(jwt, "."),
         {:ok, json} <- Base.url_decode64(body, padding: false),
         {:ok, %{} = claims} <- Jason.decode(json) do
      claims
    else
      _ -> nil
    end
  end

  defp claims(_), do: nil
end
