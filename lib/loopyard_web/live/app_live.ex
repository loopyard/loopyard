defmodule LoopyardWeb.AppLive do
  @moduledoc """
  This browser's Loopyard, opened in the Loopyard app instead, on the page
  the person was looking at (`at`).

  A browser cannot say whether the app is on the device, so the page tries:
  it launches the app as it opens (`Launch`, app.js) and goes by what
  really happens. The window losing the keys means something took over
  (the app, or the browser asking leave to open it); the app arriving is
  heard from the server. When neither has happened in a few seconds, the
  app is taken not to be there, and the page says how to get it, with the
  button to launch it by hand.

  The link it launches says where this Loopyard is, which key proves it,
  and which page to start at. It signs nobody in: whatever answers a
  `loopyard://` link on a device is not known to be the app. An app
  already signed in arrives where the person was. One that is not shows
  its six digits, and they come up here beside Allow, as on Add a device.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Connect, Pairing}
  alias LoopyardWeb.{Asking, Local}

  # How long the app is given to take over before it is taken to be missing.
  @wait 3_000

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
          page_title: "Launch the app",
          name: Flow.name(),
          at: at,
          mark: mark,
          app_at: nil,
          stage: :launching,
          away: false,
          opened: nil,
          asking: [],
          wrong: nil
        )

      if connected?(socket) do
        Loopyard.subscribe(topic(mark))
        Loopyard.subscribe(Asking.topic())
        Process.send_after(self(), :not_yet, @wait)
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

  # The window lost the keys: something took over. Nothing is concluded
  # while it is away.
  @impl true
  def handle_event("away", _params, socket), do: {:noreply, assign(socket, away: true)}

  # Back, and the app has not been heard from: a little longer for it to
  # arrive, then it is taken to be missing (or the browser was not let).
  def handle_event("back", _params, socket) do
    Process.send_after(self(), :not_yet, @wait)
    {:noreply, assign(socket, away: false)}
  end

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
    entry = Asking.entry(info, digits, pid)
    rest = Enum.reject(socket.assigns.asking, &(&1.digits == digits))
    {:noreply, assign(socket, asking: rest ++ [entry], stage: :launching)}
  end

  def handle_info({:asking_ready, digits}, socket),
    do: {:noreply, assign(socket, asking: Asking.ready(socket.assigns.asking, digits))}

  def handle_info({:DOWN, _ref, :process, pid, _reason}, socket),
    do: {:noreply, assign(socket, asking: Enum.reject(socket.assigns.asking, &(&1.pid == pid)))}

  def handle_info(
        :not_yet,
        %{assigns: %{stage: :launching, away: false, asking: [], opened: nil}} = socket
      ),
      do: {:noreply, assign(socket, stage: :steps)}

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
      title="Launch the app"
      centered
    >
      <:sub>
        {@name} in a window of its own, with notifications.
      </:sub>

      <div class="max-w-2xl px-mid">
        <Flow.problem
          :if={!@app_at}
          id="app-unreachable"
          title="The app cannot reach this Loopyard yet"
        >
          <p>
            It is listening on this computer only, and the app needs a secure address.
            Turn on remote access and come back here.
          </p>
          <.link navigate={~p"/remote"} class={button_class(:primary)}>Remote access</.link>
        </Flow.problem>

        <div :if={@opened} id="app-opened">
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
        <div :if={@app_at && !@opened && @asking != []} id="app-asking">
          <p class="text-lead font-semibold">Now allow the app</p>
          <.note class="pt-near">
            It is showing six digits. Type them here to allow it: it signs in as {@person.name}.
          </.note>
          <Asking.cards entries={@asking} wrong={@wrong} />
        </div>

        <%!-- Tried as the page opens; what is said next is what happened. --%>
        <div
          :if={@app_at && !@opened && @asking == [] && @stage == :launching}
          id="app-launching"
          phx-hook="Launch"
          data-link={link(@app_at, @name, @mark, @at)}
        >
          <p class="text-lead font-semibold">Launching the app</p>
          <.note class="pt-near">
            If your browser asks whether this page may open Loopyard, allow it.
          </.note>
        </div>

        <p
          :if={@app_at && !@opened && @asking == [] && @stage == :steps}
          id="app-missing"
          class="pb-major text-lead font-semibold"
        >
          The app did not open
        </p>
        <Flow.steps :if={@app_at && !@opened && @asking == [] && @stage == :steps} id="app-steps">
          <Flow.step n={1} title="Get the Loopyard app">
            <a
              id="app-get"
              href="https://loopyard.ai/apps"
              target="_blank"
              rel="noopener"
              class={[button_class(:plain), "mt-near"]}
            >
              Get the app
            </a>
            <p class="pt-mid">For Mac, iPhone and iPad. Already have it? Go on to step 2.</p>
          </Flow.step>
          <Flow.step n={2} title={"Launch it with #{@name}"}>
            <a
              id="app-open"
              href={link(@app_at, @name, @mark, @at)}
              class={[button_class(:primary), "mt-near"]}
            >
              Launch the app
            </a>
            <p class="pt-mid">
              The first time, the app asks you to check {@name}'s key. It ends <span class="literal">…{Loopyard.ServerKey.tail()}</span>. Then it shows six digits, which come up here to allow.
            </p>
          </Flow.step>
        </Flow.steps>
      </div>
    </.shell>
    """
  end
end
