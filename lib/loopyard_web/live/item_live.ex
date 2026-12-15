defmodule LoopyardWeb.ItemLive do
  @moduledoc """
  One message or command of an agent, at its own address: to be opened in a
  window of its own and watched, or sent to someone. It follows the agent as
  the conversation's page does, so a command still running fills in here. From
  it the same thing can be seen where it was said (`View in chat`), and its
  plain text copied.
  """
  use LoopyardWeb, :live_view

  import LoopyardWeb.Chat

  alias Loopyard.{Accounts, Agents}
  alias LoopyardWeb.Chat.Tools

  @impl true
  def mount(%{"id" => id, "item" => key}, _session, socket) do
    with true <- Loopyard.id?(id),
         %{archived: false} = agent <- Agents.get(id),
         true <- key =~ ~r/\A[A-Za-z0-9_-]{1,128}\z/,
         %{} = item <- find(id, key) do
      if connected?(socket), do: Agents.subscribe(id)

      {:ok,
       assign(socket,
         id: id,
         key: key,
         agent: agent,
         item: item,
         app: LoopyardWeb.Shell.app?(socket),
         accounts: Accounts.list(),
         page_title: agent.name <> " · " <> named(item)
       )}
    else
      _ ->
        {:ok,
         socket
         |> put_flash(:error, "That is not in this agent's conversation.")
         |> push_navigate(to: ~p"/")}
    end
  end

  defp find(id, key), do: Enum.find(Agents.view(id).items, &(dom_id(&1) == "i-" <> key))

  @impl true
  def handle_info({:agent_items, _id, items}, socket) do
    case Enum.find(items, &(&1.id == socket.assigns.item.id)) do
      nil -> {:noreply, socket}
      item -> {:noreply, assign(socket, item: item)}
    end
  end

  # Its agent was archived: nothing here is of anything now.
  def handle_info({:agent_archived, _id}, socket),
    do: {:noreply, LoopyardWeb.Shell.done(socket)}

  def handle_info(_other, socket), do: {:noreply, socket}

  defp named(%{kind: :tool} = item),
    do: [Tools.name(item), Tools.gist(item)] |> Enum.reject(&is_nil/1) |> Enum.join(" · ")

  defp named(%{kind: :user, by: by}) when is_binary(by),
    do: "Message from " <> LoopyardWeb.Chat.author(by)

  defp named(%{kind: :user}), do: "Message from you"
  defp named(_item), do: "From the conversation"

  @impl true
  def render(assigns) do
    ~H"""
    <%!-- One thing from the conversation alone (`window`). --%>
    <.window
      app={@app}
      back={~p"/agents/#{@id}"}
      back_label={@agent.name}
      title={named(@item)}
      facts={@agent.name}
      flash={@flash}
    >
      <:action>
        <.button
          id="copy-item"
          phx-hook="Copy"
          data-url={~p"/agents/#{@id}/items/#{@key}/raw"}
        >
          Copy
        </.button>
        <.link navigate={~p"/agents/#{@id}?#{[at: @key]}"} class={button_class(:plain)}>
          View in chat
        </.link>
      </:action>
      <%!-- Written out, as a turn's page has it (`Chat.Book`). --%>
      <div id="item" data-kind={@item.kind}>
        <.item item={@item} base={~p"/agents/#{@id}"} accounts={@accounts} />
      </div>
    </.window>
    """
  end
end
