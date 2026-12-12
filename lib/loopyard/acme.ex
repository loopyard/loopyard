defmodule Loopyard.Acme do
  @moduledoc """
  Asking a certificate authority (Let's Encrypt, by ACME, RFC 8555) for a
  certificate that browsers trust, for this server's own key.

  The key never leaves: it signs a request (`ServerKey.request/1`) and the
  authority signs a certificate for it, so the pin every app and runner
  knows this server by is the pin of the new certificate too.

  The authority has to see that this server answers for the name. It is
  shown the way that needs nothing but the connection the relay already
  carries (TLS-ALPN-01, RFC 8737): the authority connects to the name on
  port 443 asking for `acme-tls/1`, the relay passes that here like any
  visitor, and a listener kept only for the length of the proof answers
  with a certificate carrying the authority's challenge (`prove`).

  The account with the authority is a key of its own in the home
  (`tls/acme-account.pem`). It names nobody: no address is given.
  """

  @production "https://acme-v02.api.letsencrypt.org/directory"
  @staging "https://acme-staging-v02.api.letsencrypt.org/directory"

  def production, do: @production
  def staging, do: @staging

  @doc """
  A certificate for `names` and this server's key: `{:ok, pem}` (the
  certificate and those above it, as the authority gives them), or
  `{:error, text}`.

  `prove` is called with a name and the digest to show for it, and returns
  a function to call when the authority has looked.
  """
  def issue(names, prove, opts \\ []) do
    directory = opts[:directory] || @production
    account = account_key()

    try do
      {:ok, dir} = get(directory)
      state = %{key: account, kid: nil, nonce: nonce(dir["newNonce"]), dir: dir}

      {state, _account, headers} = post(state, dir["newAccount"], %{termsOfServiceAgreed: true})
      state = %{state | kid: header(headers, "location")}

      identifiers = for name <- names, do: %{type: "dns", value: name}
      {state, order, headers} = post(state, dir["newOrder"], %{identifiers: identifiers})
      at = header(headers, "location")

      state = Enum.reduce(order["authorizations"], state, &authorize(&2, &1, prove))

      csr = Base.url_encode64(Loopyard.ServerKey.request(names), padding: false)
      {state, _order, _} = post(state, order["finalize"], %{csr: csr})
      {state, order} = await(state, at, &(&1["status"] in ["valid", "invalid"]))

      case order do
        %{"status" => "valid", "certificate" => url} ->
          {_state, pem, _} = post(state, url, nil, raw: true)
          {:ok, pem}

        other ->
          {:error, "the authority did not finish the order: #{reason(other)}"}
      end
    catch
      {:acme, text} -> {:error, text}
    end
  end

  # One name: show the authority its challenge, and wait for it to look.
  defp authorize(state, url, prove) do
    {state, authz, _} = post(state, url, nil)

    case authz do
      %{"status" => "valid"} ->
        state

      %{"identifier" => %{"value" => name}, "challenges" => challenges} ->
        challenge =
          Enum.find(challenges, &(&1["type"] == "tls-alpn-01")) ||
            throw({:acme, "the authority offers no proof this server can give for #{name}"})

        digest = :crypto.hash(:sha256, challenge["token"] <> "." <> thumbprint(state.key))
        done = prove.(name, digest)

        try do
          {state, _, _} = post(state, challenge["url"], %{})
          {state, authz} = await(state, url, &(&1["status"] != "pending"))

          if authz["status"] != "valid" do
            failed = Enum.find(authz["challenges"] || [], &(&1["type"] == "tls-alpn-01"))

            throw(
              {:acme, "the authority could not see #{name} is this server: #{reason(failed)}"}
            )
          end

          state
        after
          done.()
        end
    end
  end

  defp reason(%{"error" => %{"detail" => detail}}), do: detail
  defp reason(%{"status" => status}), do: "it is #{status}"
  defp reason(_), do: "no reason was given"

  # Ask again every two seconds, for a minute and a half at most.
  defp await(state, url, done?, tries \\ 45) do
    {state, body, _} = post(state, url, nil)

    cond do
      done?.(body) -> {state, body}
      tries == 0 -> throw({:acme, "the authority took too long"})
      true -> Process.sleep(2_000) && await(state, url, done?, tries - 1)
    end
  end

  # --- signed requests (JWS, ES256) ---

  defp post(state, url, payload, opts \\ [], retried \\ false) do
    protected =
      %{alg: "ES256", nonce: state.nonce, url: url}
      |> Map.merge(if(state.kid, do: %{kid: state.kid}, else: %{jwk: jwk(state.key)}))
      |> Jason.encode!()
      |> b64()

    body = if payload == nil, do: "", else: payload |> Jason.encode!() |> b64()
    signature = (protected <> "." <> body) |> sign(state.key) |> b64()
    json = Jason.encode!(%{protected: protected, payload: body, signature: signature})

    {status, headers, answer} =
      request(:post, url, [{~c"content-type", ~c"application/jose+json"}], json)

    state = %{state | nonce: header(headers, "replay-nonce") || nonce(state.dir["newNonce"])}

    cond do
      status in 200..299 and opts[:raw] ->
        {state, answer, headers}

      status in 200..299 ->
        {state, if(answer == "", do: %{}, else: Jason.decode!(answer)), headers}

      # A nonce the authority no longer knows: once more with the new one.
      not retried and answer =~ "badNonce" ->
        post(state, url, payload, opts, true)

      true ->
        detail =
          case Jason.decode(answer) do
            {:ok, %{"detail" => detail}} -> detail
            _ -> "it answered #{status}"
          end

        throw({:acme, "the certificate authority refused: #{detail}"})
    end
  end

  defp get(url) do
    case request(:get, url, [], nil) do
      {200, _headers, body} -> Jason.decode(body)
      {status, _, _} -> throw({:acme, "the certificate authority answered #{status}"})
    end
  end

  defp nonce(url) do
    {_status, headers, _} = request(:head, url, [], nil)
    header(headers, "replay-nonce") || throw({:acme, "the certificate authority gave no nonce"})
  end

  defp request(method, url, headers, body) do
    request =
      if body,
        do: {String.to_charlist(url), headers, ~c"application/jose+json", body},
        else: {String.to_charlist(url), headers}

    http = [
      timeout: 30_000,
      connect_timeout: 15_000,
      ssl: [
        verify: :verify_peer,
        cacerts: :public_key.cacerts_get(),
        customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
      ]
    ]

    case :httpc.request(method, request, http, body_format: :binary) do
      {:ok, {{_, status, _}, headers, body}} ->
        {status, headers, body}

      {:error, reason} ->
        throw({:acme, "cannot reach the certificate authority: #{inspect(reason)}"})
    end
  end

  defp header(headers, name) do
    Enum.find_value(headers, fn {key, value} ->
      if String.downcase(to_string(key)) == name, do: to_string(value)
    end)
  end

  defp b64(data), do: Base.url_encode64(data, padding: false)

  # ES256 is the two numbers of the signature, 32 bytes each, end to end.
  defp sign(message, key) do
    {:"ECDSA-Sig-Value", r, s} =
      :public_key.der_decode(:"ECDSA-Sig-Value", :public_key.sign(message, :sha256, key))

    pad(r) <> pad(s)
  end

  defp pad(number) do
    bytes = :binary.encode_unsigned(number)
    :binary.copy(<<0>>, 32 - byte_size(bytes)) <> bytes
  end

  defp jwk(key) do
    {x, y} = point(key)
    %{crv: "P-256", kty: "EC", x: b64(x), y: b64(y)}
  end

  # RFC 7638: the members in this order, with nothing between them.
  defp thumbprint(key) do
    {x, y} = point(key)
    json = ~s({"crv":"P-256","kty":"EC","x":"#{b64(x)}","y":"#{b64(y)}"})
    b64(:crypto.hash(:sha256, json))
  end

  defp point({:ECPrivateKey, _, _, _, <<4, x::binary-size(32), y::binary-size(32)>>, _}),
    do: {x, y}

  defp point({:ECPrivateKey, _, _, _, <<4, x::binary-size(32), y::binary-size(32)>>}), do: {x, y}

  defp account_key do
    file = Path.join(Loopyard.ServerKey.dir(), "acme-account.pem")

    case File.read(file) do
      {:ok, pem} ->
        [entry] = :public_key.pem_decode(pem)
        :public_key.pem_entry_decode(entry)

      _ ->
        key = :public_key.generate_key({:namedCurve, {1, 2, 840, 10045, 3, 1, 7}})
        pem = :public_key.pem_encode([:public_key.pem_entry_encode(:ECPrivateKey, key)])
        File.mkdir_p!(Path.dirname(file))
        Loopyard.write_private!(file, pem)
        key
    end
  end
end
