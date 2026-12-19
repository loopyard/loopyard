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

  defp validate_key(key, text) do
    if not String.starts_with?(key, "sk-ant-") and key =~ ~r/\Ask-[A-Za-z0-9_-]{20,}\z/,
      do: {:ok, text, nil},
      else: {:error, "That is neither a Codex sign-in nor an OpenAI API key."}
  end

  # The email an OpenAI id token was issued for. Read, not verified: it is
  # only a label for the owner.
  defp email(jwt) when is_binary(jwt) do
    with [_, body, _] <- String.split(jwt, "."),
         {:ok, json} <- Base.url_decode64(body, padding: false),
         {:ok, %{"email" => email}} when is_binary(email) <- Jason.decode(json) do
      email
    else
      _ -> nil
    end
  end

  defp email(_), do: nil
end
