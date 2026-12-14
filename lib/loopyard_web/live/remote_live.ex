defmodule LoopyardWeb.RemoteLive do
  @moduledoc """
  Remote access: reaching this Loopyard from any network in the Loopyard
  app, through a relay that carries the connection and cannot read it
  (`Loopyard.Remote`).

  It leads with the device in hand: a picture of how it reaches this
  Loopyard right now, direct or through the relay, and whether the relay
  is there. In the app, the say over that: Automatic, Direct only or
  Always the relay. Then the switch and how it stands: off, connecting,
  on, or what the relay said when it would not have it and what to do
  then. Devices are added on their own page (`LoopyardWeb.AddDeviceLive`).
  A browser cannot check this Loopyard's key, so the relay carries none.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{People, Remote}
  alias LoopyardWeb.UI.Devices

  @impl true
  def mount(_params, session, socket) do
    if connected?(socket) do
      Remote.subscribe()
    end

    {:ok,
     socket
     |> assign(page_title: "Remote access", error: nil, form: nil)
     |> assign(owner?: People.owner?(socket.assigns.person))
     |> assign(app?: LoopyardWeb.Shell.app?(socket))
     # The store's half (the `Subscribe` hook): whether there is one, what
     # it sells, the customer's receipts, and what the shop said of them.
     |> assign(store: nil, products: %{}, receipts: [], shop: nil, asking: false)
     |> assign(buying: nil, bought: nil, moving: nil, kept: Remote.place())
     # How the app was told to reach this Loopyard, as it says itself
     # (`LoopyardWeb.Pass`), and the page's own address for it to come back to.
     |> assign(route: session["route"], here: nil)
     # Whether this page itself came through the relay: turning remote
     # access off then cuts off whoever is doing it. By the door the
     # connection came in, which the page's own script cannot say otherwise.
     |> assign(closing: false, word: "", through?: LoopyardWeb.Remote.relayed?(socket))
     |> load()}
  end

  @impl true
  def handle_params(_params, uri, socket), do: {:noreply, assign(socket, here: uri)}

  # What tells the app how to reach this Loopyard from now on: by itself
  # (direct on its own network, the relay elsewhere), only ever direct, or
  # always the relay.
  # The app keeps the choice, looks for the way at once, and comes back to
  # this page. It needs nothing from here but the word: it already knows
  # this server's addresses and key.
  defp route(mode, here),
    do: "loopyard://route?" <> URI.encode_query(%{"mode" => mode, "page" => here || ""})

  defp load(socket) do
    config = Remote.config()
    relay = Remote.gateway()

    form =
      socket.assigns.form ||
        %{"name" => "", "relay" => "", "key" => ""}

    assign(socket,
      config: config,
      status: Remote.status(),
      browser: Remote.browser(),
      relay: relay,
      form: form
    )
  end

  @impl true
  def handle_info({:shop, said}, socket) do
    {:noreply,
     socket
     |> assign(shop: said, asking: false, buying: nil, kept: Remote.place())
     |> load()}
  end

  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event("typed", params, socket),
    do: {:noreply, assign(socket, form: typed(params), error: nil)}

  # Only from off: turned on, it is turned off (and asked about) before it
  # is pointed anywhere else.
  def handle_event("on", _params, %{assigns: %{owner?: true, config: config}} = socket)
      when config != nil,
      do: {:noreply, socket}

  def handle_event("on", params, %{assigns: %{owner?: true}} = socket) do
    form = typed(params)
    relay = socket.assigns.relay
    own? = String.trim(form["relay"] || "") != ""

    result =
      if own?,
        do: Remote.turn_on(form["relay"], form["name"] || "", form["key"]),
        else: Remote.turn_on(relay.relay, form["name"] || "", relay.key)

    case result do
      :ok -> {:noreply, socket |> assign(form: form, error: nil) |> load()}
      {:error, text} -> {:noreply, assign(socket, form: form, error: text)}
    end
  end

  # The app's half of the page (the `Subscribe` hook) says whether there is
  # a store here and what it sells: the names and prices are the App Store's
  # own words for this customer, never ours.
  def handle_event("store", %{"products" => list}, socket) when is_list(list) do
    products = for %{"id" => id} = product <- list, Remote.slot(id), into: %{}, do: {id, product}
    {:noreply, assign(socket, store: true, products: products)}
  end

  def handle_event("store", _none, socket),
    do: {:noreply, assign(socket, store: false, products: %{})}

  # Every subscription the customer has among ours, as Apple signed them:
  # on opening, after buying, restoring or managing, and when the store says
  # something changed. All of them go to the shop together, which decides.
  def handle_event(
        "receipts",
        %{"receipts" => list} = params,
        %{assigns: %{owner?: true}} = socket
      )
      when is_list(list) do
    receipts =
      for %{"id" => id, "receipt" => receipt} <- list,
          Remote.slot(id) && is_binary(receipt),
          uniq: true,
          do: receipt

    bought =
      if params["restored"] == true and receipts == [], do: "none", else: socket.assigns.bought

    {:noreply,
     socket
     |> assign(store: true, receipts: receipts, bought: bought)
     |> ask(nil)}
  end

  # The purchase sheet is the system's: the page names the product, and the
  # token that says it is for this server goes with it into Apple's receipt.
  def handle_event("buy", %{"id" => id}, %{assigns: %{owner?: true}} = socket) do
    if Remote.slot(id),
      do:
        {:noreply,
         socket
         |> assign(buying: id, bought: nil)
         |> push_event("buy", %{id: id, account: Remote.account()})},
      else: {:noreply, socket}
  end

  def handle_event("restore", _params, %{assigns: %{owner?: true}} = socket),
    do: {:noreply, socket |> assign(buying: "restore", bought: nil) |> push_event("restore", %{})}

  def handle_event("manage", _params, socket), do: {:noreply, push_event(socket, "manage", %{})}

  # How a purchase that gave no receipt ended: cancelled, pending or failed.
  def handle_event("bought", %{"status" => status}, socket)
      when status in ~w(cancelled pending failed),
      do: {:noreply, assign(socket, buying: nil, bought: status)}

  # A subscription another server has: asked about first, since that
  # server loses its place. One that is free is used at once.
  def handle_event("move", %{"id" => id}, %{assigns: %{owner?: true}} = socket) do
    case Enum.find(subscriptions(socket.assigns.shop), &(&1.product == id)) do
      %{state: :elsewhere} -> {:noreply, assign(socket, moving: id)}
      %{state: :free} -> {:noreply, socket |> assign(buying: "move") |> ask(id)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("move-keep", _params, socket), do: {:noreply, assign(socket, moving: nil)}

  def handle_event(
        "move-confirmed",
        %{"id" => id},
        %{assigns: %{owner?: true, moving: id}} = socket
      ),
      do: {:noreply, socket |> assign(buying: "move") |> ask(id)}

  # Turning it off while devices are using it is asked about first: it
  # cannot be undone from away. Not connected, there is nothing to lose.
  def handle_event("browser-on", params, %{assigns: %{owner?: true}} = socket) do
    Remote.browser_on(params["name"])
    {:noreply, load(socket)}
  end

  def handle_event("browser-off", _params, %{assigns: %{owner?: true}} = socket) do
    Remote.browser_off()
    {:noreply, load(socket)}
  end

  def handle_event("off", _params, %{assigns: %{owner?: true, closing: false}} = socket) do
    if stage(socket.assigns.config, socket.assigns.status) == :on do
      {:noreply, assign(socket, closing: true, word: "")}
    else
      Remote.turn_off()
      {:noreply, load(socket)}
    end
  end

  def handle_event("keep", _params, socket),
    do: {:noreply, assign(socket, closing: false, word: "")}

  def handle_event("off-typed", %{"word" => word}, socket),
    do: {:noreply, assign(socket, word: word)}

  # Through the relay, the word has to be typed: whoever does this is
  # cutting off the device in their hand.
  def handle_event("off-confirmed", params, %{assigns: %{owner?: true, closing: true}} = socket) do
    if not socket.assigns.through? or sure?(params["word"]) do
      Remote.turn_off()
      {:noreply, socket |> assign(closing: false, word: "") |> load()}
    else
      {:noreply, socket}
    end
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  # Asked of the shop away from the page, which is told when it answers.
  defp ask(socket, move) do
    page = self()
    receipts = socket.assigns.receipts
    Task.start(fn -> send(page, {:shop, Remote.subscribed(receipts, move)}) end)
    assign(socket, asking: true, moving: nil)
  end

  defp subscriptions({:ok, %{subscriptions: list}}), do: list
  defp subscriptions(_shop), do: []

  @word "disconnect"
  defp sure_word, do: @word
  defp sure?(word), do: is_binary(word) and String.downcase(String.trim(word)) == @word

  defp typed(params), do: Map.take(params, ~w(name relay key))

  defp host(config) do
    {host, _port} = config[:relay]
    to_string(host)
  end

  # Why it is not connected, for a person: what happened, and what to do.
  # A name or a relay that was refused is the owner's to change, by turning
  # it off and on again; anything else is the network's, and is tried again
  # without them.
  defp why(text, own?) do
    cond do
      # Loopyard's own relay is a subscription; when a place it had ran out,
      # the relay says the day.
      text =~ "not let in" and own? ->
        {:subscribe, "Remote access is a subscription",
         case Regex.run(~r/; its place here ended on (\d{4}-\d{2}-\d{2})/, text) do
           [_, day] ->
             "This Loopyard's place on the relay ended on #{day}. Start it again to reach it from anywhere."

           _ ->
             "It keeps this Loopyard reachable from any network. One subscription is for one Loopyard server, on every device of everyone who uses it."
         end}

      text =~ "not let in" ->
        {:waiting, "Waiting for a place on the relay",
         "This relay has not let this Loopyard in yet. Whoever runs it lets it in by this key:"}

      text =~ "another key" ->
        {:name, "That name is taken", "Another Loopyard already has it at this relay."}

      text =~ "refused the name" ->
        {:name, "The relay did not allow that name", said(text)}

      text =~ "nxdomain" ->
        {:away, "Can't find the relay",
         "Its address was not found. Check this computer is online."}

      text =~ "econnrefused" or text =~ "timeout" ->
        {:away, "The relay is not answering",
         "It may be down for a moment, or this computer may be offline."}

      text =~ "not the relay" ->
        {:name, "That is not the relay",
         "What answered at that address holds a different key from the one you gave."}

      true ->
        {:away, "Not connected", said(text)}
    end
  end

  # The relay's own words, as a sentence.
  defp said(text), do: String.capitalize(text)

  # How the page stands, in one word, for the picture and the words under it.
  defp stage(nil, _status), do: :off
  defp stage(_config, %{up: true}), do: :on
  defp stage(_config, %{error: error}) when is_binary(error), do: :trouble
  defp stage(_config, _status), do: :connecting

  @impl true
  def render(assigns) do
    assigns =
      assign(assigns,
        stage: stage(assigns.config, assigns.status),
        sub: sub(assigns),
        paying?:
          stage(assigns.config, assigns.status) == :trouble and
            match?({:subscribe, _, _}, why(assigns.status.error, Remote.gateway?(assigns.config))),
        name: Flow.name(),
        own_relay?: String.trim(assigns.form["relay"] || "") != ""
      )

    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:settings}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title="Remote access"
      back={~p"/settings"}
      back_label="Settings"
      centered
    >
      <:sub>
        Use {@name} from any network, in the
        <span :if={@app?}>Loopyard app</span><.text_link
          :if={!@app?}
          href="/app?at=/remote"
          id="remote-get-app"
        >Loopyard app</.text_link>.
      </:sub>

      <div class="max-w-2xl space-y-major px-mid">
        <.way
          stage={@stage}
          name={@name}
          through?={@through?}
          device={assigns[:device]}
          relay={if @config, do: host(@config), else: "Loopyard's relay"}
        />

        <.note :if={!@owner?} id="remote-owner-only">
          Only an owner can turn remote access on or off. {if @config,
            do: "It is on.",
            else: "It is off."}
        </.note>

        <%!-- Off: one thing to do. --%>
        <form
          :if={@owner? and @stage == :off}
          id="remote-form"
          phx-submit="on"
          phx-change="typed"
          class="space-y-mid"
        >
          <div id="remote-off" class="space-y-mid">
            <.note>
              {@name} connects out to a relay and waits there. The Loopyard app reaches it through the relay, sealed with {@name}'s own key, so the relay cannot read anything. Nothing is opened on your router.
            </.note>
            <.alert :if={@error}>{@error}</.alert>
            <.button type="submit" kind={:primary} id="remote-on">Turn on remote access</.button>
          </div>

          <details id="remote-options" open={@own_relay?}>
            <summary class={["cursor-pointer py-near text-meta", tone_class(:live)]}>
              Use another relay
            </summary>
            <div class="space-y-mid pt-near">
              <p id="remote-relay" class={["text-meta", quiet_class()]}>
                Left empty, it uses Loopyard's, at <span class="literal">{@relay.relay}</span>.
              </p>
              <.field label="The relay's address" hint="Such as relay.example.com:4444.">
                <.input name="relay" value={@form["relay"]} literal autocomplete="off" />
              </.field>
              <.field
                label="Its key"
                hint="The sha256// line its operator gives you. Empty if it has a certificate everyone trusts."
              >
                <.input name="key" value={@form["key"]} literal autocomplete="off" />
              </.field>
              <.field label="Name" hint="Only if that relay lets you ask for one.">
                <.input name="name" value={@form["name"]} literal autocomplete="off" />
              </.field>
            </div>
          </details>
        </form>

        <%!-- The store, where there is one (the app): asked what it sells, and
        for the newest receipt, whenever an owner has this page open on
        Loopyard's own relay. Draws nothing. --%>
        <div
          :if={@owner? and Remote.gateway?(@config)}
          id="remote-store"
          phx-hook="Subscribe"
          phx-update="ignore"
          data-products={Enum.join(Remote.products(), " ")}
          hidden
        >
        </div>

        <%!-- Turned on, not there yet: how it stands, and what to do if anything. --%>
        <p :if={@owner? and @stage == :connecting} id="remote-status" role="status" class="text-body">
          Connecting to {host(@config)}…
        </p>

        <Flow.problem
          :if={@owner? and @stage == :trouble}
          id="remote-status"
          title={elem(why(@status.error, Remote.gateway?(@config)), 1)}
        >
          <% {kind, _title, line} = why(@status.error, Remote.gateway?(@config)) %>
          <p id="remote-error">{line}</p>
          <.code :if={kind == :waiting} copy id="remote-key" text={Loopyard.ServerKey.pin()} />
          <p :if={kind in [:away, :waiting]}>
            Nothing to do here: it keeps trying, and connects by itself.
          </p>
          <.subscription
            :if={kind == :subscribe}
            sub={@sub}
            store={@store}
            app?={@app?}
            name={@name}
            buying={@buying}
            asking={@asking}
            bought={@bought}
            moving={@moving}
            offer
          />
          <p :if={kind == :name}>Turn it off below, then turn it on again with another.</p>
        </Flow.problem>

        <%!-- In the app, which way this device takes: by itself, only ever
        direct, or always the relay. An app that does not say it knows of
        the choice is not offered it. --%>
        <section :if={@stage == :on and @app? and @route != nil} id="remote-route">
          <h2 class="pb-mid text-lead font-semibold">This device connects</h2>
          <div
            role="group"
            aria-label="How this device connects"
            class={["grid grid-cols-3 gap-minor rounded-xl p-minor", inset_class()]}
          >
            <a
              :for={
                {mode, label} <- [
                  {"auto", "Automatic"},
                  {"direct", "Direct only"},
                  {"relay", "Relay only"}
                ]
              }
              id={"remote-route-" <> mode}
              href={route(mode, @here)}
              aria-current={
                (@route == mode or (mode == "auto" and @route not in ["direct", "relay"])) && "true"
              }
              class={[
                "focus-ring flex min-h-10 items-center justify-center rounded-lg px-near text-center text-meta font-semibold",
                "aria-[current]:bg-white aria-[current]:shadow-sm dark:aria-[current]:bg-white/15",
                quiet_class(),
                "aria-[current]:text-neutral-900 dark:aria-[current]:text-neutral-100"
              ]}
            >
              {label}
            </a>
          </div>
          <p id="remote-route-said" class={["pt-mid text-meta", quiet_class()]}>
            {case @route do
              "direct" ->
                "Never through the relay. Away from #{@name}'s network it cannot connect, and says the relay is there."

              "relay" ->
                "Always through the relay, even on #{@name}'s network."

              _ ->
                "Direct on #{@name}'s network, the relay everywhere else. It looks again each time the app is opened."
            end}
          </p>
        </section>

        <%!-- Browsers through the relay: off until the owner says. The
        name to ask for is only offered at /remote/browser, for a relay
        that answers to another. --%>
        <.ruled
          :if={@owner? and @stage == :on}
          id="remote-browser"
          title="Web browsers"
        >
          <p id="remote-browser-said" class={["pt-minor text-meta", quiet_class()]}>
            {case @browser do
              %{state: :off} ->
                "Off. Away from #{@name}'s network it is the Loopyard app only. Turning this on lets any web browser open #{@browser.name}, and makes that name public."

              %{state: :asking} ->
                "Getting a certificate for #{@browser.name}…"

              %{state: :ready} ->
                "On. Any web browser can open the address below and ask to be let in."

              %{state: :failed, error: error} ->
                "Not working: #{error || "no certificate yet"}"
            end}
          </p>
          <p :if={@browser.state == :ready} class="pt-near text-body">
            <.text_link
              id="remote-browser-address"
              href={"https://" <> @browser.name}
              target="_blank"
              rel="noopener"
              data-shell="external"
            >
              <span class="literal break-all">https://{@browser.name}</span>
            </.text_link>
          </p>
          <form
            :if={@browser.state in [:off, :failed]}
            id="remote-browser-form"
            phx-submit="browser-on"
            class="space-y-mid pt-mid"
          >
            <.field
              :if={@live_action == :browser}
              label="Name to ask for"
              hint="Leave it as it is unless the relay answers to another."
            >
              <.input name="name" literal value={@browser.name} autocomplete="off" />
            </.field>
            <.button type="submit" id="remote-browser-on">
              {if @browser.state == :failed, do: "Try again", else: "Turn on"}
            </.button>
          </form>
          <div :if={@browser.on} class="pt-mid">
            <.button id="remote-browser-off" phx-click="browser-off">
              Turn off web browsers
            </.button>
          </div>
        </.ruled>

        <%!-- Paid for and not in trouble: that it is, until when, and the
        system's page to change it. --%>
        <.ruled
          :if={
            @owner? and @stage != :off and !@paying? and @sub.place != nil and
              Remote.gateway?(@config)
          }
          id="remote-subscription"
          title="Subscription"
        >
          <.subscription
            sub={@sub}
            store={@store}
            app?={@app?}
            name={@name}
            buying={@buying}
            asking={@asking}
            bought={@bought}
            moving={@moving}
            class="pt-minor"
          />
        </.ruled>

        <%!-- Off again: its own place, said plainly, away from what to do next. --%>
        <.ruled
          :if={@owner? and @stage != :off}
          id="remote-turn-off"
        >
          <div :if={!@closing}>
            <h2 class="text-body font-semibold">Turn off remote access</h2>
            <p class={["pt-minor text-meta", quiet_class()]}>
              Devices away from {@name}'s network stop reaching it. On its own network nothing changes.
            </p>
            <.button id="remote-off-button" class="mt-mid" phx-click="off">Turn off</.button>
          </div>
          <form
            :if={@closing}
            id="remote-off-confirm"
            phx-submit="off-confirmed"
            phx-change="off-typed"
            class={["space-y-mid rounded-xl p-mid", inset_class()]}
          >
            <p class="text-body font-semibold">
              {if @through?,
                do: "This disconnects the device you are holding",
                else: "Turn off remote access?"}
            </p>
            <p :if={@through?} id="remote-off-here" class="text-body">
              You are reaching {@name} through remote access right now. Off, this device and every other one away from {@name}'s network are cut off at once. It can only be turned on again at {@name} itself, or on its network.
            </p>
            <p :if={!@through?} class="text-body">
              Every device away from {@name}'s network is cut off at once. It can only be turned on again here, or on {@name}'s network.
            </p>
            <.field :if={@through?} label={"Type #{sure_word()} to turn it off"}>
              <.input
                name="word"
                value={@word}
                literal
                autocomplete="off"
                autocapitalize="off"
                aria-label={"Type #{sure_word()}"}
              />
            </.field>
            <div class="flex flex-wrap gap-mid">
              <.button type="button" kind={:primary} id="remote-keep" phx-click="keep">
                Keep it on
              </.button>
              <.button type="submit" id="remote-off-sure" disabled={@through? and not sure?(@word)}>
                Turn off
              </.button>
            </div>
          </form>
        </.ruled>
      </div>
    </.shell>
    """
  end

  # What the purchase part shows, from what the store and the shop said:
  # the place this server has (the shop's answer, or the one kept from the
  # last), the person's subscriptions by what they do, and the next slot's
  # products when one is free.
  defp sub(assigns) do
    said = with {:ok, said} <- assigns.shop, do: said, else: (_ -> nil)
    held = subscriptions(assigns.shop)
    place = if said, do: said.place, else: assigns.kept

    taken =
      for %{state: state, product: id} <- held,
          state in [:here, :free, :elsewhere],
          do: Remote.slot(id)

    free = Enum.find(Remote.slots(), fn {slot, _ids} -> slot not in taken end)
    named = fn id -> assigns.products[id] || %{"id" => id, "name" => nil} end

    %{
      answered?: said != nil,
      error: with({:error, text} <- assigns.shop, do: text, else: (_ -> nil)),
      place: place,
      product: place && named.(place.product),
      mine?: Enum.any?(held, &(&1.state == :here)),
      others:
        for(
          %{state: state} = one <- held,
          state in [:elsewhere, :free],
          do: Map.put(one, :named, named.(one.product))
        ),
      notes:
        for(
          %{state: state} = one <- held,
          state in [:ended, :refused],
          do: Map.put(one, :named, named.(one.product))
        ),
      offer:
        if(free,
          do: for(id <- elem(free, 1), product = assigns.products[id], do: product),
          else: []
        ),
      full?: said != nil and free == nil
    }
  end

  attr :sub, :map, required: true
  attr :store, :any, required: true, doc: "nil until the app says; false where there is no store"
  attr :app?, :boolean, required: true
  attr :name, :string, required: true
  attr :buying, :string, default: nil
  attr :asking, :boolean, default: false
  attr :bought, :string, default: nil
  attr :moving, :string, default: nil
  attr :offer, :boolean, default: false, doc: "this server has no place: what to buy"
  attr :class, :any, default: nil

  # The purchase part: the place this server has, or what to buy for it in
  # the App Store's words, the subscriptions that pay for other servers,
  # and what the shop said. The sheet that buys is the system's; this leads
  # into it and picks up after it.
  defp subscription(assigns) do
    # Inside a problem's quiet words, a button keeps its own ink.
    assigns = assign(assigns, ink: "text-neutral-900 dark:text-neutral-100")

    ~H"""
    <div id="remote-buy" class={["space-y-major text-body", @class]}>
      <div
        :if={@buying || (@asking and !@sub.answered?) || @bought || @sub.error}
        class="space-y-near"
      >
        <p :if={@buying || (@asking and !@sub.answered?)} id="remote-checking" role="status">
          {cond do
            @buying in [nil, "move"] or @asking -> "Checking with Loopyard…"
            true -> "Waiting for the App Store…"
          end}
        </p>

        <p :if={@bought == "cancelled"} id="remote-bought" role="status">Nothing was bought.</p>
        <p :if={@bought == "pending"} id="remote-bought" role="status">
          The App Store is waiting on an approval. This page carries on by itself once it is given.
        </p>
        <p :if={@bought == "failed"} id="remote-bought" role="status">
          The App Store could not finish that. Nothing was charged. Try again in a moment.
        </p>
        <p :if={@bought == "none"} id="remote-bought" role="status">
          The App Store has no subscription to restore for this Apple Account.
        </p>

        <p :if={@sub.error} id="remote-shop-said">{@sub.error}</p>
      </div>

      <div :if={@sub.place} id="remote-place" class="space-y-near">
        <p class="font-semibold text-neutral-900 dark:text-neutral-100">
          {if future?(@sub.place.until),
            do: "#{@name} has a place on the relay, paid until #{date(@sub.place.until)}.",
            else: "#{@name} has a place on the relay, paid through the App Store."}
        </p>
        <p :if={@sub.product["name"]} id="remote-place-product" class={["text-meta", quiet_class()]}>
          {@sub.product["name"]}{if @sub.product["price"],
            do: ", #{@sub.product["price"]} #{per(@sub.product["period"])}"}
        </p>
        <p :if={@store == false} class={["text-meta", quiet_class()]}>
          Change or cancel it in the Loopyard app, on the Apple Account that pays for it.
        </p>
        <p
          :if={@store == true and @sub.answered? and !@sub.mine?}
          class={["text-meta", quiet_class()]}
        >
          Another Apple Account pays for it.
        </p>
        <.button
          :if={@store == true and @sub.mine?}
          id="remote-manage"
          class={@ink}
          phx-click="manage"
        >
          Manage subscription
        </.button>
      </div>

      <%!-- Nothing here yet: the next free slot, monthly first. --%>
      <div
        :if={@offer and @store == true and @sub.answered? and !@sub.place and @sub.offer != []}
        id="remote-offer"
        class="space-y-mid"
      >
        <div class="grid gap-near sm:grid-cols-2">
          <.button
            :for={{product, at} <- Enum.with_index(@sub.offer)}
            id={"remote-buy-" <> product["id"]}
            kind={if at == 0, do: :primary, else: :plain}
            class={if at == 0, do: "w-full py-near", else: "w-full py-near #{@ink}"}
            phx-click="buy"
            phx-value-id={product["id"]}
            disabled={@buying != nil}
          >
            <span class="flex w-full flex-col items-start whitespace-normal text-left">
              <span class="font-semibold">{product["name"]}</span>
              <span class="text-meta">{terms(product)}</span>
            </span>
          </.button>
        </div>
        <p class="text-meta">
          It renews at the same price until cancelled, which you do in your App Store account at least a day before it renews.
          <a href="https://loopyard.ai/terms" class="underline">Terms</a>
          and <a href="https://loopyard.ai/privacy" class="underline">privacy</a>.
        </p>
        <button
          type="button"
          id="remote-restore"
          phx-click="restore"
          disabled={@buying != nil}
          class="focus-ring inline-flex min-h-11 items-center text-meta underline md:min-h-9"
        >
          Restore a purchase
        </button>
      </div>

      <%!-- A slot is free, and the App Store sells nothing for it here. --%>
      <div
        :if={
          @offer and @store == true and @sub.answered? and !@sub.place and !@sub.full? and
            @sub.offer == []
        }
        id="remote-no-products"
        class="space-y-mid"
      >
        <p>
          The App Store has nothing to offer here yet. To ask for a place, send this key to support@loopyard.ai:
        </p>
        <.code copy id="remote-key" text={Loopyard.ServerKey.pin()} />
      </div>

      <p :if={@offer and !@sub.place and @sub.full?} id="remote-full">
        All five subscriptions this Apple Account can have are in use for other servers. More can be arranged: write to <.text_link href="mailto:support@loopyard.ai">support@loopyard.ai</.text_link>.
      </p>

      <div :if={@sub.others != []} id="remote-others" class="space-y-near">
        <p class={["text-meta", quiet_class()]}>{others(@sub.others)}</p>
        <ul :if={!@sub.place} class="space-y-near">
          <li :for={one <- @sub.others} id={"remote-other-" <> one.product}>
            <div
              :if={@moving != one.product}
              class="flex flex-wrap items-center justify-between gap-near"
            >
              <span class="min-w-0">
                <span class="block text-neutral-900 dark:text-neutral-100">{label(one.named)}</span>
                <span :if={one.until && future?(one.until)} class={["block text-meta", quiet_class()]}>
                  {if one.state == :free, do: "Not in use", else: "In use"}, paid until {date(
                    one.until
                  )}
                </span>
              </span>
              <.button
                id={"remote-move-" <> one.product}
                class={@ink}
                phx-click="move"
                phx-value-id={one.product}
                disabled={@buying != nil}
              >
                {if one.state == :free,
                  do: "Use it for this server",
                  else: "Use it for this server instead"}
              </.button>
            </div>
            <div
              :if={@moving == one.product}
              id="remote-move-confirm"
              class={["space-y-mid rounded-xl p-mid", inset_class()]}
            >
              <p class="font-semibold text-neutral-900 dark:text-neutral-100">
                Use {label(one.named)} for {@name}?
              </p>
              <p>The server it pays for now loses remote access at once.</p>
              <div class="flex flex-wrap gap-mid">
                <.button kind={:primary} id="remote-move-keep" phx-click="move-keep">
                  Keep it there
                </.button>
                <.button
                  id="remote-move-sure"
                  class={@ink}
                  phx-click="move-confirmed"
                  phx-value-id={one.product}
                >
                  Use it for {@name}
                </.button>
              </div>
            </div>
          </li>
        </ul>
      </div>

      <div :if={@sub.notes != []} id="remote-notes" class="space-y-minor">
        <p
          :for={one <- @sub.notes}
          id={"remote-note-" <> one.product}
          class={["text-meta", quiet_class()]}
        >
          <span class="text-neutral-900 dark:text-neutral-100">{label(one.named)}:</span>
          {one.reason ||
            if(one.state == :ended, do: "it has ended.", else: "it was not accepted.")}
        </p>
      </div>

      <%!-- No store here: a browser, or an app that cannot buy. --%>
      <div :if={@offer and @store == false and !@sub.place} id="remote-in-app" class="space-y-mid">
        <p :if={!@app?}>
          It is bought in the Loopyard app, on iPhone, iPad or Mac. Get it, then open this page there.
        </p>
        <p :if={@app?}>
          This copy of the app cannot buy from the App Store. It is bought in the Loopyard app from the App Store, on iPhone, iPad or Mac.
        </p>
        <div class="flex flex-wrap items-center gap-mid">
          <.app_store_badge id="remote-app-store" />
          <a :if={!@app?} href="/app/here" id="remote-launch" class={button_class(:plain)}>
            Launch the app
          </a>
        </div>
      </div>
    </div>
    """
  end

  defp label(%{"name" => name}) when is_binary(name), do: name

  defp label(%{"id" => id}),
    do:
      "Remote access " <> if(String.ends_with?(id, ".yearly"), do: "(yearly)", else: "(monthly)")

  defp others([_one]), do: "You have one subscription in use for another server."
  defp others(list), do: "You have #{length(list)} subscriptions in use for other servers."

  defp future?(ms), do: is_integer(ms) and ms > System.os_time(:millisecond)

  defp date(ms), do: ms |> DateTime.from_unix!(:millisecond) |> Calendar.strftime("%-d %b %Y")

  # The App Store's own words for what it costs this customer: the free
  # start first when it offers one.
  defp terms(product) do
    price = "#{product["price"]} #{per(product["period"])}" |> String.trim()

    case product["intro"] do
      %{"kind" => "free_trial", "period" => %{"unit" => unit, "count" => count}} ->
        "Free for #{if count == 1, do: "a " <> unit, else: "#{count} #{unit}s"}, then #{price}"

      _ ->
        price
    end
  end

  defp per(%{"unit" => unit, "count" => 1}), do: "a " <> unit
  defp per(%{"unit" => unit, "count" => count}), do: "every #{count} #{unit}s"
  defp per(_), do: ""

  attr :stage, :atom, required: true
  attr :name, :string, required: true
  attr :relay, :string, required: true
  attr :through?, :boolean, default: false
  attr :device, :any, default: nil

  # The picture: the device in hand, the relay, this Loopyard, and the way
  # between them now. Direct, an arc goes over the relay from the device to
  # Loopyard; through the relay, the line runs through it. The relay's own
  # line to Loopyard says whether it is there: lit on, grey off. It is the
  # page's status too, so it is said to a reader in words.
  defp way(assigns) do
    relay_said =
      case assigns.stage do
        :off -> "Relay off"
        :connecting -> "Relay connecting"
        :trouble -> "Relay not connected"
        :on -> if(assigns.through?, do: "End-to-end encrypted", else: "Relay on, standing by")
      end

    assigns =
      assign(assigns,
        what: if(assigns.device, do: Devices.what(assigns.device), else: "This device"),
        icon: if(assigns.device, do: Devices.icon(assigns.device), else: :laptop),
        said: if(assigns.through?, do: "Through the relay", else: "Direct"),
        relay_said: relay_said,
        lit: "bg-brand-moss dark:bg-brand-moss-bright",
        relay_line:
          case assigns.stage do
            :on -> "bg-brand-moss/50 dark:bg-brand-moss-bright/50"
            :connecting -> "bg-brand-iris dark:bg-brand-iris-bright"
            :trouble -> "bg-brand-amber dark:bg-brand-amber-bright"
            :off -> "bg-black/15 dark:bg-white/20"
          end
      )

    ~H"""
    <figure id="remote-way" class={["rounded-2xl px-mid pt-mid pb-major", inset_class()]}>
      <div
        class="relative flex items-start pt-major"
        role="img"
        aria-label={"#{@said}. #{@relay_said}."}
      >
        <span
          :if={!@through?}
          id="remote-way-direct"
          class="absolute inset-x-12 top-1 h-6 rounded-t-[2rem] border-2 border-b-0 border-brand-moss md:inset-x-16 dark:border-brand-moss-bright"
          aria-hidden="true"
        ></span>
        <div class="w-24 flex-none text-center md:w-32">
          <.line_icon name={@icon} class={["mx-auto h-10 w-10", tone_class(:good)]} weight="1.5" />
          <p class="truncate pt-near text-meta font-semibold">{@what}</p>
          <p class={["truncate text-meta", tone_class(:good)]}>This device</p>
        </div>
        <span class={[
          "mt-major h-0.5 min-w-4 flex-1 rounded-full",
          if(@through?, do: @lit, else: "bg-black/10 dark:bg-white/15")
        ]}></span>
        <.place label="The relay" sub={@relay} on={@through?}>
          <circle cx="20" cy="20" r="12" />
          <path d="M8 20h24M20 8c4 3.5 4 20.5 0 24M20 8c-4 3.5-4 20.5 0 24" />
        </.place>
        <span class={[
          "mt-major h-0.5 min-w-4 flex-1 rounded-full",
          cond do
            @through? -> @lit
            @stage in [:connecting, :trouble] -> @relay_line
            true -> "bg-black/10 dark:bg-white/15"
          end
        ]}></span>
        <.place label={@name} sub="runs Loopyard">
          <rect x="6" y="5" width="28" height="17" rx="3" />
          <path d="M20 22v4" />
          <rect x="4" y="26" width="32" height="10" rx="4" />
          <path d="M11 31h.5M15 31h.5M24 31h6" />
        </.place>
      </div>
      <figcaption id="remote-said" class="flex flex-col items-center gap-minor pt-major text-center">
        <span class={["flex items-center gap-minor text-lead font-semibold", tone_class(:good)]}>
          <.line_icon :if={@through?} name={:lock} class="h-5 w-5" weight="1.8" />
          {@said}
        </span>
        <span
          id="remote-relay-said"
          class={[
            "text-meta",
            @stage == :trouble && tone_class(:warn),
            @stage != :trouble && quiet_class()
          ]}
        >
          {@relay_said}
        </span>
      </figcaption>
    </figure>
    """
  end

  attr :label, :string, required: true
  attr :sub, :string, required: true
  attr :on, :boolean, default: true
  slot :inner_block, required: true

  defp place(assigns) do
    ~H"""
    <div class={["w-24 flex-none text-center md:w-32", !@on && "opacity-50"]}>
      <svg
        class={["mx-auto h-10 w-10", if(@on, do: tone_class(:live), else: quiet_class())]}
        viewBox="0 0 40 40"
        fill="none"
        stroke="currentColor"
        stroke-width="2.2"
        stroke-linecap="round"
        stroke-linejoin="round"
        aria-hidden="true"
      >
        {render_slot(@inner_block)}
      </svg>
      <p class="truncate pt-near text-meta font-semibold">{@label}</p>
      <p class={["truncate text-meta", quiet_class()]}>{@sub}</p>
    </div>
    """
  end
end
