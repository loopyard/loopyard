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
      title="The Loopyard app"
    >
      <div class="max-w-2xl px-mid pb-apart">
        <.app_icon class="size-14" />
        <h2 class="pt-major text-hero font-semibold">Loopyard on macOS, iOS and iPadOS</h2>
        <p class={["pt-near text-lead", soft_class()]}>
          Your agents in a window of their own, with a notification the moment one needs you. Reply by voice, photo or file, and keep two agents side by side on a Mac or an iPad. Free, and it talks only to {@name}.
        </p>

        <div :if={@opened} id="app-opened" class="pt-apart">
          <p class="text-lead font-semibold">Open in the app</p>
          <.note class="pt-near">
            {@opened} has {@name} open. You can close this tab; it also stays signed in.
          </.note>
          <.link navigate={~p"/devices/new"} class={[button_class(:plain), "mt-mid"]}>
            Add a phone or another device
          </.link>
        </div>

        <%!-- Three steps, in the order they are done; the third is where the
        app's six digits come up when it asks. --%>
        <div :if={!@opened} class="pt-apart">
          <Flow.steps id="app-steps">
            <Flow.step n={1} title="Get the app">
              <p>Free in the App Store, for Mac, iPhone and iPad.</p>
              <div class="pt-mid"><.app_store_badge id="app-get" /></div>
            </Flow.step>
            <Flow.step n={2} title="Launch it">
              <p :if={@app_at}>It opens {@name} in the app, on the page you were on.</p>
              <div :if={!@app_at} class="pt-mid">
                <Flow.unreachable id="app-unreachable" name={@name} app />
              </div>
              <div :if={@app_at} class="pt-mid">
                <a
                  id="app-open"
                  href={link(@app_at, @name, @mark, @at)}
                  class={button_class(:primary)}
                >
                  Launch the app
                </a>
              </div>
            </Flow.step>
            <Flow.step :if={@app_at} n={3} title="Allow it">
              <p>
                The first time, the app shows {@name}'s key. Check that it ends <span class="literal">…{Loopyard.ServerKey.tail()}</span>, then allow the six digits it shows, here.
              </p>
              <div :if={@asking != []} id="app-asking" class="pt-mid">
                <Asking.cards entries={@asking} wrong={@wrong} />
              </div>
            </Flow.step>
          </Flow.steps>
        </div>
      </div>
    </.shell>
    """
  end
end
