defmodule LoopyardWeb.AgentAccountLive do
  @moduledoc """
  Which account an agent draws on, in a sheet the native app draws itself
  (`data-shell="sheet"`), as the model picker is: every account on one calm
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
    moving = Agents.status(agent)[:moving]

    assign(socket,
      current: agent.account_id,
      moving: moving,
      rows: choices()
    )
  end

  @doc "Every account as a row to choose from: `%{account, used, word}`."
  def choices, do: Enum.map(Accounts.list(), &account_choice/1)

  defp account_choice(account) do
    week = Enum.find(Accounts.windows(account), &(&1.name == "seven_day"))
    short = Enum.find(Accounts.windows(account), &(&1.name == "five_hour"))
    out = Accounts.out?(account)

    %{
      account: account,
      limits: LoopyardWeb.UI.Graph.limits(Accounts.windows(account)),
      used: if(out, do: 1.0, else: week && min(max(week.used, 0.0), 1.0)),
      word:
        cond do
          Accounts.refused?(account) -> "Needs sign-in"
          out and Accounts.credit?(account) -> "On credit"
          (out and short) && short.used >= 1 -> "5-hour limit"
          out -> "Used up"
          week -> "#{round(week.used * 100)}% used"
          true -> nil
        end
    }
  end

  @impl true
  def handle_event("move", %{"to" => to}, socket) do
    case Agents.move(socket.assigns.id, to, :drain) do
      :ok -> {:noreply, socket |> assign(error: nil) |> load() |> push_event("dismiss", %{})}
      {:error, why} -> {:noreply, assign(socket, error: why)}
    end
  end

  @impl true
  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <%!-- Choosing an account closes it (`Dismiss`). --%>
    <.sheet
      id="account-sheet"
      title="Account"
      close={~p"/agents/#{@id}"}
      class="px-near pb-mid"
    >
      <p :if={@error} class={["px-mid pb-near text-meta", tone_class(:bad)]}>{@error}</p>
      <.account_choices rows={@rows} current={@current} moving={@moving} />
      <p :if={@moving == nil} class={["px-mid pt-mid text-meta", quiet_class()]}>
        A move lets the agent finish its thought, then it carries on there.
      </p>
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
