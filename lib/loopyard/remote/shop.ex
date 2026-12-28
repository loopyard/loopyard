defmodule Loopyard.Remote.Shop do
  @moduledoc """
  The client of Loopyard's shop (loopyard.ai, `/commerce/apple/*`), which
  decides everything about paying for remote access. What is sold is
  Loopyard Pro, and it belongs to this server: whoever buys it, everyone
  who uses this Loopyard is covered, and so are its machines. This server
  hands the shop the receipts a person's app gave (what Apple signed), with
  its own pin, and keeps what it said:

      POST <shop>/commerce/apple/receipts  {"pin": pin, "receipts": [JWS, …]}
      200 {"place": {"product": id | null, "until": ms} | null,
           "reason": sentence | null}
      422, 429 {"error": sentence}

  With no receipts it is only a question, which this server asks by itself
  to hear of a renewal (`look/0`, `Loopyard.Remote.Renewal`). A place with
  no product is one the operator gave. The last answer is kept in settings
  (`remote_place`); receipts are never kept.

  What is let in through the relay, people and machines, is one rule
  (`covered?/0`): the shop gave this server a place that has not run out
  (`until` has the shop's days of grace in it), or this server has never
  heard from the shop at all. That is the one case it fails open: a server
  whose last answer was no place gates.
  """
  alias Loopyard.{Remote, ServerKey, Settings}

  @products ["ai.loopyard.app.remote.monthly", "ai.loopyard.app.remote.yearly"]

  @doc """
  What Loopyard Pro is sold as in the App Store: one subscription,
  monthly or yearly (one group, so a customer has one or the other).
  """
  def products, do: @products

  @doc "Whether `id` is one of `products/0`."
  def product?(id), do: id in @products

  @doc """
  Hand the receipts a person's app gave to the shop and say what it
  answered: `{:ok, %{place: %{product:, until:} | nil, reason: text | nil}}`
  (milliseconds), or `{:error, text}`, the shop's own sentence or that it
  could not be reached.

  What it said of this server is kept. Given a place, the relay is tried
  again at once. Left with none, the machines linked through the relay are
  let go at once, to meet the door again: it was asked only as each linked.
  Machines linked directly are not touched.
  """
  def subscribed(receipts) when is_list(receipts) and length(receipts) <= 4 do
    if Enum.all?(receipts, &(is_binary(&1) and byte_size(&1) in 100..20_000)) do
      with {:ok, said} <- ask(receipts) do
        if said.place, do: Remote.again()
        {:ok, said}
      end
    else
      {:error, "That is not a receipt."}
    end
  end

  def subscribed(_receipts), do: {:error, "That is not a receipt."}

  @doc """
  Ask whether this server has a place, with no receipts, and keep the
  answer. The relay is tried again only when there was no place before: one
  that will not have this server yet is not asked over and over.
  """
  def look do
    had? = runs?()

    with {:ok, said} <- ask([]) do
      if said.place && not had?, do: Remote.again()
      {:ok, said}
    end
  end

  defp ask(receipts) do
    case Remote.gateway() do
      %{shop: shop} when is_binary(shop) ->
        with {:ok, said} <- claim(shop, receipts) do
          Settings.put("remote_place", (said.place && kept(said.place)) || false)
          unless covered?(), do: Loopyard.Machines.cut(:relayed)
          {:ok, said}
        end

      _ ->
        {:error, "This relay is not one a subscription is for."}
    end
  end

  defp kept(place), do: %{"product" => place.product, "until" => place.until}

  @doc """
  This server's place as the shop last said it, `%{product:, until:}` (run
  out or not), or nil: none, or never heard.
  """
  def place do
    case Settings.get("remote_place") do
      %{"until" => until} = map when is_integer(until) -> %{product: map["product"], until: until}
      _ -> nil
    end
  end

  @doc "Whether this server has heard from the shop at all."
  def heard?, do: Settings.get("remote_place") != nil

  @doc "Whether the shop's last answer gave this server a place that has not run out."
  def runs? do
    case place() do
      %{until: until} -> until > System.os_time(:millisecond)
      nil -> false
    end
  end

  @doc """
  Whether this Loopyard may be used through the relay, by its people and by
  its machines. Direct access is never asked.
  """
  def covered?, do: runs?() or not heard?()

  @again "It is tried again when this page is opened."

  defp claim(shop, receipts) do
    body = Jason.encode!(%{pin: ServerKey.pin(), receipts: receipts})
    url = String.to_charlist(shop <> "/commerce/apple/receipts")

    ssl = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    case :httpc.request(
           :post,
           {url, [], ~c"application/json", body},
           [timeout: 30_000, connect_timeout: 10_000, ssl: ssl],
           body_format: :binary
         ) do
      {:ok, {{_, 200, _}, _, body}} ->
        case Jason.decode(body) do
          {:ok, %{} = answer} ->
            {:ok,
             %{
               place: placed(answer["place"]),
               reason: if(is_binary(answer["reason"]), do: answer["reason"])
             }}

          _ ->
            {:error, "Loopyard's answer could not be read. " <> @again}
        end

      # Not accepted (422), or too many tries (429), with the reason.
      {:ok, {{_, refused, _}, _, body}} when refused in [422, 429] ->
        text =
          case Jason.decode(body) do
            {:ok, %{"error" => text}} when is_binary(text) -> text
            _ -> "The App Store's receipt was not accepted."
          end

        {:error, if(refused == 429, do: text <> " " <> @again, else: text)}

      _ ->
        {:error, "Loopyard could not be reached to check the subscription. " <> @again}
    end
  end

  defp placed(%{"until" => until} = place) when is_integer(until) do
    product = place["product"]
    if product == nil or product?(product), do: %{product: product, until: until}
  end

  defp placed(_), do: nil
end
