defmodule LoopyardWeb.WatchLive do
  @moduledoc """
  One agent, for someone given a watch link: what it says and does as it
  happens, and nothing to press. The token in the address is the key; it is
  checked when the page opens and again whenever the agent changes, so a link
  the owner ends stops working while it is open.

  There is no event here that writes. That is the whole of "watch-only": not
  a switch on the owner's page, a page that has no way to act.
  """
  use LoopyardWeb, :live_view

  import LoopyardWeb.Chat

  alias Loopyard.Agents

  @impl true
  def mount(%{"token" => token}, _session, socket) do
    case Agents.watched(token) do
      %{id: id} ->
        if connected?(socket), do: Agents.subscribe(id)
        view = Agents.view(id)

        {:ok,
         socket
         |> assign(id: id, token: token, base: "/watch/" <> token)
         |> summary(view)
         |> stream_configure(:items, dom_id: &dom_id/1)
         |> stream(:items, view.items)}

      nil ->
        {:ok, assign(socket, id: nil, page_title: "Watch link")}
    end
  end

  defp summary(socket, view) do
    assign(socket,
      agent: view.agent,
      status: view.status,
      going: view.going,
      facts:
        [
          "Watching",
          (model = view.model_now || view.agent.model) && model_name(model),
          context(view.meter)
        ]
        |> Enum.filter(&(&1 not in [nil, ""]))
        |> Enum.join(" · "),
      page_title: "#{view.agent.name} · #{view.status |> status_words() |> elem(0)}"
    )
  end

  @impl true
  def handle_info({:agent_items, _id, items}, %{assigns: %{id: id}} = socket) when is_binary(id),
    do: {:noreply, Enum.reduce(items, socket, &stream_insert(&2, :items, &1))}

  # The agent changed: its status, its name, or its watch links.
  def handle_info({:agent_view, id}, %{assigns: %{id: id, token: token}} = socket) do
    with %{id: ^id} <- Agents.watched(token),
         %{agent: _} = view <- Agents.summary(id) do
      {:noreply, summary(socket, view)}
    else
      _ -> {:noreply, push_navigate(socket, to: socket.assigns.base)}
    end
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(%{id: nil} = assigns) do
    ~H"""
    <main class="mx-auto max-w-3xl px-3 py-16">
      <h1 class="px-3 text-title font-semibold">This watch link does not work</h1>
      <.note class="px-3 pt-2">
        It was ended by the agent's owner, or it was never a link. Ask them for a new one.
      </.note>
    </main>
    """
  end

  def render(assigns) do
    ~H"""
    <.focus title={@agent.name} facts={@facts} flash={@flash} under_rows={length(@going)}>
      <:mark>
        <% {word, tone} = status_words(@status) %>
        <.agent_mark tone={tone} label={word} />
      </:mark>
      <:under><.going base={@base} going={@going} /></:under>
      <.items id="items" items={@streams.items} base={@base} watching>
        Nothing yet.
      </.items>
    </.focus>
    """
  end
end
