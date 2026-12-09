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
    end

    {:ok, socket |> assign(page_title: "Settings") |> load()}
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
        "ports" => if(ports == [], do: "None open", else: "#{length(ports)} open")
      }
    )
  end

  defp count([_], word), do: "1 " <> word
  defp count(list, word), do: "#{length(list)} #{word}s"

  @impl true
  def render(assigns) do
    ~H"""
    <.shell active={:settings} socket={@socket} me={assigns[:me]} flash={@flash} title="Settings">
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
      <%!-- What is this device's and this person's own: the chime, the name. --%>
      <.section label="On this device">
        <div class="flex flex-wrap items-center gap-2 px-1">
          <LoopyardWeb.UI.Rail.sound_toggle id="sound" />
          <a
            :if={assigns[:me]}
            href="/hello"
            data-shell="sheet"
            class={[
              "focus-ring inline-flex h-11 items-center rounded-lg px-3 text-meta",
              hover_class()
            ]}
          >
            You are {assigns[:me]}. Change your name
          </a>
        </div>
      </.section>
    </.shell>
    """
  end
end
