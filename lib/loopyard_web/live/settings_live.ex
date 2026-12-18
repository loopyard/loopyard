defmodule LoopyardWeb.SettingsLive do
  @moduledoc """
  A phone's way to the places: Fleet, Accounts, Machines and Ports, each a
  row with one line on how it stands. A wider screen has them in the left
  column on every page; a phone has the agents there, and this page behind
  the gear.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Accounts, Agents, Machines, Ports}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      Agents.subscribe()
      Accounts.subscribe()
      Machines.subscribe()
      Ports.subscribe()
      Loopyard.Remote.subscribe()
    end

    {:ok,
     socket
     |> assign(page_title: "Settings", through?: LoopyardWeb.Remote.relayed?(socket))
     |> load()}
  end

  @impl true
  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    states = Enum.map(Agents.list(), &Agents.status/1)
    asking = Enum.count(states, &(&1[:waiting] == true))
    working = Enum.count(states, &(&1[:phase] == :working))
    ports = Ports.list()

    assign(socket,
      facts: %{
        "fleet" =>
          cond do
            asking > 0 -> "#{asking} #{if asking == 1, do: "needs", else: "need"} you"
            working > 0 -> "#{working} working"
            true -> "All quiet"
          end,
        "accounts" => count(Accounts.list(), "account"),
        "machines" => count(Machines.list(), "machine"),
        "ports" => if(ports == [], do: "None open", else: "#{length(ports)} open"),
        "people" => count(Loopyard.People.list(), "person") |> String.replace("persons", "people")
      },
      remote:
        case Loopyard.Remote.status() do
          nil -> "Off"
          %{up: true} -> if(socket.assigns.through?, do: "Relay", else: "Direct")
          %{error: nil} -> "Connecting"
          _ -> "Not connected"
        end
    )
  end

  defp count([_], word), do: "1 " <> word
  defp count(list, word), do: "#{length(list)} #{word}s"

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:settings}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title="Settings"
    >
      <.rows>
        <.destination
          :for={{key, name, to, icon} <- Enum.reject(places(), &(elem(&1, 0) == "agents"))}
          navigate={to}
          label={name}
          icon={icon}
          detail={@facts[key]}
        />
      </.rows>
      <.rows class="mt-major">
        <.destination
          id="settings-remote"
          navigate={~p"/remote"}
          icon={:globe}
          label="Remote access"
          detail={@remote}
        />
        <.destination
          id="settings-add-device"
          navigate={~p"/devices/new"}
          icon={:phone}
          label="Add a device"
          detail="Phone, tablet or computer"
        />
      </.rows>
      <%!-- What is this device's and this person's own: the chime, the name. --%>
      <.section label="On this device">
        <div class="flex flex-wrap items-center gap-near px-minor">
          <LoopyardWeb.UI.Rail.sound_toggle id="sound" />
          <a
            :if={assigns[:person]}
            href="/hello"
            data-shell="sheet"
            class={[
              "focus-ring inline-flex h-11 items-center rounded-lg px-mid text-meta",
              hover_class()
            ]}
          >
            You are {@person.name}. Change your name
          </a>
        </div>
      </.section>
    </.shell>
    """
  end

  attr :id, :string, default: nil
  attr :navigate, :string, required: true
  attr :icon, :atom, required: true
  attr :label, :string, required: true
  attr :detail, :string, required: true

  defp destination(assigns) do
    ~H"""
    <.row id={@id} navigate={@navigate} data-shell="push" chevron>
      <:icon><.line_icon name={@icon} class={["size-6", tone_class(:live)]} /></:icon>
      <span class="flex flex-wrap items-baseline justify-between gap-x-near">
        <span>{@label}</span>
        <span :if={@detail} class={["min-w-0 truncate text-meta", quiet_class()]}>{@detail}</span>
      </span>
    </.row>
    """
  end
end
