defmodule LoopyardWeb.AppLive do
  @moduledoc """
  This browser's Loopyard, opened in the Loopyard app instead, signed in as
  the person here, on the page they were looking at (`at`).

  A browser cannot say whether the app is on the device, so the page tries:
  it launches the app as it opens (`Launch`, app.js) and goes by what
  really happens. The window losing the keys means something took over
  (the app, or the browser asking leave to open it); the app arriving at
  its link is heard from the server. When neither has happened in a few
  seconds, the app is taken not to be there, and the page says how to get
  it, with the button to launch it by hand.

  The button is a connect link (`Loopyard.Connect`) that carries a one-time
  sign-in for this person, as the Remote access page's "Switch this app"
  does. It is made for the person who is signed in here and pressed by
  them on this device: nothing is shown for another device to pick up, so
  nothing has to be allowed (Add a device is the page for that).
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Connect, Links}
  alias LoopyardWeb.JoinController

  @ttl 10 * 60_000
  # How long the app is given to take over before it is taken to be missing.
  @wait 3_000

  @impl true
  def mount(params, _session, socket) do
    at = local(params["at"])

    if LoopyardWeb.Shell.app?(socket) do
      # Already in the app: there is nothing to open.
      {:ok, push_navigate(socket, to: at || ~p"/")}
    else
      {:ok,
       socket
       |> assign(page_title: "Launch the app", name: Flow.name(), at: at)
       |> assign(code: nil, expired: false, opened: nil, arrived: false)
       |> assign(stage: :launching, away: false)
       |> assign(app_at: reach())
       |> fresh()}
    end
  end

  # Where the app reaches this server: through the relay when remote access
  # is on (it works from any network), else this machine's own network.
  defp reach do
    case Connect.addresses() do
      [{origin, _kind} | _] -> origin
      [] -> nil
    end
  end

  defp fresh(%{assigns: %{app_at: at}} = socket) when is_binary(at) do
    if connected?(socket) do
      code = Links.mint("device", %{person_id: socket.assigns.person.id}, @ttl)
      Loopyard.subscribe(JoinController.topic(code))
      Process.send_after(self(), {:ran_out, code}, @ttl)
      Process.send_after(self(), {:not_yet, code}, @wait)
      assign(socket, code: code, expired: false, stage: :launching, arrived: false)
    else
      socket
    end
  end

  defp fresh(socket), do: socket

  defp local("/" <> _ = path) do
    if String.starts_with?(path, "//") or String.contains?(path, ["\\", "\n", "\r"]) or
         String.starts_with?(path, "/app"),
       do: nil,
       else: path
  end

  defp local(_), do: nil

  @impl true
  def handle_event("again", _params, socket), do: {:noreply, fresh(socket)}

  # The window lost the keys: something took over. Nothing is concluded
  # while it is away.
  def handle_event("away", _params, socket), do: {:noreply, assign(socket, away: true)}

  # Back, and the app has not been heard from: a little longer for it to
  # arrive, then it is taken to be missing (or the browser was not let).
  def handle_event("back", _params, socket) do
    if socket.assigns.code, do: Process.send_after(self(), {:not_yet, socket.assigns.code}, @wait)
    {:noreply, assign(socket, away: false)}
  end

  @impl true
  def handle_info({:link, :signed_in, device}, socket),
    do: {:noreply, assign(socket, opened: device, code: nil)}

  # The app has the link's page open: it is there, and has only to sign in.
  def handle_info({:link, :opened, _device}, socket),
    do: {:noreply, assign(socket, arrived: true, stage: :launching)}

  def handle_info(
        {:not_yet, code},
        %{assigns: %{code: code, stage: :launching, away: false, arrived: false}} = socket
      ),
      do: {:noreply, assign(socket, stage: :steps)}

  def handle_info({:ran_out, code}, %{assigns: %{code: code}} = socket),
    do: {:noreply, assign(socket, code: nil, expired: true)}

  def handle_info(_other, socket), do: {:noreply, socket}

  defp link(at, name, code, to) do
    page = "/join/" <> code <> if(to, do: "?" <> URI.encode_query(to: to), else: "")
    Connect.link(at, name, page)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      active={:settings}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
      title="Launch the app"
      centered
    >
      <:sub>
        {@name} in a window of its own, with notifications, signed in as {@person.name}.
      </:sub>

      <div class="max-w-2xl px-3">
        <Flow.problem :if={!@app_at} id="app-unreachable" title="The app cannot reach this Loopyard yet">
          It is listening on this computer only, and the app needs a secure address.
          Turn on remote access and come back here.
          <.link navigate={~p"/remote"} class={[button_class(:primary), "mt-4"]}>
            Remote access
          </.link>
        </Flow.problem>

        <div :if={@opened} id="app-opened">
          <p class="text-lead font-semibold">Open in the app</p>
          <.note class="pt-2">
            {@opened} is signed in as {@person.name}. You can close this tab; it also stays signed in.
          </.note>
          <.link navigate={~p"/people/devices/new"} class={[button_class(:plain), "mt-4"]}>
            Add a phone or another device
          </.link>
        </div>

        <%!-- Tried as the page opens; what is said next is what happened. --%>
        <div
          :if={@app_at && !@opened && @stage == :launching}
          id="app-launching"
          phx-hook="Launch"
          data-link={@code && !@arrived && link(@app_at, @name, @code, @at)}
        >
          <p class="text-lead font-semibold">
            {if @arrived, do: "The app is open", else: "Launching the app"}
          </p>
          <.note :if={!@arrived} class="pt-2">
            If your browser asks whether this page may open Loopyard, allow it.
          </.note>
          <.note :if={@arrived} class="pt-2">
            Press Sign in there to finish.
          </.note>
        </div>

        <p :if={@app_at && !@opened && @stage == :steps} id="app-missing" class="pb-6 text-lead font-semibold">
          The app did not open
        </p>
        <Flow.steps :if={@app_at && !@opened && @stage == :steps} id="app-steps">
          <Flow.step n={1} title="Get the Loopyard app">
            <a
              id="app-get"
              href="https://loopyard.ai/apps"
              target="_blank"
              rel="noopener"
              class={[button_class(:plain), "mt-2"]}
            >
              Get the app
            </a>
            <p class="pt-3">For Mac, iPhone and iPad. Already have it? Go on to step 2.</p>
          </Flow.step>
          <Flow.step n={2} title={"Launch it with #{@name}"}>
            <a
              :if={@code}
              id="app-open"
              href={link(@app_at, @name, @code, @at)}
              class={[button_class(:primary), "mt-2"]}
            >
              Launch the app
            </a>
            <button
              :if={!@code && @expired}
              id="app-again"
              type="button"
              phx-click="again"
              class={[button_class(:primary), "mt-2"]}
            >
              Make a new link
            </button>
            <p :if={@expired} class="pt-3">The link ran out after ten minutes.</p>
            <p :if={!@expired} class="pt-3">
              The first time, the app asks you to check {@name}'s key. It ends
              <span class="literal">…{LoopyardWeb.JoinHTML.key_tail()}</span>.
            </p>
          </Flow.step>
        </Flow.steps>
      </div>
    </.shell>
    """
  end
end
