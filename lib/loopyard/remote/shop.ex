defmodule Loopyard.Remote.Shop do
  @moduledoc """
  The client of Loopyard's shop (loopyard.ai, `/commerce/apple/*`), which
  decides everything about paying for remote access. This server hands it
  the receipts a person's app gave (what Apple signed), with this server's
  pin, and keeps what it said:

      POST <shop>/commerce/apple/receipts  {"pin": pin, "receipts": [JWS, …]}
      200 {"place": {"product": id | null, "until": ms, "for": "everyone" | "subscriber"} | null,
           "reason": sentence | null}
      422, 429 {"error": sentence}

  A place `for: everyone` is one the operator gave this server: everyone
  on it is covered. A place `for: subscriber` is the person's own
  subscription covering them here (`Loopyard.Remote.Paid`). The server's
  half of the last answer is kept in settings (`remote_place`); receipts
  are never kept.
  """
  alias Loopyard.{Remote, ServerKey, Settings}
  alias Loopyard.Remote.Paid

  @products ["ai.loopyard.app.remote.monthly", "ai.loopyard.app.remote.yearly"]

  @doc """
  What remote access is sold as in the App Store: one subscription,
  monthly or yearly (one group, so a customer has one or the other).
  """
  def products, do: @products

  @doc "Whether `id` is one of `products/0`."
  def product?(id), do: id in @products

  @doc """
  Hand the receipts `person_id`'s app gave to the shop and say what it
  answered: `{:ok, %{place: %{product:, until:, for: :everyone |
  :subscriber} | nil, reason: text | nil}}` (milliseconds), or `{:error,
  text}`, the shop's own sentence or that it could not be reached.

  What it said is kept: the server's place, and, for the person whose
  receipts these are, until when they are paid (none when the shop gave
  their receipts no place, or they have none). Given a place, the relay is
  tried again at once. Left with nothing that covers machines
  (`Loopyard.Remote.Paid.machines?/0`), the machines linked through the
  relay are let go at once, to meet the door again: it was asked only as
  each linked. Machines linked directly are not touched.
  """
  def subscribed(receipts, person_id \\ nil)

  def subscribed(receipts, person_id) when is_list(receipts) and length(receipts) <= 4 do
    if Enum.all?(receipts, &(is_binary(&1) and byte_size(&1) in 100..20_000)) do
      with %{shop: shop} when is_binary(shop) <- Remote.gateway(),
           {:ok, said} <- claim(shop, receipts) do
        keep(said, person_id)
        if said.place, do: Remote.again()
        {:ok, said}
      else
        {:error, text} -> {:error, text}
        _ -> {:error, "This relay is not one a subscription is for."}
      end
    else
      {:error, "That is not a receipt."}
    end
  end

  def subscribed(_receipts, _person), do: {:error, "That is not a receipt."}

  defp keep(said, person_id) do
    Settings.put("remote_place", (said.place && kept(said.place)) || false)

    if is_binary(person_id) do
      case said.place do
        %{for: :subscriber} = place -> Paid.put(person_id, place.product, place.until)
        # Given to everyone: what the person pays is not this server's to know.
        %{for: :everyone} -> :ok
        nil -> Paid.clear(person_id)
      end
    end

    unless Paid.machines?(), do: Loopyard.Machines.cut(:relayed)
  end

  defp kept(place),
    do: %{"product" => place.product, "until" => place.until, "for" => to_string(place.for)}

  @doc """
  This server's place as the shop last said it, `%{product:, until:,
  for:}`, or nil: none, or never heard. For showing only: the relay is
  what lets it in.
  """
  def place do
    case Settings.get("remote_place") do
      %{"until" => until} = map when is_integer(until) ->
        %{product: map["product"], until: until, for: whom(map["for"])}

      _ ->
        nil
    end
  end

  @doc "Whether this server has heard from the shop at all."
  def heard?, do: Settings.get("remote_place") != nil

  @doc "Whether the shop last said everyone on this server is covered, and it has not run out."
  def everyone? do
    case place() do
      %{for: :everyone, until: until} -> until > System.os_time(:millisecond)
      _ -> false
    end
  end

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
    given = whom(place["for"])

    cond do
      given == :everyone and (product == nil or product?(product)) ->
        %{product: product, until: until, for: :everyone}

      product?(product) ->
        %{product: product, until: until, for: :subscriber}

      true ->
        nil
    end
  end

  defp placed(_), do: nil

  defp whom("everyone"), do: :everyone
  defp whom(_), do: :subscriber
end
