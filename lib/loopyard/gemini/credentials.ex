defmodule Loopyard.Gemini.Credentials do
  @moduledoc """
  What a Gemini account runs on: a Google sign-in, as Google's own CLI
  wrote it, or an API key.

  A sign-in is kept as the CLI's files by name and is given back to the CLI
  as it was. Loopyard never uses it with Google itself: Google's terms leave
  that to the CLI. So only a key can be asked about.
  """
  @behaviour Loopyard.Inference.Credentials

  # The CLI's own names for it, under its folder: which one it writes
  # depends on the kind of Google account.
  @files ~w(antigravity-oauth-token antigravity-oauth-token-unified)

  @doc "The sign-in the CLI left in `dir`."
  def collect(dir) do
    found =
      for name <- @files,
          {:ok, text} <- [File.read(Path.join([dir, "antigravity-cli", name]))],
          {:ok, %{} = sign_in} <- [Jason.decode(text)],
          into: %{},
          do: {name, sign_in}

    if Enum.any?(found, &refreshes?/1),
      do: {:ok, Jason.encode!(%{"google" => found})},
      else: :error
  end

  @doc "Whether a credential is a Google sign-in, not a key."
  def google?(credential), do: String.starts_with?(credential, "{")

  defp refreshes?({name, %{"token" => %{"refresh_token" => token}}}),
    do: name in @files and is_binary(token) and token != ""

  defp refreshes?(_), do: false

  # Google does not say what a key looks like and has changed it, so only
  # what plainly is none is turned away: Google is asked for the rest.
  @impl true
  def parse("{" <> _ = text) do
    with {:ok, %{"google" => %{} = found}} <- Jason.decode(text),
         true <- Enum.any?(found, &refreshes?/1) do
      {:ok, text, Enum.find_value(found, &email/1)}
    else
      _ -> {:error, "That is not a Google sign-in."}
    end
  end

  def parse(text) do
    key = String.trim(text)

    if key =~ ~r/\A[A-Za-z0-9._-]{20,400}\z/ and not String.starts_with?(key, "sk-"),
      do: {:ok, key, nil},
      else: {:error, "That is not a Gemini API key."}
  end

  defp email({_, %{"id_token_email" => email}}) when is_binary(email) and email != "", do: email
  defp email(_), do: nil

  # Listing the models costs nothing.
  @impl true
  def check("{" <> _), do: {:untested, nil}

  def check(key) do
    base =
      Application.get_env(:loopyard, :gemini_api, "https://generativelanguage.googleapis.com")

    ssl = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    # In a header, never in the address.
    request =
      {String.to_charlist(base <> "/v1beta/models?pageSize=1"),
       [{~c"x-goog-api-key", String.to_charlist(key)}]}

    case :httpc.request(
           :get,
           request,
           [timeout: 20_000, connect_timeout: 10_000, autoredirect: false, ssl: ssl],
           body_format: :binary
         ) do
      {:ok, {{_, status, _}, _, _}} when status in 200..299 or status == 429 ->
        {:ok, nil}

      {:ok, {{_, status, _}, _, body}} ->
        {answer(status, body), nil}

      {:error, _} ->
        {{:error, "Could not reach Google to check the key."}, nil}
    end
  end

  defp answer(status, body) do
    cond do
      status == 401 or body =~ "API_KEY_INVALID" ->
        {:refused,
         "Google did not accept this key. A new one can take a minute to work: wait a moment, then try again."}

      status == 403 ->
        {:refused,
         "Google does not let this key use Gemini. In AI Studio, check that it is allowed to use the Gemini API."}

      true ->
        {:error, "Google answered #{status} when asked about this key. Try again."}
    end
  end
end
