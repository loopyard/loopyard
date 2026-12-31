defmodule LoopyardWeb.AlertsLive do
  @moduledoc """
  Alerts: whether this device shows them, and which kinds this person
  wants (`Loopyard.Alerts.Policy`), on all their devices.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Alerts, People}
  alias Loopyard.Alerts.{Policy, Push}
  alias LoopyardWeb.UI.Devices

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: People.subscribe()

    {:ok,
     socket
     |> assign(page_title: "Alerts", standing: nil, reason: nil, sent: nil)
     |> load()}
  end

  @impl true
  def handle_info({:people, :changed}, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  defp load(socket) do
    person = People.get(socket.assigns.person.id) || socket.assigns.person
    devices = People.devices(person.id)
    here = socket.assigns.device && Enum.find(devices, &(&1.id == socket.assigns.device.id))

    assign(socket,
      who: person,
      here: here,
      others: Enum.filter(devices, &(&1.push && (here == nil or &1.id != here.id))),
      refused?: Push.refused?()
    )
  end

  # What the app says of itself (`Notices`): "none" is a browser, or an app
  # that shows no alerts.
  @impl true
  def handle_event("standing", %{"status" => status} = said, socket)
      when status in ~w(none off on refused failed) do
    reason = said["reason"]
    {:noreply, load(assign(socket, standing: status, reason: is_binary(reason) && reason))}
  end

  def handle_event("on", _params, socket), do: {:noreply, push_event(socket, "alerts-on", %{})}

  def handle_event("off", _params, socket),
    do: {:noreply, socket |> assign(sent: nil) |> push_event("alerts-off", %{})}

  def handle_event("settings", _params, socket),
    do: {:noreply, push_event(socket, "alerts-settings", %{})}

  def handle_event("try", _params, socket) do
    sent = if socket.assigns.here, do: Push.try_out(socket.assigns.here), else: nil
    {:noreply, load(assign(socket, sent: sent))}
  end

  # The whole form as it stands: a kind not in it is one turned off.
  def handle_event("choose", params, socket) do
    wanted = List.wrap(params["kinds"])

    for rule <- Alerts.rules(),
        rule.kind() in wanted != Policy.on?(rule, socket.assigns.who),
        do: People.choose_alert(socket.assigns.who.id, rule.kind(), rule.kind() in wanted)

    {:noreply, load(socket)}
  end

  @doc "How this device stands, in a word, for a row that leads here."
  def summary(_person, device) do
    device = device && People.device(device.id)
    if device && device.push, do: "On", else: "Off"
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      flash={@flash}
      socket={@socket}
      me={assigns[:person]}
      title="Alerts"
      back={~p"/settings"}
      back_label="Settings"
      active={:settings}
      narrow
    >
      <div id="alerts-here" phx-hook="Notices">
        <p class={["px-mid text-body", quiet_class()]}>
          When an agent stops and you can get it going again, Loopyard tells your phone. Only
          your phone can read what an alert says.
        </p>

        <.section
          id="alerts-device"
          label={if @standing == "none", do: "Shown on", else: "This device"}
        >
          <.rows>
            <.row :if={@standing in ["on", "off", "failed", nil]} id="alerts-standing">
              {if @here, do: @here.name, else: "This device"}
              <:trail>
                <span :if={@standing == "on"} class={quiet_class()}>On</span>
                <.button :if={@standing in ["off", "failed"]} kind={:primary} phx-click="on">
                  Turn on
                </.button>
              </:trail>
            </.row>
            <.row :if={@standing == "refused"} id="alerts-refused">
              Off in this device's settings
              <:trail><.button phx-click="settings">Open Settings</.button></:trail>
            </.row>
            <.row :if={@standing == "none"} id="alerts-browser" navigate={~p"/devices/new"} chevron>
              Add an iPhone or iPad
            </.row>
            <.row :for={device <- @others} navigate={~p"/devices/#{device.id}"} chevron>
              <:icon>
                <.line_icon name={Devices.icon(device)} class="h-6 w-6 flex-none" weight="1.5" />
              </:icon>
              {device.name}
              <:trail><span class={quiet_class()}>On</span></:trail>
            </.row>
          </.rows>
          <p
            :if={@standing == "failed"}
            role="status"
            class={["px-mid pt-near text-body", tone_class(:bad)]}
          >
            Alerts could not be turned on. {@reason}
          </p>
          <p
            :if={@refused? and @sent == nil and (@standing == "on" or @others != [])}
            id="alerts-uncovered"
            class={["px-mid pt-near text-body", tone_class(:warn)]}
          >
            None are being sent: they go with <.name_link navigate={~p"/remote"}>remote access</.name_link>,
            which is off for this server.
          </p>
          <div :if={@standing == "on"} class="flex flex-wrap items-center gap-near px-mid pt-near">
            <.button phx-click="try">Send a test</.button>
            <.button kind={:plain} phx-click="off">Turn off</.button>
            <span :if={@sent == :ok} role="status" class={["text-body", quiet_class()]}>
              Sent. It arrives in a few seconds.
            </span>
            <span
              :if={match?({:error, _}, @sent)}
              role="status"
              class={["text-body", tone_class(:bad)]}
            >
              {elem(@sent, 1)}
            </span>
          </div>
        </.section>

        <.section id="alerts-kinds" label="Tell me when">
          <form id="alerts-choose" phx-change="choose">
            <.rows>
              <li :for={rule <- Alerts.rules()}>
                <label class="flex min-h-11 cursor-pointer items-center gap-mid px-mid py-near">
                  <span class="min-w-0 flex-1">
                    <span class="block text-body">{rule.label()}</span>
                    <span class={["block text-meta", quiet_class()]}>{rule.about()}</span>
                  </span>
                  <%!-- `switch`: WebKit draws it as one; elsewhere a box. --%>
                  <input
                    type="checkbox"
                    switch
                    name="kinds[]"
                    value={rule.kind()}
                    id={"alert-" <> rule.kind()}
                    checked={Policy.on?(rule, @who)}
                    class="flex-none"
                  />
                </label>
              </li>
            </.rows>
          </form>
          <p class={["px-mid pt-near text-meta", quiet_class()]}>
            On every device of yours. An alert goes to whoever last spoke to the agent, unless
            they are using its page, and leaves the lock screen once it is dealt with.
          </p>
        </.section>
      </div>
    </.shell>
    """
  end
end
