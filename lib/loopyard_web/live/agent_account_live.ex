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
    out = Accounts.out?(account)

    %{
      account: account,
      used: if(out, do: 1.0, else: week && min(max(week.used, 0.0), 1.0)),
      word:
        cond do
          Accounts.refused?(account) -> "Needs sign-in"
          out and Accounts.credit?(account) -> "On usage credit"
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
    <%!-- The app draws its own title and close around it: nothing here
    repeats them. Choosing an account closes it (`Dismiss`); in a browser
    the same link goes back to the agent. --%>
    <div
      id="account-sheet"
      data-shell-present="popover"
      phx-hook="Dismiss"
      class="mx-auto max-w-md px-2 pb-4 pt-2"
    >
      <a href={~p"/agents/#{@id}"} data-shell="dismiss" data-dismiss class="hidden" aria-hidden="true"></a>
      <p :if={@error} class={["px-3 pb-2 text-meta", tone_class(:bad)]}>{@error}</p>
      <.account_choices rows={@rows} current={@current} moving={@moving} />
      <p :if={@moving == nil} class={["px-3 pt-3 text-meta", quiet_class()]}>
        A move lets the agent finish its thought, then it carries on there.
      </p>
    </div>
    """
  end
end
