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
      me={assigns[:person]}
      flash={@flash}
      title="The Loopyard app"
      centered
    >
      <div class="max-w-4xl px-mid">
        <%!-- What it is and the way to it, beside a picture of it. --%>
        <div class="grid items-center gap-apart md:grid-cols-[1fr_auto]">
          <div class="min-w-0">
            <.app_icon class="size-20" />
            <h2 class="pt-major text-hero font-semibold">Loopyard on macOS, iOS and iPadOS</h2>
            <p class={["pt-near text-lead", soft_class()]}>
              Your agents in a window of their own on your Mac, and in your pocket everywhere else. Free, and it talks only to {@name}.
            </p>

            <div :if={!@opened && @asking == []} id="app-get-it" class="pt-major">
              <div class="flex flex-wrap items-center gap-mid">
                <a
                  :if={@app_at}
                  id="app-open"
                  href={link(@app_at, @name, @mark, @at)}
                  class={[button_class(:primary), "min-h-12 px-major md:min-h-12"]}
                >
                  Launch the app
                </a>
                <.app_store_badge id="app-get" />
              </div>
              <.note :if={@app_at} class="pt-mid">
                The first time, the app asks you to check {@name}'s key, which ends <span class="literal">…{Loopyard.ServerKey.tail()}</span>, then shows six digits that come up here to allow.
              </.note>
            </div>

            <div :if={@opened} id="app-opened" class="pt-major">
              <p class="text-lead font-semibold">Open in the app</p>
              <.note class="pt-near">
                {@opened} has {@name} open. You can close this tab; it also stays signed in.
              </.note>
              <.link navigate={~p"/devices/new"} class={[button_class(:plain), "mt-mid"]}>
                Add a phone or another device
              </.link>
            </div>

            <%!-- The app is there and new to this Loopyard: it asks, as any
            device does, and is allowed here. --%>
            <div :if={@app_at && !@opened && @asking != []} id="app-asking" class="pt-major">
              <p class="text-lead font-semibold">Now allow the app</p>
              <.note class="pt-near">
                It is showing six digits. Type them here to allow it: it signs in as {@person.name}.
              </.note>
              <Asking.cards entries={@asking} wrong={@wrong} />
            </div>
          </div>

          <picture class="hidden justify-self-center md:block">
            <source srcset="/shots/iphone-chat-dark.webp" media="(prefers-color-scheme: dark)" />
            <img
              src="/shots/iphone-chat.webp"
              alt="An agent's conversation in the Loopyard app on an iPhone"
              width="240"
              height="521"
              class="w-60 rounded-[2.25rem] shadow-2xl shadow-black/30 ring-1 ring-black/10 dark:ring-white/15"
            />
          </picture>
        </div>

        <%!-- What it does that a tab does not. --%>
        <div id="app-good-for" class="grid gap-major pt-apart sm:grid-cols-2">
          <div :for={{icon, title, line} <- good_for()} class="flex gap-mid">
            <span class={[
              "flex size-10 flex-none items-center justify-center rounded-xl",
              inset_class(),
              tone_class(:live)
            ]}>
              <.line_icon name={icon} class="size-5" />
            </span>
            <span class="min-w-0">
              <span class="block text-body font-semibold">{title}</span>
              <span class={["block text-body", soft_class()]}>{line}</span>
            </span>
          </div>
        </div>

        <div :if={!@app_at} class="pt-apart">
          <Flow.unreachable id="app-unreachable" name={@name} app />
        </div>
      </div>
    </.shell>
    """
  end

  defp good_for do
    [
      {:bell, "It taps you on the shoulder",
       "A notification the moment an agent needs an answer, so you can walk away."},
      {:mic, "Talk instead of type", "Dictate a reply and keep going while it listens."},
      {:camera, "Photos and files", "Send a screenshot, a photo or a file with your message."},
      {:window, "Side by side", "On a Mac or an iPad, agents open next to each other."}
    ]
  end
end
