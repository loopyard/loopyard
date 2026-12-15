defmodule LoopyardWeb.RemoteStore do
  @moduledoc """
  The store's half of Remote access, shared by its two pages (`RemoteLive`,
  `RemoteSubscriptionLive`): the `Subscribe` hook says whether there is an
  App Store here (the app) and what it sells in its own words, and hands
  on every subscription the customer has; this hands those to the shop
  (`Loopyard.Remote.Shop.subscribed/2`), as the signed-in person's, which
  keeps what it said. The hook only carries; everything is decided here
  and at the shop.

  Assigns: `store` (nil until the hook says, false where there is none),
  `products` (the App Store's, monthly first), `receipts`, `shop` (the
  last answer), `asking`.
  """
  use Phoenix.Component
  import Phoenix.LiveView, only: [push_event: 3]

  alias Loopyard.Remote.{Paid, Shop}

  def init(socket) do
    assign(socket,
      store: nil,
      products: [],
      receipts: [],
      shop: nil,
      asking: false
    )
  end

  attr :id, :string, default: "remote-store"

  @doc "The hook's element: draws nothing."
  def hook(assigns) do
    ~H"""
    <div
      id={@id}
      phx-hook="Subscribe"
      phx-update="ignore"
      data-products={Enum.join(Shop.products(), " ")}
      hidden
    >
    </div>
    """
  end

  @doc """
  The hook's events. `{:noreply, socket}`, or `:pass` for one that is not
  the store's. Receipts are a signed-in person's own, and count for them.
  """
  def event("store", %{"products" => list}, socket) when is_list(list) do
    by_id = for %{"id" => id} = product <- list, Shop.product?(id), into: %{}, do: {id, product}
    products = for id <- Shop.products(), product = by_id[id], do: product
    {:noreply, assign(socket, store: true, products: products)}
  end

  def event("store", _none, socket), do: {:noreply, assign(socket, store: false, products: [])}

  def event("receipts", %{"receipts" => list}, %{assigns: %{person: %{id: _}}} = socket)
      when is_list(list) do
    receipts =
      for %{"id" => id, "receipt" => receipt} <- list,
          Shop.product?(id) and is_binary(receipt),
          uniq: true,
          do: receipt

    {:noreply, socket |> assign(store: true, receipts: receipts) |> ask()}
  end

  def event("manage", _params, socket), do: {:noreply, push_event(socket, "manage", %{})}
  def event(_event, _params, _socket), do: :pass

  # Asked of the shop away from the page, which is told when it answers.
  defp ask(socket) do
    page = self()
    receipts = socket.assigns.receipts
    person = socket.assigns.person.id
    Task.start(fn -> send(page, {:shop, Shop.subscribed(receipts, person)}) end)
    assign(socket, asking: true)
  end

  @doc "What the shop said, as the page keeps it."
  def heard(socket, said), do: assign(socket, shop: said, asking: false)

  @doc """
  The person's own remote access: `{:everyone, until}` when the server's
  place is for everyone, `{:paid, %{product:, until:}}` when their own
  subscription pays for it (run out or not), else nil.
  """
  def yours(person) do
    cond do
      Shop.everyone?() -> {:everyone, Shop.place().until}
      paid = person && Paid.get(person.id) -> {:paid, paid}
      true -> nil
    end
  end

  @doc "Paid for now: for everyone, or by their own subscription."
  def yours?(person) do
    case yours(person) do
      {:everyone, _} -> true
      {:paid, %{until: until}} -> future?(until)
      nil -> false
    end
  end

  def future?(ms), do: is_integer(ms) and ms > System.os_time(:millisecond)

  def date(ms), do: ms |> DateTime.from_unix!(:millisecond) |> Calendar.strftime("%-d %b %Y")

  @doc """
  The App Store's own words for what a product costs this customer: the
  free start first when the store offers it to them.
  """
  def terms(product) do
    price = "#{product["price"]} #{per(product["period"])}" |> String.trim()

    case free(product) do
      nil -> price
      period -> "Free for #{period}, then #{price}"
    end
  end

  @doc "How often a product renews, in the store's words: `every month`."
  def every(%{"period" => %{"unit" => unit, "count" => 1}}), do: "every " <> unit
  def every(%{"period" => %{"unit" => unit, "count" => n}}), do: "every #{n} #{unit}s"
  def every(_product), do: "automatically"

  @doc "The free start the store offers this customer, as `a week`, or nil."
  def free(%{"intro" => %{"kind" => "free_trial", "period" => %{"unit" => unit, "count" => n}}}),
    do: if(n == 1, do: "a " <> unit, else: "#{n} #{unit}s")

  def free(_product), do: nil

  defp per(%{"unit" => unit, "count" => 1}), do: "a " <> unit
  defp per(%{"unit" => unit, "count" => count}), do: "every #{count} #{unit}s"
  defp per(_), do: ""
end
