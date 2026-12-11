defmodule LoopyardWeb.PersonLive do
  @moduledoc """
  One person: who they are and the devices they are signed in on.

  Your own page (`/people/me`, which your initial in the corner opens) is
  where you add a device, change your name, and sign this browser out. An
  owner looking at someone else's page can sign out any device of theirs
  or remove them altogether; whatever those devices have open closes at
  once.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.People

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: People.subscribe()
    {:ok, assign(socket, owner?: People.owner?(socket.assigns.person), shown: nil)}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket), do: {:noreply, load(socket, id)}

  defp load(socket, id) do
    id = if id == "me", do: socket.assigns.person.id, else: id

    case People.get(id) do
      nil ->
        socket
        |> put_flash(:error, "That person is not here any more.")
        |> push_navigate(to: ~p"/people")

      shown ->
        assign(socket,
          shown: shown,
          devices: People.devices(shown.id),
          mine?: shown.id == socket.assigns.person.id,
          page_title: shown.name
        )
    end
  end

  @impl true
  def handle_info({:people, :changed}, socket),
    do: {:noreply, load(socket, socket.assigns.shown.id)}

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_event("remove_device", %{"id" => id}, socket) do
    device = People.device(id)

    if device && (device.person_id == socket.assigns.person.id or socket.assigns.owner?),
      do: People.remove_device(id)

    {:noreply, load(socket, socket.assigns.shown.id)}
  end

  def handle_event("remove_person", _params, socket) do
    %{shown: shown, person: me, owner?: owner?} = socket.assigns

    if owner? and shown.id != me.id do
      case People.remove(shown.id) do
        {:error, text} -> {:noreply, put_flash(socket, :error, text)}
        _ -> {:noreply, push_navigate(socket, to: ~p"/people")}
      end
    else
      {:noreply, socket}
    end
  end

  defp seen(nil), do: "never"

  defp seen(at) do
    case div(Loopyard.now() - at, 60_000) do
      minutes when minutes < 2 -> "Active just now"
      minutes when minutes < 60 -> "Active #{minutes} min ago"
      minutes when minutes < 60 * 48 -> "Active #{div(minutes, 60)} h ago"
      minutes -> "Active #{div(minutes, 60 * 24)} days ago"
    end
  end

  # How a device last reached this Loopyard: through the relay (remote
  # access), on this computer itself, or from an address on the network.
  @doc false
  def where(nil), do: ""
  def where("relay"), do: " · through remote access"
  def where(ip) when ip in ["127.0.0.1", "::1"], do: " · on this computer"

  def where(ip) do
    case Loopyard.Connect.kind(ip) do
      "Wi-Fi or LAN" -> " · on your network, " <> ip
      "Tailscale" -> " · over Tailscale, " <> ip
      _ -> " · from " <> ip
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      active={:people}
      socket={@socket}
      me={assigns[:me]}
      flash={@flash}
      title={@shown && @shown.name}
      back={~p"/people"}
      back_label="People"
      narrow
    >
      <:sub :if={@shown}>
        <p class={["text-body", quiet_class()]}>
          {[
            @shown.role == "owner" && "Owner",
            @mine? && "You"
          ]
          |> Enum.filter(& &1)
          |> Enum.join(" · ")}
        </p>
      </:sub>

      <div :if={@shown}>
        <div :if={@mine?} class="flex flex-wrap gap-3 px-3 pb-8">
          <.link id="add-device" navigate={~p"/people/devices/new"} class={button_class(:primary)}>
            Add a device
          </.link>
          <.link navigate={~p"/hello"} class={button_class(:plain)}>Change your name</.link>
        </div>

        <.section id="devices" label="Signed in on">
          <.rows>
            <.row :for={device <- @devices} id={"device-" <> device.id}>
              <%!-- The name, and under it how and when it was last here: beside
              the name a phone had no room for both. --%>
              <div class="min-w-0 py-1">
                <p class="truncate">{device.name}</p>
                <p class={["whitespace-normal text-meta", quiet_class()]}>
                  {if device.id == @device.id, do: "This device", else: seen(device.last_seen_at)}{where(
                    device.last_ip
                  )}
                </p>
              </div>
              <:trail>
                <form
                  :if={device.id == @device.id}
                  id="signout"
                  method="post"
                  action={~p"/signout"}
                  class="inline"
                >
                  <input
                    type="hidden"
                    name="_csrf_token"
                    value={Plug.CSRFProtection.get_csrf_token()}
                  />
                  <.button type="submit" kind={:quiet}>Sign out</.button>
                </form>
                <.button
                  :if={device.id != @device.id and (@mine? or @owner?)}
                  kind={:quiet}
                  phx-click="remove_device"
                  phx-value-id={device.id}
                  data-confirm={"Sign out #{device.name}? Whatever it has open closes."}
                >
                  Sign out
                </.button>
              </:trail>
            </.row>
            <.row :if={@devices == []}>
              <span class={quiet_class()}>Not signed in anywhere.</span>
            </.row>
          </.rows>
        </.section>

        <section
          :if={@owner? and not @mine?}
          id="remove-person"
          class="mx-3 mt-10 border-t border-black/10 pt-6 dark:border-white/10"
        >
          <p class="text-body font-semibold">Remove {@shown.name}</p>
          <p class={["pt-1 text-meta", quiet_class()]}>
            Signs out every device of theirs at once. They need a new invitation to come back.
          </p>
          <.button
            class="mt-3"
            kind={:danger}
            phx-click="remove_person"
            data-confirm={"Remove #{@shown.name} and sign out every device of theirs?"}
          >
            Remove {@shown.name}
          </.button>
        </section>
      </div>
    </.shell>
    """
  end
end
