defmodule LoopyardWeb.PersonLive do
  @moduledoc """
  One person: who they are and the devices they are signed in on.

  Your own page (`/people/me`, which your initial in the corner opens) is
  where you change your name; each device opens to itself, to rename or
  sign out. An owner looking at someone else's page can open theirs too,
  or remove them altogether; whatever their devices have open closes at
  once.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.People
  alias LoopyardWeb.UI.Devices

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
          devices:
            shown.id
            |> People.devices()
            |> Enum.sort_by(
              &{&1.id != (socket.assigns.device && socket.assigns.device.id),
               -(&1.last_seen_at || 0)}
            ),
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

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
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
          <.link navigate={~p"/hello"} class={button_class(:plain)}>Change your name</.link>
        </div>

        <.section id="devices" label="Signed in on">
          <.rows>
            <.row
              :for={device <- @devices}
              id={"device-" <> device.id}
              navigate={~p"/devices/#{device.id}"}
              chevron
            >
              <:icon>
                <.line_icon name={Devices.icon(device)} class="h-6 w-6 flex-none" weight="1.5" />
              </:icon>
              {device.name}
              <:trail>
                <span class={[
                  "text-meta",
                  if(device.id == @device.id, do: tone_class(:good), else: quiet_class())
                ]}>
                  {if device.id == @device.id,
                    do: "This device",
                    else: Devices.seen(device.last_seen_at)}
                </span>
              </:trail>
            </.row>
            <.row
              :if={@mine?}
              id="add-device"
              navigate={~p"/devices/new"}
              data-shell="push"
              tone={:link}
            >
              <:icon><.line_icon name={:plus} class="h-6 w-6 flex-none" /></:icon>
              Add a device
            </.row>
            <.row :if={@devices == [] and not @mine?}>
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
