defmodule Loopyard.Remote.Paid do
  @moduledoc """
  Until when each person's remote access is paid: their own subscription
  (their Apple Account), which lets them reach this Loopyard from other
  networks on all their devices. By person id, never by name. Written only
  from the shop's answer to that person's own receipts
  (`Loopyard.Remote.Shop.subscribed/2`), never from what a page says.

  Kept in settings (`remote_paid`: `%{person_id => %{"product", "until"}}`).
  """
  alias Loopyard.Settings

  @key "remote_paid"

  @doc "`%{product:, until:}` (milliseconds) for `person_id`, or nil."
  def get(person_id) do
    case Settings.get(@key, %{}) do
      %{^person_id => %{"until" => until} = paid} when is_integer(until) ->
        %{product: paid["product"], until: until}

      _ ->
        nil
    end
  end

  @doc "Paid until `until` (milliseconds), by `product`."
  def put(person_id, product, until) when is_binary(person_id) and is_integer(until),
    do:
      Settings.put(
        @key,
        Map.put(all(), person_id, %{"product" => product, "until" => until})
      )

  @doc "No longer paid for: none, or the shop gave it no place."
  def clear(person_id) do
    if Map.has_key?(all(), person_id),
      do: Settings.put(@key, Map.delete(all(), person_id)),
      else: :ok
  end

  @doc "Whether `person_id` is paid for now, without any grace."
  def now?(person_id) do
    case get(person_id) do
      %{until: until} -> until > System.os_time(:millisecond)
      nil -> false
    end
  end

  defp all do
    case Settings.get(@key) do
      %{} = map -> map
      _ -> %{}
    end
  end
end
