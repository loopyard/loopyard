defmodule Loopyard.Gemini.Credentials do
  @moduledoc "A Gemini API key, and whether Google takes it."
  @behaviour Loopyard.Inference.Credentials

  # Google does not say what a key looks like and has changed it, so only
  # what plainly is none is turned away: Google is asked for the rest.
  @impl true
  def parse(text) do
    key = String.trim(text)

    if key =~ ~r/\A[A-Za-z0-9._-]{20,400}\z/ and not String.starts_with?(key, "sk-"),
      do: {:ok, key, nil},
      else: {:error, "That is not a Gemini API key."}
  end

  # Listing the models costs nothing.
  @impl true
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
