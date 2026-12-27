defmodule LoopyardWeb.AgentAccountLive do
  @moduledoc """
  Which account an agent draws on, in a sheet the native app draws itself
  (`data-shell="sheet"`). Every account has one
  row (its name, how much of its week is used, a tick beside the one in use),
  and a tap that moves the agent there. While a move is under way the row it
  is going to says so and nothing else can be tapped; the tick follows when
  it lands. In a browser it is a page that leads back to the chat.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.{Accounts, Agents}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Loopyard.id?(id) && Agents.get(id) do
      %{archived: false} ->
        if connected?(socket) do
          Agents.subscribe(id)
          Accounts.subscribe()
        end

        {:ok, socket |> assign(id: id, page_title: "Account", error: nil) |> load()}

      _ ->
        {:ok, push_navigate(socket, to: ~p"/")}
    end
  end

  defp load(socket) do
    agent = Agents.get(socket.assigns.id)
    status = Agents.status(agent)

    assign(socket,
      current: agent.account_id,
      moving: status[:moving],
      working: status.phase == :working,
      rows: choices()
    )
  end

  @doc "Every account as a row to choose from: `%{account, used, word}`."
  def choices(accounts \\ Accounts.list()),
    do:
      accounts
      |> Enum.sort_by(&{Accounts.maker(&1), String.downcase(&1.name)})
      |> Enum.map(&account_choice/1)

  def account_choice(account) do
    windows = Accounts.windows(account)
    week = Enum.find(windows, &(&1.name == "seven_day"))

    %{
      account: account,
      limits: LoopyardWeb.UI.Graph.limits(windows),
      used: week && min(max(week.used, 0.0), 1.0),
      word:
        cond do
          Accounts.refused?(account) -> "Needs sign-in"
          Accounts.credit?(account) -> "On credit"
          block = account_block(account) -> elem(block, 0)
          windows == [] -> "Not read yet"
          true -> nil
        end
    }
  end

  @impl true
  def handle_event("move", %{"to" => to}, socket) do
    case Agents.move(socket.assigns.id, to, :drain) do
      :ok ->
        {:noreply,
         socket
         |> assign(error: nil)
         |> load()
         |> Hyperkit.Shell.close(~p"/agents/#{socket.assigns.id}")}

      {:error, why} ->
        {:noreply, assign(socket, error: why)}
    end
  end

  @impl true
  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <%!-- Choosing an account closes it (`Hyperkit.Shell.close/2`). --%>
    <.sheet
      id="account-sheet"
      title="Account"
      close={~p"/agents/#{@id}"}
      class="px-near pb-mid"
    >
      <p :if={@error} class={["px-mid pb-near text-meta", tone_class(:bad)]}>{@error}</p>
      <.account_choices rows={@rows} current={@current} moving={@moving} working={@working} />
      <.link
        :if={@current}
        id="account-page"
        navigate={~p"/accounts/#{@current}"}
        data-shell="push"
        class={["inline-flex min-h-11 items-center px-mid text-meta", tone_class(:live)]}
      >
        About this account
      </.link>
      <.link
        id="account-move-machine"
        navigate={~p"/agents/#{@id}/move"}
        data-shell="sheet"
        class={["flex min-h-11 items-center px-mid text-meta", tone_class(:live)]}
      >
        Continue on another machine
      </.link>
      <%!-- A restored main window has no sheet to dismiss and hides the web header. --%>
      <.link
        href={~p"/agents/#{@id}"}
        class={["inline-flex min-h-11 items-center px-mid text-meta", tone_class(:live)]}
      >
        Back to conversation
      </.link>
    </.sheet>
    """
  end
end
