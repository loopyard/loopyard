defmodule LoopyardWeb.DevicesLive do
  @moduledoc """
  Your devices: the one in your hand first, then every other you are signed
  in on, each opening to itself. Adding one is here too.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.People
  alias LoopyardWeb.UI.Devices

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: People.subscribe()

    {:ok,
     socket
     |> assign(page_title: "Devices", through?: LoopyardWeb.Remote.relayed?(socket))
     |> assign(screens: LoopyardWeb.Shell.screens(socket))
     |> load()}
  end

  defp load(socket) do
    here = socket.assigns.device && socket.assigns.device.id

    devices =
      socket.assigns.person.id
      |> People.devices()
      |> Enum.sort_by(&{&1.id != here, -(&1.last_seen_at || 0)})

    assign(socket, devices: devices, here: here)
  end

  @impl true
  def handle_info({:people, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:devices}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title="Devices"
      tabs
      add={~p"/devices/new"}
      add_label="Add a device"
    >
      <:action>
        <.link
          navigate={~p"/devices/new"}
          data-shell="push"
          class={[button_class(:primary), "in-toolbar max-md:hidden"]}
        >
          Add a device
        </.link>
      </:action>
      <.listing id="devices" lead="Device" cols={["Last used", "Uses", "Added"]}>
        <.device_row
          :for={device <- @devices}
          device={device}
          here?={device.id == @here}
          through?={@through?}
          connection?={!!(device.id == @here && @screens && @screens.connection)}
        />
      </.listing>
    </.shell>
    """
  end

  attr :device, :map, required: true
  attr :here?, :boolean, default: false
  attr :through?, :boolean, default: false
  attr :connection?, :boolean, default: false, doc: "in the app: the way to its connection screen"

  # One device in the list of them: what it is and how it reaches this
  # Loopyard (the one in hand by how this page came, the others by how they
  # last did), then when it was last used, what it uses, and when it was
  # added. The one in hand is the only one in colour.
  defp device_row(assigns) do
    route =
      if assigns.here?,
        do:
          if(assigns.through?,
            do: {:relay, "Through the relay"},
            else: Devices.route(assigns.device) || {:direct, "Direct"}
          ),
        else: Devices.route(assigns.device)

    assigns = assign(assigns, route: route, uses: Devices.uses(assigns.device))

    ~H"""
    <.listing_row id={"device-" <> @device.id}>
      <:mark>
        <.line_icon
          name={Devices.icon(@device)}
          class={["h-6 w-6 flex-none", quiet_class()]}
          weight="1.5"
        />
      </:mark>
      <:title>
        <.link
          navigate={~p"/devices/#{@device.id}"}
          data-shell="push"
          class="focus-ring rounded hover:underline"
        >
          {@device.name}
        </.link>
      </:title>
      <:sub :if={@route}>
        <.line_icon :if={elem(@route, 0) == :relay} name={:lock} class="inline h-3.5 w-3.5" />
        {elem(@route, 1)}
        <%!-- The one in hand, in the app: on to the app's connection screen. --%>
        <a
          :if={@connection?}
          id="devices-connection"
          href="loopyard://route?show=connection"
          class="focus-ring rounded text-brand-iris hover:underline dark:text-brand-iris-bright"
        >
          · Connection ›
        </a>
      </:sub>
      <:cell label="Last used">
        <span :if={@here?} class={tone_class(:good)}>This one</span>
        <span :if={!@here?}>{Devices.seen(@device.last_seen_at)}</span>
      </:cell>
      <:cell label="Uses" blank={!@uses}>{@uses}</:cell>
      <:cell label="Added">{Devices.day(@device.created_at)}</:cell>
    </.listing_row>
    """
  end
end
