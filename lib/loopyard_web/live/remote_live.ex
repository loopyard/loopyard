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

  On Loopyard's own relay it is a subscription. Turned on with none, the
  relay does not let this Loopyard in, and the page goes on to its own page
  that says what a subscription gets and buys one
  (`LoopyardWeb.RemoteSubscriptionLive`); nothing is sold here.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{People, Remote}
  alias LoopyardWeb.RemoteStore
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
     |> assign(app: LoopyardWeb.Shell.app?(socket))
     |> assign(servers?: LoopyardWeb.Shell.servers?(socket))
     # The store's half (the `Subscribe` hook): whether there is one, what
     # it sells, the customer's receipts, and what the shop said of them.
     |> RemoteStore.init()
     # Turned on just now: once the relay says it has no place, the page
     # goes on to the subscription.
     |> assign(turning: false)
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
  def handle_info({:shop, said}, socket),
    do: {:noreply, socket |> RemoteStore.heard(said) |> load()}

  def handle_info(_changed, socket) do
    socket = load(socket)

    cond do
      not socket.assigns.turning ->
        {:noreply, socket}

      unpaid?(socket.assigns) ->
        {:noreply,
         socket |> assign(turning: false) |> push_navigate(to: ~p"/remote/subscription")}

      stage(socket.assigns.config, socket.assigns.status) == :on ->
        {:noreply, assign(socket, turning: false)}

      true ->
        {:noreply, socket}
    end
  end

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
      :ok -> {:noreply, socket |> assign(form: form, error: nil, turning: !own?) |> load()}
      {:error, text} -> {:noreply, assign(socket, form: form, error: text)}
    end
  end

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

  # The store's events (the `Subscribe` hook).
  def handle_event(event, params, socket) do
    case RemoteStore.event(event, params, socket) do
      :pass -> {:noreply, socket}
      done -> done
    end
  end

  # On Loopyard's relay, which has no place for this Loopyard: not on yet,
  # for want of a subscription. One paid for that the relay has not heard
  # of yet is only waiting.
  defp unpaid?(assigns), do: refused?(assigns) and not paid?(assigns)

  defp refused?(assigns) do
    stage(assigns.config, assigns.status) == :trouble and
      match?({:subscribe, _, _}, why(assigns.status.error, Remote.gateway?(assigns.config)))
  end

  defp paid?(assigns), do: RemoteStore.yours?(assigns[:person])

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
        {:subscribe, "Remote access is not on yet",
         case Regex.run(~r/; its place here ended on (\d{4}-\d{2}-\d{2})/, text) do
           [_, day] ->
             "Its subscription ended on #{day}."

           _ ->
             "Each person who uses it away from its network subscribes for themselves, in the Loopyard app."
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
        gateway?: Remote.gateway?(assigns.config),
        refused?: refused?(assigns),
        unpaid?: unpaid?(assigns),
        paid?: paid?(assigns),
        yours: RemoteStore.yours(assigns[:person]),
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
        Reach {@name} from your phone, tablet or Mac when you are away from its network, in the
        <span :if={@app}>Loopyard app</span><.text_link
          :if={!@app}
          href="/app?at=/remote"
          id="remote-get-app"
        >Loopyard app</.text_link>.
      </:sub>

      <div class="max-w-2xl space-y-major px-mid">
        <.way
          stage={if @unpaid?, do: :off, else: @stage}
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
              Nothing is opened on your router, and what you do stays sealed between your device and {@name}. Each person who uses it away from its network subscribes for themselves, in the Loopyard app.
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

        <%!-- The store, where there is one (the app): asked what it sells,
        and for the customer's subscriptions, whenever an owner has this page
        open on Loopyard's own relay. Draws nothing. --%>
        <RemoteStore.hook :if={@gateway?} />

        <%!-- On, and Loopyard's relay has no place for it: not on yet. The
        one way on is the page that says what a subscription gets. --%>
        <div :if={@owner? and @unpaid?} id="remote-unpaid" class="space-y-mid">
          <% {_kind, title, line} = why(@status.error, true) %>
          <div>
            <p class="text-body font-semibold">{title}</p>
            <p class={["text-body", quiet_class()]}>{line}</p>
          </div>
          <div class="flex flex-wrap gap-near">
            <.link navigate={~p"/remote/subscription"} id="remote-on" class={button_class(:primary)}>
              Turn on remote access
            </.link>
            <.button id="remote-leave-off" phx-click="off">Leave it off</.button>
          </div>
        </div>

        <%!-- Turned on, not there yet: how it stands, and what to do if anything. --%>
        <p
          :if={@owner? and (@stage == :connecting or (@refused? and @paid?))}
          id="remote-status"
          role="status"
          class="text-body"
        >
          Connecting to {host(@config)}…
        </p>

        <Flow.problem
          :if={@owner? and @stage == :trouble and !@refused?}
          id="remote-status"
          title={elem(why(@status.error, @gateway?), 1)}
        >
          <% {kind, _title, line} = why(@status.error, @gateway?) %>
          <p id="remote-error">{line}</p>
          <.code :if={kind == :waiting} copy id="remote-key" text={Loopyard.ServerKey.pin()} />
          <p :if={kind in [:away, :waiting]}>
            Nothing to do here: it keeps trying, and connects by itself.
          </p>
          <p :if={kind == :name}>Turn it off below, then turn it on again with another.</p>
        </Flow.problem>

        <%!-- On: the address the app reaches it at, away from home. --%>
        <p :if={@stage == :on and @status.origin} id="remote-address" class="text-body">
          On. Away from {@name}'s network, the Loopyard app reaches it at
          <span class="literal block break-all pt-minor">{URI.parse(@status.origin).host}</span>
        </p>

        <%!-- In the app, which way this device takes: by itself, only ever
        direct, or always the relay. An app that does not say it knows of
        the choice is not offered it. --%>
        <section :if={@stage == :on and @app and @route != nil} id="remote-route">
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

        <%!-- The app's own screens: its servers, and this connection. --%>
        <LoopyardWeb.Flow.this_app
          :if={@app}
          id="remote-this-app"
          servers={@servers?}
          class="pt-apart"
        />

        <%!-- Each person's own: given to everyone here, paid until when
        with the system's page to change it, or the way to subscribe. --%>
        <.ruled
          :if={@gateway? and @stage != :off and !@unpaid?}
          id="remote-paid"
          title="Your remote access"
        >
          <p class={["pt-minor text-meta", quiet_class()]}>
            {case @yours do
              {:everyone, _} ->
                "Given to everyone who uses #{@name}: nothing to pay."

              {:paid, %{until: until}} ->
                if(RemoteStore.future?(until),
                  do: "Paid until #{RemoteStore.date(until)}.",
                  else: "Your subscription ended on #{RemoteStore.date(until)}."
                ) <>
                  if(@store == false, do: " Change or cancel it in the Loopyard app.", else: "")

              nil ->
                "Away from #{@name}'s network, each person subscribes for themselves, in the Loopyard app."
            end}
          </p>
          <.button
            :if={match?({:paid, _}, @yours) and @store == true}
            id="remote-manage"
            class="mt-mid"
            phx-click="manage"
          >
            Manage subscription
          </.button>
          <.link
            :if={@yours == nil or (match?({:paid, _}, @yours) and !RemoteStore.yours?(@person))}
            navigate={~p"/remote/subscription"}
            id="remote-subscribe"
            class={[button_class(:plain), "mt-mid"]}
          >
            Subscribe
          </.link>
        </.ruled>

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

        <%!-- Off again: its own place, said plainly, away from what to do next. --%>
        <.ruled
          :if={@owner? and @stage != :off and !@unpaid?}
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

  attr :stage, :atom, required: true
  attr :name, :string, required: true
  attr :relay, :string, required: true
  attr :through?, :boolean, default: false
  attr :device, :any, default: nil

  attr :promise, :boolean,
    default: false,
    doc: "what remote access does, not how it stands now: the way from anywhere, sealed"

  @doc """
  The picture: the device in hand, the relay, this Loopyard, and the way
  between them now. Direct, an arc goes over the relay from the device to
  Loopyard; through the relay, the line runs through it. The relay's own
  line to Loopyard says whether it is there: lit on, grey off. It is the
  page's status too, so it is said to a reader in words. As a `promise`
  (the subscription's page) it draws the way from anywhere, as it will be.
  """
  def way(assigns) do
    assigns = if assigns.promise, do: assign(assigns, stage: :on, through?: true), else: assigns

    relay_said =
      case assigns.stage do
        _ when assigns.promise -> "Sealed between your device and #{assigns.name}"
        :off -> "Relay off"
        :connecting -> "Relay connecting"
        :trouble -> "Relay not connected"
        :on -> if(assigns.through?, do: "End-to-end encrypted", else: "Relay on, standing by")
      end

    assigns =
      assign(assigns,
        what: if(assigns.device, do: Devices.what(assigns.device), else: "This device"),
        icon: if(assigns.device, do: Devices.icon(assigns.device), else: :laptop),
        said:
          cond do
            assigns.promise -> "From anywhere"
            assigns.through? -> "Through the relay"
            true -> "Direct"
          end,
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
        <.place
          label={if @promise, do: "Loopyard", else: "The relay"}
          sub={if @promise, do: "carries it", else: @relay}
          on={@through?}
        >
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
