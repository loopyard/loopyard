defmodule Loopyard.Remote.Paid do
  @moduledoc """
  Until when each person's remote access is paid: their own subscription
  (their Apple Account), which lets them reach this Loopyard from other
  networks on all their devices. By person id, never by name. Written only
  from the shop's answer to that person's own receipts
  (`Loopyard.Remote.Shop.subscribed/2`), never from what a page says.

  Kept in settings (`remote_paid`: `%{person_id => %{"product", "until"}}`).

  What is let in through the relay is decided here, one rule for people
  and machines (`covered?/1`, `machines?/0`). Something is covered when:

  - this server has never heard from the shop (`Loopyard.Remote.Shop.heard?/0`
    is false: no answer kept at all, say the shop was unreachable since it
    started). The one case it fails open: a server whose last answer said
    the place is not for everyone gates;
  - the shop's last answer gave this server a place for everyone (an
    operator's place);
  - the subscription that counts for it is paid until a time less than
    three days gone: a renewal not heard of yet does not lock a paying
    person, or their machines, out. A person's own subscription counts for
    them. A machine has nobody signed in on it: it is the owners', so an
    owner's subscription counts for every machine. A member's does not,
    since what a member pays for is their own way in, not the server's.
  """
  alias Loopyard.{People, Settings}
  alias Loopyard.Remote.Shop

  @key "remote_paid"
  @grace :timer.hours(72)

  @doc "Whether `person` may use this Loopyard through the relay."
  def covered?(%{id: id}), do: open?() or paid?(id)
  def covered?(_nobody), do: false

  @doc """
  Whether a machine's runner may link through the relay: as for an owner
  (`covered?/1`). Direct links are never asked.
  """
  def machines? do
    open?() or Enum.any?(People.list(), &(People.owner?(&1) and paid?(&1.id)))
  end

  defp open?, do: not Shop.heard?() or Shop.everyone?()

  defp paid?(id) do
    case get(id) do
      %{until: until} -> until + @grace > System.os_time(:millisecond)
      nil -> false
    end
  end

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
