defmodule LoopyardWeb.DeviceLive do
  @moduledoc """
  One device: what it is and whose, how it reaches this Loopyard, when it
  was added and last here; and renaming it or signing it out. Its own
  person sees it, and so does an owner. The device in hand also leads on
  to its person's other devices and to adding one.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.People
  alias LoopyardWeb.UI.Devices

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: People.subscribe()

    {:ok,
     assign(socket,
       owner?: People.owner?(socket.assigns.person),
       through?: LoopyardWeb.Remote.relayed?(socket),
       # The app's own screens, for the device in hand (`Shell.screens/1`).
       screens: LoopyardWeb.Shell.screens(socket),
       shown: nil,
       renaming?: false
     )}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket), do: {:noreply, load(socket, id)}

  defp load(socket, id) do
    device = People.device(id)

    if device && (device.person_id == socket.assigns.person.id or socket.assigns.owner?) do
      here? = socket.assigns.device && socket.assigns.device.id == device.id
      owner = People.get(device.person_id)

      # The device in hand leads on to the person's others, the most
      # lately used first.
      others =
        if here?,
          do:
            device.person_id
            |> People.devices()
            |> Enum.reject(&(&1.id == device.id))
            |> Enum.sort_by(&(-(&1.last_seen_at || 0))),
          else: []

      assign(socket,
        shown: device,
        here?: here?,
        whose: owner,
        others: others,
        page_title: device.name
      )
    else
      socket
      |> put_flash(:error, "That device is signed out.")
      |> push_navigate(to: ~p"/devices")
    end
  end

  @impl true
  def handle_info({:people, :changed}, socket),
    do: {:noreply, load(socket, socket.assigns.shown.id)}

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event("rename", _params, socket), do: {:noreply, assign(socket, renaming?: true)}
  def handle_event("keep", _params, socket), do: {:noreply, assign(socket, renaming?: false)}

  def handle_event("save", %{"name" => name}, socket) do
    case People.rename_device(socket.assigns.shown.id, name) do
      {:ok, _} -> {:noreply, socket |> assign(renaming?: false) |> load(socket.assigns.shown.id)}
      :error -> {:noreply, put_flash(socket, :error, "Give it a name.")}
    end
  end

  def handle_event("sign_out", _params, socket) do
    if not socket.assigns.here?, do: People.remove_device(socket.assigns.shown.id)
    {:noreply, push_navigate(socket, to: ~p"/devices")}
  end

  # How this device reaches Loopyard: the one in hand by how this page
  # came; any other by how it last did.
  defp route(%{here?: true, through?: true}), do: {:relay, "Through the relay"}
  defp route(%{here?: true, shown: shown}), do: Devices.route(shown) || {:direct, "Direct"}
  defp route(%{shown: shown}), do: Devices.route(shown)

  @impl true
  def render(assigns) do
    assigns = assign(assigns, route: assigns.shown && route(assigns))

    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:devices}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title={@shown && Devices.what(@shown)}
      back={~p"/devices"}
      back_label="Devices"
      narrow
    >
      <div :if={@shown}>
        <div id="device-face" class="flex items-center gap-mid px-mid pb-near">
          <span class={[
            "flex h-20 w-20 flex-none items-center justify-center rounded-2xl",
            inset_class()
          ]}>
            <.line_icon name={Devices.icon(@shown)} class="h-12 w-12" weight="1.2" />
          </span>
          <div class="min-w-0">
            <p class="truncate text-lead font-semibold">{@shown.name}</p>
            <p :if={@here?} class={["text-meta", tone_class(:good)]}>This device</p>
            <p :if={@whose && @whose.name} class={["text-meta", quiet_class()]}>
              <.name_link navigate={~p"/people/#{@whose.id}"}>{@whose.name}</.name_link>'s
            </p>
          </div>
        </div>

        <form
          :if={@renaming?}
          id="device-rename"
          phx-submit="save"
          class="flex flex-wrap gap-mid px-mid pt-major"
        >
          <.input
            name="name"
            value={@shown.name}
            maxlength="40"
            autofocus
            aria-label="Name"
            class="min-w-0 flex-1"
          />
          <.button type="submit" kind={:primary}>Save</.button>
          <.button type="button" kind={:plain} phx-click="keep">Cancel</.button>
        </form>

        <.section id="device-connection" label="Connection">
          <.rows>
            <%!-- The device in hand, in the app: how it is connected now is
            the way to the app's own connection screen, where each address
            is checked and the way is chosen. --%>
            <.row
              id="device-connection-now"
              href={@here? && @screens && @screens.connection && "loopyard://route?show=connection"}
              chevron={!!(@here? && @screens && @screens.connection)}
            >
              <span class="flex items-center gap-near">
                <.line_icon :if={@route && elem(@route, 0) == :relay} name={:lock} class="h-4 w-4" />
                {if @here?, do: "Now", else: "Last"}
              </span>
              <:trail>{(@route && elem(@route, 1)) || "Not yet"}</:trail>
            </.row>
            <.row :if={@shown.last_ip && @shown.last_ip != "relay"}>
              Address
              <:trail><span class="literal text-meta">{@shown.last_ip}</span></:trail>
            </.row>
            <.row :if={Devices.uses(@shown)}>
              Signed in with
              <:trail>{Devices.uses(@shown)}</:trail>
            </.row>
            <.row
              :if={@here? && @screens && @screens.servers}
              id="device-servers"
              href="loopyard://route?show=servers"
              chevron
            >
              Other servers
            </.row>
          </.rows>
        </.section>

        <.section :if={@here?} id="device-others" label="Your devices">
          <.rows>
            <.row
              :for={other <- Enum.take(@others, 5)}
              id={"device-other-" <> other.id}
              navigate={~p"/devices/#{other.id}"}
              chevron
            >
              <:icon>
                <.line_icon name={Devices.icon(other)} class="h-6 w-6 flex-none" weight="1.5" />
              </:icon>
              {other.name}
              <:trail>
                <span class={["text-meta", quiet_class()]}>{Devices.seen(other.last_seen_at)}</span>
              </:trail>
            </.row>
            <.row :if={@others != []} id="device-others-all" navigate={~p"/devices"} chevron>
              <%!-- On the devices' edge, under their names, not their signs. --%>
              <:icon><span class="h-6 w-6 flex-none" aria-hidden="true"></span></:icon>
              All devices
            </.row>
            <.row
              id="device-others-add"
              navigate={~p"/devices/new"}
              data-shell="push"
              tone={:link}
            >
              <:icon><.line_icon name={:plus} class="h-6 w-6 flex-none" /></:icon>
              Add a device
            </.row>
          </.rows>
        </.section>

        <.section id="device-when" label="Activity">
          <.rows>
            <.row>
              Added
              <:trail>{Devices.day(@shown.created_at)}</:trail>
            </.row>
            <.row>
              Last active
              <:trail>{if @here?, do: "Now", else: Devices.seen(@shown.last_seen_at)}</:trail>
            </.row>
          </.rows>
        </.section>

        <div class="flex flex-wrap gap-mid px-mid pt-major">
          <.button :if={not @renaming?} id="device-rename-start" kind={:plain} phx-click="rename">
            Rename
          </.button>
          <form :if={@here?} id="signout" method="post" action={~p"/signout"}>
            <input type="hidden" name="_csrf_token" value={Plug.CSRFProtection.get_csrf_token()} />
            <.button type="submit" kind={:danger}>Sign out</.button>
          </form>
          <.button
            :if={not @here?}
            id="device-sign-out"
            kind={:danger}
            phx-click="sign_out"
            data-confirm={"Sign out #{@shown.name}? Whatever it has open closes."}
          >
            Sign out
          </.button>
        </div>
      </div>
    </.shell>
    """
  end
end
