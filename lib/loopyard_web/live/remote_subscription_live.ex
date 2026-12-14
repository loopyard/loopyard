defmodule LoopyardWeb.RemoteSubscriptionLive do
  @moduledoc """
  Remote access, sold: working on this Loopyard from anywhere. Each person
  subscribes for themselves (their Apple Account), and it covers them on
  all their devices and their other Loopyard servers.

  Remote access goes on here when Loopyard's relay has no place for this
  Loopyard (`LoopyardWeb.RemoteLive`), a person arriving through the relay
  who is not covered is brought here (`LoopyardWeb.RemoteGate`), and
  anyone may open it to subscribe. It takes the whole page to say what
  it is before the plans.

  The plans are the App Store's, in its own words (`LoopyardWeb.RemoteStore`):
  bought in the app, through the system's sheet; a browser is told so and
  shown the way to the app. Once the shop says the person is covered,
  remote access is turned on if it was not (by an owner), and the page
  goes back to Remote access.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{People, Remote}
  alias LoopyardWeb.{RemoteGate, RemoteLive, RemoteStore}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Remote.subscribe()
    person = socket.assigns.person

    socket =
      socket
      |> assign(page_title: "Remote access", name: Flow.name())
      |> assign(owner?: People.owner?(person))
      |> assign(app?: LoopyardWeb.Shell.app?(socket))
      # Brought here by the gate: away, and not covered.
      |> assign(away?: LoopyardWeb.Remote.relayed?(socket) and not RemoteGate.covered?(person))
      |> RemoteStore.init()
      # The plan chosen, the system's sheet open, and how a purchase that
      # gave no receipt ended.
      |> assign(chosen: nil, buying: nil, bought: nil)

    # Already theirs: nothing to sell.
    if RemoteStore.yours?(person),
      do: {:ok, push_navigate(socket, to: ~p"/remote")},
      else: {:ok, socket}
  end

  @impl true
  def handle_info({:shop, {:ok, %{place: place}} = said}, socket) when place != nil do
    socket = RemoteStore.heard(socket, said)

    if RemoteStore.yours?(socket.assigns.person) do
      # Covered: on, if it was not already and this is an owner, and back
      # to Remote access.
      if socket.assigns.owner? and Remote.config() == nil do
        gateway = Remote.gateway()
        Remote.turn_on(gateway.relay, "", gateway.key)
      end

      {:noreply, push_navigate(socket, to: ~p"/remote")}
    else
      {:noreply, assign(socket, buying: nil)}
    end
  end

  def handle_info({:shop, said}, socket) do
    socket = RemoteStore.heard(socket, said)

    bought =
      if socket.assigns.bought == "restoring", do: "none", else: socket.assigns.bought

    {:noreply, assign(socket, buying: nil, bought: bought)}
  end

  def handle_info(_changed, socket), do: {:noreply, socket}

  @impl true
  def handle_event("choose", %{"plan" => id}, socket) do
    if Enum.any?(socket.assigns.products, &(&1["id"] == id)),
      do: {:noreply, assign(socket, chosen: id)},
      else: {:noreply, socket}
  end

  # The purchase sheet is the system's: the page names the product.
  def handle_event("buy", params, %{assigns: %{person: %{id: _}, buying: nil}} = socket) do
    case chosen(socket.assigns, params["plan"]) do
      %{"id" => id} ->
        {:noreply,
         socket |> assign(chosen: id, buying: "buy", bought: nil) |> push_event("buy", %{id: id})}

      nil ->
        {:noreply, socket}
    end
  end

  def handle_event("restore", _params, %{assigns: %{person: %{id: _}}} = socket),
    do: {:noreply, socket |> assign(buying: "restore", bought: nil) |> push_event("restore", %{})}

  # How a purchase that gave no receipt ended: cancelled, pending or failed.
  def handle_event("bought", %{"status" => status}, socket)
      when status in ~w(cancelled pending failed),
      do: {:noreply, assign(socket, buying: nil, bought: status)}

  def handle_event("receipts", %{"restored" => true, "receipts" => []} = params, socket),
    do:
      handle_event(
        "receipts",
        Map.delete(params, "restored"),
        assign(socket, bought: "restoring")
      )

  def handle_event(event, params, socket) do
    case RemoteStore.event(event, params, socket) do
      :pass -> {:noreply, socket}
      done -> done
    end
  end

  # The product chosen, or the first the store sells.
  defp chosen(assigns, id) do
    Enum.find(assigns.products, &(&1["id"] == (id || assigns.chosen))) ||
      List.first(assigns.products)
  end

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        plan: chosen(assigns, nil),
        said: with({:ok, said} <- assigns.shop, do: said, else: (_ -> nil)),
        error: with({:error, text} <- assigns.shop, do: text, else: (_ -> nil))
      )

    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:settings}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      back={~p"/remote"}
      back_label="Remote access"
    >
      <div class="mx-auto max-w-4xl px-mid pb-apart md:pt-major">
        <p :if={@away?} id="subscribe-away" class="mx-auto max-w-2xl pb-major text-center text-body">
          You are away from {@name}'s network. To use it from here, subscribe to remote access.
        </p>

        <%!-- What it is, large: the page is an offer. --%>
        <header class="mx-auto max-w-2xl text-center">
          <h1 id="subscribe-head" class="text-display font-semibold tracking-tight">
            Work from anywhere
          </h1>
          <p class={["pt-mid text-lead", soft_class()]}>
            Connect to {@name} from any network, on your phone, tablet and Mac.
          </p>
        </header>

        <div class="mx-auto max-w-2xl pt-major">
          <RemoteLive.way
            promise
            stage={:on}
            name={@name}
            device={assigns[:device]}
            relay="Loopyard"
          />
        </div>

        <div class="grid gap-apart pt-apart md:grid-cols-[minmax(0,1fr)_minmax(0,22rem)] md:items-start">
          <ul id="subscribe-what" class="space-y-major">
            <.good icon={:globe} title="Any network">
              Mobile data, a hotel's Wi-Fi, an office.
            </.good>
            <.good icon={:phone} title="All your devices">
              Every phone, tablet and Mac you sign in to {@name} with.
            </.good>
            <.good icon={:plug} title="Nothing to set up">
              No router settings, no ports to open.
            </.good>
            <.good icon={:lock} title="Private">
              Sealed between your device and {@name}. Loopyard carries it and cannot read it.
            </.good>
            <.good icon={:check} title="Cancel any time">
              In your App Store account.
            </.good>
          </ul>

          <section
            id="subscribe-offer"
            class="rounded-2xl border border-black/10 bg-white p-major shadow-sm shadow-black/5 dark:border-white/10 dark:bg-white/5"
          >
            <h2 class="text-lead font-semibold">Remote access</h2>
            <p class={["pt-minor text-body", soft_class()]}>
              Yours, on all your devices and your other Loopyard servers. Everyone else who uses {@name} subscribes for themselves.
            </p>

            <%!-- The store, where there is one (the app). Draws nothing. --%>
            <RemoteStore.hook />

            <div class="space-y-mid pt-major text-body">
              <p :if={@store == nil} id="subscribe-checking" role="status">
                Asking the App Store…
              </p>

              <%!-- No store here: a browser, or an app that cannot buy. --%>
              <div :if={@store == false} id="subscribe-in-app" class="space-y-mid">
                <p :if={!@app?}>
                  It is bought in the Loopyard app, on iPhone, iPad or Mac. Open this page there.
                </p>
                <p :if={@app?}>
                  This copy of the app cannot buy from the App Store. It is bought in the Loopyard app from the App Store, on iPhone, iPad or Mac.
                </p>
                <div class="flex flex-wrap items-center gap-near">
                  <a
                    :if={!@app?}
                    href="/app/here"
                    id="subscribe-launch"
                    class={button_class(:primary)}
                  >
                    Launch the app
                  </a>
                  <.app_store_badge id="subscribe-app-store" />
                </div>
              </div>

              <%= if @store == true do %>
                <p :if={@asking or @buying} id="subscribe-waiting" role="status">
                  {case {@buying, @asking} do
                    {"buy", false} -> "Subscribe in the App Store to finish."
                    {"buy", true} -> "Subscribed. Turning on remote access…"
                    {"restore", false} -> "Asking the App Store…"
                    _ -> "Checking with Loopyard…"
                  end}
                </p>

                <p :if={@bought == "cancelled"} id="subscribe-bought" role="status">
                  Nothing was bought.
                </p>
                <p :if={@bought == "pending"} id="subscribe-bought" role="status">
                  The App Store is waiting on an approval. This page carries on by itself once it is given.
                </p>
                <p :if={@bought == "failed"} id="subscribe-bought" role="status">
                  The App Store could not finish that. Nothing was charged. Try again in a moment.
                </p>
                <p :if={@bought == "none"} id="subscribe-bought" role="status">
                  This Apple Account has nothing to restore.
                </p>

                <p :if={@error} id="subscribe-said">{@error}</p>

                <%!-- A subscription already, that does not cover this
                Loopyard: the shop's reason, and the system's page for it. --%>
                <div :if={@said && @receipts != []} class="space-y-mid">
                  <p id="subscribe-said">
                    {@said.reason || "Your subscription does not cover #{@name}."}
                  </p>
                  <.button id="subscribe-manage" phx-click="manage">Manage subscription</.button>
                </div>

                <p :if={@said && @receipts == [] && @products == []} id="subscribe-none">
                  The App Store has nothing to offer here yet. Try again later.
                </p>

                <form
                  :if={@said && @receipts == [] && @products != []}
                  id="subscribe-form"
                  phx-change="choose"
                  phx-submit="buy"
                  class="space-y-mid"
                >
                  <fieldset id="subscribe-plans" class="space-y-near">
                    <legend class="sr-only">How often to pay</legend>
                    <label
                      :for={product <- @products}
                      id={"subscribe-plan-" <> product["id"]}
                      class={[
                        "flex cursor-pointer items-start gap-mid rounded-xl border p-mid",
                        "border-black/10 has-[:checked]:border-brand-iris has-[:checked]:bg-brand-iris/5",
                        "dark:border-white/15 dark:has-[:checked]:border-brand-iris-bright dark:has-[:checked]:bg-brand-iris-bright/10"
                      ]}
                    >
                      <input
                        type="radio"
                        name="plan"
                        value={product["id"]}
                        checked={product["id"] == @plan["id"]}
                        disabled={@buying != nil}
                        class="mt-minor size-4 flex-none accent-brand-iris"
                      />
                      <span class="min-w-0">
                        <span class="block font-semibold">{product["name"]}</span>
                        <span class={["block text-meta", soft_class()]}>
                          {RemoteStore.terms(product)}
                        </span>
                      </span>
                    </label>
                  </fieldset>
                  <.button
                    type="submit"
                    kind={:primary}
                    id="subscribe-buy"
                    class="w-full"
                    disabled={@buying != nil}
                  >
                    Subscribe
                  </.button>
                  <p id="subscribe-small" class={["text-meta", quiet_class()]}>
                    It renews at the same price until you cancel it in your App Store account, at least a day before it renews.
                    <a href="https://loopyard.ai/terms" class="underline">Terms</a>
                    and <a href="https://loopyard.ai/privacy" class="underline">privacy</a>.
                  </p>
                  <button
                    type="button"
                    id="subscribe-restore"
                    phx-click="restore"
                    disabled={@buying != nil}
                    class={[
                      "focus-ring inline-flex min-h-11 items-center text-meta underline md:min-h-9",
                      quiet_class()
                    ]}
                  >
                    Restore a purchase
                  </button>
                </form>
              <% end %>
            </div>
          </section>
        </div>
      </div>
    </.shell>
    """
  end

  attr :icon, :atom, required: true
  attr :title, :string, required: true
  slot :inner_block, required: true

  # One thing you get: its sign, a few words, and a sentence.
  defp good(assigns) do
    ~H"""
    <li class="flex gap-mid">
      <.line_icon name={@icon} class={["mt-minor size-5", tone_class(:live)]} />
      <span class="min-w-0">
        <span class="block text-body font-semibold">{@title}</span>
        <span class={["block text-body", soft_class()]}>{render_slot(@inner_block)}</span>
      </span>
    </li>
    """
  end
end
