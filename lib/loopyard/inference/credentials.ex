defmodule Loopyard.Inference.Credentials do
  @moduledoc "Provider-specific credential parsing and optional remote account checks."
  @callback parse(binary()) :: {:ok, binary(), binary() | nil} | {:error, binary()}
  @callback check(binary()) :: {:ok | {:refused | :error, binary()}, map() | nil}
  @optional_callbacks check: 1

  def check(module, token), do: module.check(token)

  def checkable?(module),
    do: Code.ensure_loaded?(module) and function_exported?(module, :check, 1)
end

defmodule Loopyard.Claude.Credentials do
  @behaviour Loopyard.Inference.Credentials
  @impl true
  def parse(text) do
    token = String.trim(text)

    if String.starts_with?(token, "sk-ant-") and String.length(token) >= 40 and
         not Regex.match?(~r/\s/, token),
       do: {:ok, token, nil},
       else: {:error, "That does not look like a token from `claude setup-token`."}
  end

  # The limits Claude sends with every answer, as headers, in the shape of
  # the `rate_limit_info` Claude Code reports.
  @windows %{
    "5h" => "five_hour",
    "7d" => "seven_day",
    "7d_sonnet" => "seven_day_sonnet",
    "7d_opus" => "seven_day_opus",
    "overage" => "seven_day_overage_included"
  }

  defp limits(headers) do
    h = Map.new(headers, fn {k, v} -> {String.downcase(to_string(k)), to_string(v)} end)
    get = &h["anthropic-ratelimit-unified-" <> &1]

    windows =
      for {short, name} <- @windows, used = number(get.(short <> "-utilization")), into: %{} do
        {name,
         %{
           "utilization" => used,
           "resetsAt" => integer(get.(short <> "-reset")),
           "status" => get.(short <> "-status")
         }}
      end

    if get.("status") do
      claim = get.("representative-claim")

      %{
        "status" => get.("status"),
        "resetsAt" => integer(get.("reset")),
        "rateLimitType" => claim,
        "utilization" => get_in(windows, [claim, "utilization"]),
        "overageStatus" => get.("overage-status"),
        "overageDisabledReason" => get.("overage-disabled-reason"),
        "unifiedWindows" => windows
      }
      |> Map.reject(fn {_, v} -> is_nil(v) end)
    end
  end

  defp number(nil), do: nil

  defp number(text) do
    case Float.parse(text) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp integer(nil), do: nil

  defp integer(text) do
    case Integer.parse(text) do
      {n, ""} -> n
      _ -> nil
    end
  end

  @check_url ~c"https://api.anthropic.com/v1/messages"

  @impl true
  def check(token) do
    body =
      Jason.encode!(%{
        model: "claude-haiku-5-5",
        max_tokens: 1,
        system: "You are Claude Code, Anthropic's official CLI for Claude.",
        messages: [%{role: "user", content: "hi"}]
      })

    headers = [
      {~c"authorization", ~c"Bearer " ++ String.to_charlist(token)},
      {~c"anthropic-version", ~c"2023-06-01"},
      {~c"anthropic-beta", ~c"oauth-2025-04-20"}
    ]

    ssl = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    case :httpc.request(
           :post,
           {@check_url, headers, ~c"application/json", body},
           [timeout: 30_000, connect_timeout: 10_000, ssl: ssl],
           body_format: :binary
         ) do
      # At its limit (429), the token still works: the limits say the rest.
      {:ok, {{_, status, _}, headers, _body}} when status in 200..299 or status == 429 ->
        {:ok, limits(headers)}

      {:ok, {{_, status, _}, _, _}} when status in [401, 403] ->
        {{:refused, "Claude refused this sign-in. Sign in again."}, nil}

      {:ok, {{_, status, _}, headers, _}} ->
        {{:error, "Claude answered #{status}."}, limits(headers)}

      {:error, _} ->
        {{:error, "Could not reach Claude to check."}, nil}
    end
  end
end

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
