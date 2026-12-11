defmodule LoopyardWeb.RemoteLive do
  @moduledoc """
  Remote access: reaching this Loopyard from any network in the Loopyard
  app, through a relay that carries the connection and cannot read it
  (`Loopyard.Remote`).

  It is a switch and how it stands, as it changes: off, connecting, on, or
  what the relay said when it would not have it and what to do then. Once
  it is on, a device is added the way any device is (`LoopyardWeb.AddDeviceLive`),
  whose link for the app goes through the relay. An app already signed in
  on this network switches to the relay's address with one tap. A browser
  cannot check this Loopyard's key, so the relay carries none.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{People, Remote}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Remote.subscribe()
    end

    {:ok,
     socket
     |> assign(page_title: "Remote access", error: nil, form: nil)
     |> assign(owner?: People.owner?(socket.assigns.person))
     |> assign(app?: LoopyardWeb.Shell.app?(socket))
     |> assign(switch: nil)
     |> load()}
  end

  # In the app, signed in on this network: the link that moves it to the
  # relay's address carries a one-time sign-in for this person, so the app
  # is not left asking another device to allow what is already signed in.
  # It is this page's alone, and made once the page is live. It is not
  # cancelled when the page closes: tapping it is what closes the page, as
  # the app leaves for the new address to redeem it. It runs out in ten
  # minutes, and links that ran out are cleared as new ones are made.
  defp switching(%{assigns: %{app?: true, switch: nil, status: %{up: true}}} = socket) do
    if connected?(socket) do
      code = Loopyard.Links.mint("device", %{person_id: socket.assigns.person.id}, 10 * 60_000)
      assign(socket, switch: code)
    else
      socket
    end
  end

  defp switching(socket), do: socket

  defp load(socket) do
    config = Remote.config()
    relay = Remote.gateway()

    form =
      socket.assigns.form ||
        %{"name" => "", "relay" => "", "key" => ""}

    assign(socket,
      config: config,
      status: Remote.status(),
      relay: relay,
      form: form
    )
    |> switching()
  end

  @impl true
  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  @impl true
  def handle_event("typed", params, socket),
    do: {:noreply, assign(socket, form: typed(params), error: nil)}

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

  def handle_event("off", _params, %{assigns: %{owner?: true}} = socket) do
    Remote.turn_off()
    {:noreply, load(socket)}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  defp typed(params), do: Map.take(params, ~w(name relay key))

  defp host(config) do
    {host, _port} = config[:relay]
    to_string(host)
  end

  # Why it is not connected, for a person: what happened, and what to do.
  # A name or a relay that was refused is the owner's to change, by turning
  # it off and on again; anything else is the network's, and is tried again
  # without them.
  defp why(text) do
    cond do
      text =~ "not let in" ->
        {:waiting, "Waiting for a place on the relay",
         "Loopyard's relay takes a limited number of Loopyards while remote access is being tested. To ask for a place, send this key to support@loopyard.ai:"}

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
        name: Flow.name(),
        own_relay?: String.trim(assigns.form["relay"] || "") != ""
      )

    ~H"""
    <.shell
      active={:settings}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
      title="Remote access"
      back={~p"/settings"}
      back_label="Settings"
      centered
    >
      <:sub>Use {@name} from any network, in the Loopyard app.</:sub>

      <div class="max-w-2xl space-y-8 px-3">
        <.way
          stage={@stage}
          name={@name}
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
          class="space-y-4"
        >
          <div id="remote-off" class="space-y-4">
            <.note>
              {@name} connects out to a relay and waits there. The Loopyard app reaches it through the relay, sealed with {@name}'s own key, so the relay cannot read anything. Nothing is opened on your router.
            </.note>
            <.alert :if={@error}>{@error}</.alert>
            <.button type="submit" kind={:primary} id="remote-on">Turn on remote access</.button>
          </div>

          <details id="remote-options" open={@own_relay?}>
            <summary class={["cursor-pointer py-2 text-meta", tone_class(:live)]}>
              Use another relay
            </summary>
            <div class="space-y-4 pt-2">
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

        <%!-- Turned on, not there yet: how it stands, and what to do if anything. --%>
        <p :if={@owner? and @stage == :connecting} id="remote-status" role="status" class="text-body">
          Connecting to {host(@config)}…
        </p>

        <Flow.problem
          :if={@owner? and @stage == :trouble}
          id="remote-status"
          title={elem(why(@status.error), 1)}
        >
          <% {kind, _title, line} = why(@status.error) %>
          <p id="remote-error">{line}</p>
          <.code :if={kind == :waiting} id="remote-key" text={Loopyard.ServerKey.pin()} />
          <p :if={kind in [:away, :waiting]}>
            Nothing to do here: it keeps trying, and connects by itself.
          </p>
          <p :if={kind == :name}>Turn it off below, then turn it on again with another.</p>
        </Flow.problem>

        <%!-- On: what is left is adding devices, which is one page's job. --%>
        <div :if={@stage == :on} id="remote-on-state">
          <div :if={@app?} id="remote-here">
            <h2 class="text-title font-semibold">Use it in this app</h2>
            <p class={["pt-1 text-body", quiet_class()]}>
              This app is reaching {@name} on its own network. Switch it to the relay, and it reaches {@name} on any network. The app asks you to confirm, then signs in again as {@person.name}.
            </p>
            <a
              id="remote-use-here"
              href={Loopyard.Connect.link(@status.origin, @name, @switch && "/join/" <> @switch)}
              class={[button_class(:primary), "mt-4"]}
            >
              Switch this app
            </a>
          </div>

          <div id="remote-next" class={@app? && "pt-8"}>
            <h2 class="text-title font-semibold">
              {if @app?, do: "Add another device", else: "Next: add a device"}
            </h2>
            <p class={["pt-1 text-body", quiet_class()]}>
              Any iPhone, iPad or Mac with the Loopyard app can now reach {@name} from anywhere. Adding one takes a minute.
            </p>
            <.link
              id="remote-add"
              navigate={~p"/people/devices/new"}
              class={[button_class(if(@app?, do: :plain, else: :primary)), "mt-4"]}
            >
              Add a device
            </.link>
            <p :if={!@app?} id="remote-already" class={["pt-4 text-meta", quiet_class()]}>
              Already use the app at home? Open this page in the app and choose Switch this app.
            </p>
          </div>
        </div>

        <%!-- The other way: a browser. Not offered yet. --%>
        <section
          :if={@stage == :on}
          id="remote-browsers"
          class="border-t border-black/10 pt-6 dark:border-white/10"
        >
          <p class="text-body font-semibold">In a web browser</p>
          <p class={["pt-1 text-meta", quiet_class()]}>
            Not yet. A browser cannot check it is really talking to {@name} the way the app does, so away from home it is the app for now. <a
              href="mailto:support@loopyard.ai?subject=Remote%20access%20in%20a%20browser"
              class="underline"
            >Tell us you want it</a>.
          </p>
        </section>

        <%!-- Off again: its own place, said plainly, away from what to do next. --%>
        <section
          :if={@owner? and @stage != :off}
          id="remote-turn-off"
          class="border-t border-black/10 pt-6 dark:border-white/10"
        >
          <p class="text-body font-semibold">Turn off remote access</p>
          <p class={["pt-1 text-meta", quiet_class()]}>
            Devices away from {@name}'s network stop reaching it. On its own network nothing changes.
          </p>
          <.button
            id="remote-off-button"
            class="mt-3"
            phx-click="off"
            data-confirm={"Turn remote access off? Devices away from #{@name}'s network stop reaching it."}
          >
            Turn off
          </.button>
        </section>
      </div>
    </.shell>
    """
  end

  attr :stage, :atom, required: true
  attr :name, :string, required: true
  attr :relay, :string, required: true

  # The picture: your devices, the relay, this Loopyard, and whether the line
  # between them is there. It is the page's status too, so it is said to a
  # reader in words.
  defp way(assigns) do
    assigns =
      assign(assigns,
        said:
          case assigns.stage do
            :off -> "Off. Your devices reach #{assigns.name} on its own network only."
            :connecting -> "Connecting to the relay."
            :trouble -> "Not connected to the relay."
            :on -> "On. Your devices reach #{assigns.name} from anywhere."
          end,
        line:
          case assigns.stage do
            :on -> "bg-brand-moss dark:bg-brand-moss-bright"
            :connecting -> "bg-brand-iris dark:bg-brand-iris-bright"
            :trouble -> "bg-brand-amber dark:bg-brand-amber-bright"
            :off -> "bg-black/15 dark:bg-white/20"
          end
      )

    ~H"""
    <figure id="remote-way" class={["rounded-xl px-4 py-6", inset_class()]}>
      <div class="flex items-start" role="img" aria-label={@said}>
        <.place label="Your devices" sub="anywhere">
          <rect x="13" y="6" width="14" height="28" rx="3" />
          <path d="M18 30h4" />
        </.place>
        <span class={["mt-5 h-0.5 min-w-4 flex-1 rounded-full", @line]}></span>
        <.place label="The relay" sub={@relay}>
          <circle cx="20" cy="20" r="12" />
          <path d="M8 20h24M20 8c4 3.5 4 20.5 0 24M20 8c-4 3.5-4 20.5 0 24" />
        </.place>
        <span class={["mt-5 h-0.5 min-w-4 flex-1 rounded-full", @line]}></span>
        <.place label={@name} sub="runs Loopyard">
          <rect x="6" y="5" width="28" height="17" rx="3" />
          <path d="M20 22v4" />
          <rect x="4" y="26" width="32" height="10" rx="4" />
          <path d="M11 31h.5M15 31h.5M24 31h6" />
        </.place>
      </div>
      <figcaption
        id="remote-said"
        class={[
          "pt-4 text-center text-meta font-semibold",
          @stage == :on && tone_class(:good),
          @stage == :trouble && tone_class(:warn),
          @stage in [:off, :connecting] && quiet_class()
        ]}
      >
        {@said}
      </figcaption>
    </figure>
    """
  end

  attr :label, :string, required: true
  attr :sub, :string, required: true
  slot :inner_block, required: true

  defp place(assigns) do
    ~H"""
    <div class="w-24 flex-none text-center md:w-32">
      <svg
        class={["mx-auto h-10 w-10", tone_class(:live)]}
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
      <p class="truncate pt-2 text-meta font-semibold">{@label}</p>
      <p class={["truncate text-meta", quiet_class()]}>{@sub}</p>
    </div>
    """
  end
end
