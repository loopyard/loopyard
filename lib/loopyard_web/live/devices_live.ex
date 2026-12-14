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
      <ul id="devices" class="grid gap-mid px-mid sm:grid-cols-2 xl:grid-cols-3">
        <li :for={device <- @devices} id={"device-" <> device.id}>
          <.device_card device={device} here?={device.id == @here} through?={@through?} />
        </li>
        <li>
          <.link
            id="devices-add"
            navigate={~p"/devices/new"}
            data-shell="push"
            class={[
              "focus-ring flex h-full min-h-28 items-center gap-mid rounded-2xl border border-dashed border-black/15 p-mid dark:border-white/15",
              hover_class()
            ]}
          >
            <span class={[
              "flex h-12 w-12 flex-none items-center justify-center rounded-full",
              inset_class(),
              tone_class(:live)
            ]}>
              <.line_icon name={:plus} class="h-6 w-6" />
            </span>
            <span>
              <span class="block text-body font-semibold">Add a device</span>
              <span class={["block text-meta", quiet_class()]}>A phone, tablet or computer</span>
            </span>
          </.link>
        </li>
      </ul>
    </.shell>
    """
  end

  attr :device, :map, required: true
  attr :here?, :boolean, default: false
  attr :through?, :boolean, default: false

  # One device as a card: its picture, its name, and how it reaches this
  # Loopyard: the one in hand by how this page came, the others by how
  # they last did.
  defp device_card(assigns) do
    route =
      if assigns.here?,
        do:
          if(assigns.through?,
            do: {:relay, "Through the relay"},
            else: Devices.route(assigns.device) || {:direct, "Direct"}
          ),
        else: Devices.route(assigns.device)

    assigns = assign(assigns, route: route)

    ~H"""
    <.link
      navigate={~p"/devices/#{@device.id}"}
      data-shell="push"
      class={["focus-ring flex items-center gap-mid rounded-2xl p-mid", surface_link_class()]}
    >
      <span class={["flex h-12 w-12 flex-none items-center justify-center rounded-xl", inset_class()]}>
        <.line_icon name={Devices.icon(@device)} class="h-7 w-7" weight="1.4" />
      </span>
      <span class="min-w-0 flex-1">
        <span class="block truncate text-body font-semibold">{@device.name}</span>
        <span class={[
          "block truncate text-meta",
          if(@here?, do: tone_class(:good), else: quiet_class())
        ]}>
          {if @here?,
            do: "This device",
            else: "Active " <> String.downcase(Devices.seen(@device.last_seen_at))}
        </span>
        <span :if={@route} class={["flex items-center gap-minor truncate text-meta", quiet_class()]}>
          <.line_icon :if={elem(@route, 0) == :relay} name={:lock} class="h-3.5 w-3.5" />
          {elem(@route, 1)}
        </span>
      </span>
      <span class={["text-title leading-none", quiet_class()]} aria-hidden="true">›</span>
    </.link>
    """
  end
end
