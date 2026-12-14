defmodule LoopyardWeb.AppLive do
  @moduledoc """
  The Loopyard app, offered from a browser: what it is, where to get it,
  and a button that opens this Loopyard in it, on the page the person was
  looking at (`at`).

  Nothing happens by itself. A browser cannot say whether the app is on
  the device, so the page does not guess: it shows the App Store and the
  button, and changes only on what is heard from the server. The app
  arriving says it opened; an app new to this Loopyard shows six digits,
  and they come up here beside Allow, as on Add a device.

  The link the button opens says where this Loopyard is, which key proves
  it, and which page to start at. It signs nobody in: whatever answers a
  `loopyard://` link on a device is not known to be the app.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Connect, Pairing}
  alias LoopyardWeb.{Asking, Local}

  @doc "Where the app's arriving at `mark` is said."
  def topic(mark), do: "app:" <> mark

  @impl true
  def mount(params, _session, socket) do
    at = Local.path(params["at"])
    at = if at && String.starts_with?(at, "/app"), do: nil, else: at

    if LoopyardWeb.Shell.app?(socket) do
      # Already in the app: there is nothing to open.
      {:ok, push_navigate(socket, to: at || ~p"/")}
    else
      # Names this page to the app's arriving. Not a secret, and lets
      # nobody in: it only says which open page to tell.
      mark = 12 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)

      socket =
        assign(socket,
          page_title: "The Loopyard app",
          name: Flow.name(),
          at: at,
          mark: mark,
          app_at: nil,
          opened: nil,
          asking: [],
          wrong: nil
        )

      if connected?(socket) do
        Loopyard.subscribe(topic(mark))
        Loopyard.subscribe(Asking.topic())
      end

      {:ok, socket}
    end
  end

  # Where the app reaches this server: through the relay when remote access
  # is on, else the address this page was opened at or this computer's own
  # network (`Connect.reach/2`).
  @impl true
  def handle_params(_params, uri, socket) do
    %URI{scheme: scheme, host: host, port: port} = URI.parse(uri)
    found = Connect.reach("#{scheme}://#{host}:#{port}", Loopyard.Remote.relayed?(host))
    {:noreply, assign(socket, app_at: found.app)}
  end

  @impl true
  def handle_event("allow", params, socket) do
    entry = Asking.pick(socket.assigns.asking, params, :allow)
    digits = entry && entry.digits

    case entry && Pairing.allow(digits, socket.assigns.person) do
      nil ->
        {:noreply, assign(socket, wrong: Asking.wrong())}

      :ok ->
        # Any other device asking is somebody else's to answer, on their
        # own page: it is left waiting, and only this one leaves the list.
        {:noreply,
         assign(socket, asking: Enum.reject(socket.assigns.asking, &(&1.digits == digits)))}

      :error ->
        {:noreply,
         socket
         |> assign(asking: Enum.reject(socket.assigns.asking, &(&1.digits == digits)))
         |> put_flash(:error, "That device is no longer waiting. Have it ask again.")}
    end
  end

  def handle_event("deny", params, socket) do
    case Asking.pick(socket.assigns.asking, params, :deny) do
      nil ->
        {:noreply, socket}

      %{digits: digits} ->
        Pairing.refuse(digits)

        {:noreply,
         assign(socket, asking: Enum.reject(socket.assigns.asking, &(&1.digits == digits)))}
    end
  end

  # The app is at this Loopyard, signed in, on its way to the page.
  @impl true
  def handle_info({:app, :arrived, device}, socket),
    do: {:noreply, assign(socket, opened: device, asking: [])}

  # The app is there and not signed in: it shows a code and waits.
  def handle_info({:asking, digits, info, pid}, socket) do
    if pid, do: Process.monitor(pid)

    {:noreply,
     assign(socket, asking: Asking.add(socket.assigns.asking, Asking.entry(info, digits, pid)))}
  end

  def handle_info({:asking_ready, digits, mark}, socket),
    do: {:noreply, assign(socket, asking: Asking.ready(socket.assigns.asking, digits, mark))}

  # A card went: the ones below it moved up, and wait again.
  def handle_info({:DOWN, _ref, :process, pid, _reason}, socket),
    do: {:noreply, assign(socket, asking: Asking.gone(socket.assigns.asking, pid))}

  def handle_info(_other, socket), do: {:noreply, socket}

  # The page the app starts at: it says the app arrived, then goes on to
  # where the person was.
  defp link(at, name, mark, to) do
    page = "/app/arrived/" <> mark <> if(to, do: "?" <> URI.encode_query(to: to), else: "")
    Connect.link(at, name, page)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:settings}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
    >
      <div class="mx-auto max-w-4xl px-mid pb-apart pt-apart">
        <%!-- What it is, large and centred: the page is an offer. --%>
        <div class="mx-auto max-w-2xl pt-major text-center">
          <%!-- The app among the screens it runs on: a Mac, an iPad and an
          iPhone drawn in line, the icon large between them. --%>
          <div class="flex items-end justify-center gap-major" aria-hidden="true">
            <.line_icon name={:laptop} class={["size-12", faint_class()]} weight="1.2" />
            <.app_icon class="size-24 shadow-xl shadow-brand-iris/30" />
            <span class="flex items-end gap-near">
              <.line_icon name={:tablet} class={["size-10", faint_class()]} weight="1.2" />
              <.line_icon name={:phone} class={["size-8", faint_class()]} weight="1.3" />
            </span>
          </div>
          <h2 class="pt-major text-display font-semibold tracking-tight">
            Loopyard, on every screen you own
          </h2>
          <p class={["pt-mid text-lead", soft_class()]}>
            On your Mac, iPhone and iPad. It tells you the moment an agent needs you, takes a reply by voice, photo or file, and puts agents side by side. Free, and it talks only to {@name}.
          </p>
        </div>

        <div :if={@opened} id="app-opened" class="mx-auto max-w-2xl pt-apart text-center">
          <p class="text-lead font-semibold">Open in the app</p>
          <.note class="pt-near">
            {@opened} has {@name} open. You can close this tab; it also stays signed in.
          </.note>
          <.link navigate={~p"/devices/new"} class={[button_class(:plain), "mt-mid"]}>
            Add a phone or another device
          </.link>
        </div>

        <%!-- Three steps side by side, each with its one action at its
        foot; under them, what the third needs when the app asks. --%>
        <ol :if={!@opened} id="app-steps" class="grid gap-mid pt-apart md:grid-cols-3">
          <.offer_step n={1} icon={:arrow_down} title="Get the app">
            Free in the App Store, for Mac, iPhone and iPad.
            <:action><.app_store_badge id="app-get" /></:action>
          </.offer_step>
          <.offer_step n={2} icon={:window} title="Launch it">
            {if @app_at,
              do: "It opens #{@name} in the app, on the page you were on.",
              else: "Once the app can reach #{@name}: see below."}
            <:action>
              <a
                :if={@app_at}
                id="app-open"
                href={link(@app_at, @name, @mark, @at)}
                class={button_class(:primary)}
              >
                Launch the app
              </a>
            </:action>
          </.offer_step>
          <.offer_step n={3} icon={:key} title="Allow it">
            The first time, check that {@name}'s key ends <span class="literal">…{Loopyard.ServerKey.tail()}</span>, then allow the six digits it shows, here.
          </.offer_step>
        </ol>

        <div :if={@app_at && !@opened && @asking != []} id="app-asking" class="pt-major">
          <Asking.cards entries={@asking} wrong={@wrong} />
        </div>

        <%!-- Why step 2 waits, said plainly under the steps. --%>
        <div :if={!@app_at} id="app-unreachable" class="mx-auto max-w-2xl pt-apart">
          <p class="text-lead font-semibold">The app cannot reach {@name} yet</p>
          <p class={["pt-near text-body", soft_class()]}>
            Loopyard is listening only on this computer. Start it again so devices on your network can reach it:
          </p>
          <div class="pt-mid"><.code copy text="loopyard server start --lan" /></div>
          <p class={["pt-mid text-body", soft_class()]}>
            Or <.text_link navigate={~p"/remote"}>turn on remote access</.text_link>, and the app reaches {@name} from any network.
          </p>
        </div>
      </div>
    </.shell>
    """
  end

  attr :n, :integer, required: true
  attr :icon, :atom, required: true
  attr :title, :string, required: true
  slot :inner_block, required: true
  slot :action

  # One step of three, in order: its sign, what to do, a line, and its
  # button at the foot, so the three buttons stand level.
  defp offer_step(assigns) do
    ~H"""
    <li class="flex flex-col rounded-2xl border border-black/10 bg-white p-major shadow-sm shadow-black/5 dark:border-white/10 dark:bg-white/5">
      <span class="flex items-center justify-between">
        <span class={[
          "flex size-10 items-center justify-center rounded-xl bg-brand-iris/10 dark:bg-brand-iris-bright/15",
          tone_class(:live)
        ]}>
          <.line_icon name={@icon} class="size-5" />
        </span>
        <span class={["text-meta font-medium uppercase tracking-wide", quiet_class()]}>
          Step {@n}
        </span>
      </span>
      <span class="pt-mid text-lead font-semibold">{@title}</span>
      <span class={["pt-minor text-body", soft_class()]}>{render_slot(@inner_block)}</span>
      <span :if={@action != []} class="mt-auto pt-major">{render_slot(@action)}</span>
    </li>
    """
  end
end
