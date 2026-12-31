defmodule Loopyard.Alerts.Push do
  @moduledoc """
  Alerts carried to phones by whoever may: only the maker of an app can
  have Apple show something on it, so a server hands what it wants shown to
  a sender (the same place its relay is arranged with, `Loopyard.Remote`),
  and the sender hands it to Apple.

  Neither can read it. Each device made a key of its own and gave it to
  this server alone, over its own connection (`address/1`); what an alert
  says is sealed with it here (`seal/3`) and opened on the device. The
  sender learns that something was sent to a device, and when.

      POST <sender>/push
      loopyard-signature: base64(ECDSA-SHA256 of the body, this server's key)
      {"at": ms, "key": base64(this server's public key, SPKI),
       "send": [{"to": token, "env": "production" | "sandbox",
                 "id": id, "box": base64 | null}]}

      200 {"gone": [token, …]}     sent; those devices take none any more
      402                          this server's place there does not cover it
      429, 5xx                     not now

  The signature says which server asks: its public key is its pin
  (`Loopyard.Pin`). `box` is null to take back what was sent under `id`.
  """
  @behaviour Loopyard.Alerts.Delivery
  require Logger

  alias Loopyard.{Device, People, Remote, ServerKey, Settings, Store}

  @doc """
  A device's address from what its app said, checked: `{:ok, map}` or
  `:error`. `key` is 32 random bytes, base64; `token` is Apple's, in hex.
  """
  def address(%{"token" => token, "key" => key, "env" => env})
      when is_binary(token) and is_binary(key) and env in ["production", "sandbox"] do
    with true <- token =~ ~r/\A[0-9a-f]{64,200}\z/,
         {:ok, <<_::256>>} <- Base.decode64(key) do
      {:ok, %{"token" => token, "key" => key, "env" => env}}
    else
      _ -> :error
    end
  end

  def address(_), do: :error

  @doc "Whether there is a sender to hand alerts to."
  def available?, do: is_binary(sender())

  defp sender, do: Remote.gateway()[:shop]

  @impl true
  def deliver(out) do
    case {sender(), Enum.flat_map(out, &parcels/1)} do
      {_, []} ->
        :ok

      {nil, _} ->
        :ok

      {sender, parcels} ->
        parcels |> Enum.chunk_every(20) |> Enum.map(&post(sender, &1)) |> worst()
    end
  end

  # Refused is dealt with: nothing changes by asking again.
  defp worst(results), do: if(:later in results, do: :later, else: :ok)

  @doc """
  One alert to one device now, to see that they arrive: `:ok` or
  `{:error, sentence}`.
  """
  def try_out(%Device{push: %{"token" => _} = push}) do
    id = Loopyard.new_id()

    words = %{
      id: id,
      title: Loopyard.name(),
      body: "Alerts reach this device.",
      # Not the page it is sent from: an app shows nothing about the page
      # the person is looking at.
      path: "/",
      server: ServerKey.pin()
    }

    case sender() && post(sender(), [parcel(push, id, seal(words, push["key"], id))]) do
      nil -> {:error, "This server has nobody to send alerts through."}
      :ok -> :ok
      :refused -> {:error, "Remote access is off for this server, and alerts go with it."}
      :later -> {:error, "Alerts can't be sent right now. Try again in a minute."}
    end
  end

  def try_out(_device), do: {:error, "Alerts are not on for this device."}

  @doc "Whether the sender's last answer was that this server's place does not cover alerts."
  def refused?, do: Settings.get("alerts_refused", false)

  defp refused(now), do: if(refused?() != now, do: Settings.put("alerts_refused", now))

  defp parcels({:send, id, alert, people}) do
    for %{push: push} <- devices(people) do
      words = %{
        id: id,
        kind: alert.kind,
        title: alert.title,
        body: alert.text,
        path: alert.path,
        # Which of the servers the app knows it is from.
        server: ServerKey.pin()
      }

      parcel(push, id, seal(words, push["key"], id))
    end
  end

  defp parcels({:withdraw, id, people}),
    do: for(%{push: push} <- devices(people), do: parcel(push, id, nil))

  defp parcel(push, id, box), do: %{to: push["token"], env: push["env"], id: id, box: box}

  defp devices(people),
    do: for(id <- people, %{push: %{"token" => _}} = device <- People.devices(id), do: device)

  # What Apple takes is 4 KB in all.
  @most 1_800
  @step 256

  @doc """
  `words` sealed for the device that holds `key` (base64): AES-256-GCM, the
  nonce, the sealed words and the tag, in base64. Bound to `id`, so one
  alert cannot be shown as another. Filled up with spaces, so its length
  says little of what it says.
  """
  def seal(words, key, id) do
    text = words |> fit() |> Jason.encode!()
    size = byte_size(text)
    text = text <> String.duplicate(" ", Integer.mod(-size, @step))
    nonce = :crypto.strong_rand_bytes(12)

    {sealed, tag} =
      :crypto.crypto_one_time_aead(:aes_256_gcm, Base.decode64!(key), nonce, text, id, true)

    Base.encode64(nonce <> sealed <> tag)
  end

  defp fit(words) do
    if byte_size(Jason.encode!(words)) <= @most or words.body == "",
      do: words,
      else: fit(%{words | body: shorter(words.body)})
  end

  defp shorter(text) do
    kept = String.slice(text, 0, div(String.length(text) * 3, 4))
    if kept == "", do: "", else: String.trim_trailing(kept, "…") <> "…"
  end

  defp post(sender, parcels) do
    key = ServerKey.key()

    body = Jason.encode!(%{at: Loopyard.now(), key: Base.encode64(spki()), send: parcels})
    signature = Base.encode64(:public_key.sign(body, :sha256, key))
    url = String.to_charlist(sender <> "/push")

    ssl = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    case :httpc.request(
           :post,
           {url, [{~c"loopyard-signature", String.to_charlist(signature)}], ~c"application/json",
            body},
           [timeout: 30_000, connect_timeout: 10_000, ssl: ssl],
           body_format: :binary
         ) do
      {:ok, {{_, 200, _}, _, answer}} ->
        with {:ok, %{"gone" => gone}} when is_list(gone) <- Jason.decode(answer), do: forget(gone)
        refused(false)
        :ok

      {:ok, {{_, status, _}, _, _}} when status == 429 or status >= 500 ->
        Logger.warning("alerts: the sender said #{status}")
        :later

      {:ok, {{_, status, _}, _, _}} ->
        Logger.info("alerts: not sent (#{status})")
        if status == 402, do: refused(true)
        :refused

      {:error, why} ->
        Logger.warning("alerts: the sender could not be reached (#{inspect(why)})")
        :later
    end
  end

  # The app was removed from that phone, or its alerts turned off there.
  defp forget(gone) do
    for %{push: %{"token" => token}, id: id} <- Store.all(Device),
        token in gone,
        do: People.push_to(id, nil)
  end

  # The public key itself: what the pin is the digest of.
  defp spki do
    {:Certificate, tbs, _, _} = :public_key.pkix_decode_cert(ServerKey.cert(), :plain)
    # `subjectPublicKeyInfo`, the seventh of a certificate's fields.
    :public_key.der_encode(:SubjectPublicKeyInfo, elem(tbs, 7))
  end
end
