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
        <.row
          :for={{key, name, to, drawing} <- Enum.reject(places(), &(elem(&1, 0) == "agents"))}
          navigate={to}
          data-shell="push"
          chevron
        >
          <:icon>
            <svg
              class={["h-6 w-6 flex-none", tone_class(:live)]}
              viewBox="0 0 20 20"
              fill="currentColor"
              aria-hidden="true"
            >
              <path fill-rule="evenodd" clip-rule="evenodd" d={drawing} />
            </svg>
          </:icon>
          {name}
          <:trail><span class={["text-meta", quiet_class()]}>{@facts[key]}</span></:trail>
        </.row>
      </.rows>
      <.rows class="mt-major">
        <.row navigate={~p"/remote"} data-shell="push" chevron id="settings-remote">
          <:icon>
            <svg
              class={["h-6 w-6 flex-none", tone_class(:live)]}
              viewBox="0 0 20 20"
              fill="currentColor"
              aria-hidden="true"
            >
              <path
                fill-rule="evenodd"
                clip-rule="evenodd"
                d="M10 18a8 8 0 1 0 0-16 8 8 0 0 0 0 16ZM4.6 9.25h2.42c.07-1.6.4-3.1.93-4.28A6.52 6.52 0 0 0 4.6 9.25Zm0 1.5a6.52 6.52 0 0 0 3.35 4.28c-.53-1.18-.86-2.68-.93-4.28H4.6Zm3.92 0c.08 1.5.42 2.85.9 3.8.22.44.43.7.58.83.15-.13.36-.39.58-.83.48-.95.82-2.3.9-3.8H8.52Zm2.96-1.5c-.08-1.5-.42-2.85-.9-3.8A2.9 2.9 0 0 0 10 4.62c-.15.13-.36.39-.58.83-.48.95-.82 2.3-.9 3.8h2.96Zm1.5 1.5c-.07 1.6-.4 3.1-.93 4.28a6.52 6.52 0 0 0 3.35-4.28h-2.42Zm2.42-1.5a6.52 6.52 0 0 0-3.35-4.28c.53 1.18.86 2.68.93 4.28h2.42Z"
              />
            </svg>
          </:icon>
          Remote access
          <:trail><span class={["text-meta", quiet_class()]}>{@remote}</span></:trail>
        </.row>
        <.row navigate={~p"/devices/new"} data-shell="push" chevron id="settings-add-device">
          <:icon>
            <svg
              class={["h-6 w-6 flex-none", tone_class(:live)]}
              viewBox="0 0 20 20"
              fill="currentColor"
              aria-hidden="true"
            >
              <path
                fill-rule="evenodd"
                clip-rule="evenodd"
                d="M4 4a3 3 0 0 1 3-3h6a3 3 0 0 1 3 3v12a3 3 0 0 1-3 3H7a3 3 0 0 1-3-3V4Zm4.25 11.25a.75.75 0 0 0 0 1.5h3.5a.75.75 0 0 0 0-1.5h-3.5Z"
              />
            </svg>
          </:icon>
          Add a device
          <:trail><span class={["text-meta", quiet_class()]}>Phone, tablet or computer</span></:trail>
        </.row>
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
end
