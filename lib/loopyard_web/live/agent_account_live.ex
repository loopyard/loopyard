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
      rows: Enum.map(Accounts.list(), &account_choice/1)
    )
  end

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
      :ok -> {:noreply, socket |> assign(error: nil) |> load()}
      {:error, why} -> {:noreply, assign(socket, error: why)}
    end
  end

  @impl true
  def handle_info(_changed, socket), do: {:noreply, load(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <div id="account-sheet" data-shell-present="sheet" class="mx-auto max-w-md px-4 pb-6 pt-2">
      <div class="flex items-center gap-3 px-3 pb-2 pt-1">
        <h1 class="min-w-0 flex-1 text-title font-semibold">Account</h1>
        <a
          href={~p"/agents/#{@id}"}
          data-shell="dismiss"
          data-dismiss
          class={[
            "focus-ring inline-flex min-h-11 items-center rounded-lg px-3 text-body font-semibold",
            tone_class(:live)
          ]}
        >
          Done
        </a>
      </div>
      <p :if={@error} class={["px-3 pb-2 text-meta", tone_class(:bad)]}>{@error}</p>
      <button
        :for={row <- @rows}
        type="button"
        role="menuitemradio"
        aria-checked={to_string(row.account.id == @current)}
        disabled={@moving != nil or row.account.id == @current}
        phx-click={JS.push("move", value: %{to: row.account.id})}
        data-account-choice={row.account.id}
        class={[
          "focus-ring flex min-h-14 w-full items-center gap-3 rounded-xl px-3 text-left",
          @moving == nil && row.account.id != @current && hover_class()
        ]}
      >
        <span class="min-w-0 flex-1">
          <span class={[
            "block truncate text-lead capitalize",
            row.account.id == @current && "font-semibold"
          ]}>
            {row.account.name}
          </span>
          <span class={["block text-meta", quiet_class()]}>
            {if @moving == row.account.id, do: "Moving…", else: row.word || "Not read yet"}
          </span>
        </span>
        <span class="h-1 w-16 flex-none overflow-hidden rounded-full bg-black/10 dark:bg-white/15">
          <span
            class="block h-full bg-neutral-400 dark:bg-neutral-500"
            style={"width: #{round((row.used || 0) * 100)}%"}
          ></span>
        </span>
        <span class="w-4 flex-none text-brand-iris dark:text-brand-iris-bright" aria-hidden="true">
          {if row.account.id == @current, do: "✓"}
        </span>
      </button>
      <p :if={@moving == nil} class={["px-3 pt-3 text-meta", quiet_class()]}>
        A move lets the agent finish its thought, then it carries on there.
      </p>
    </div>
    """
  end
end
