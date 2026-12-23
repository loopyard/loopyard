defmodule LoopyardWeb.WatchLive do
  @moduledoc """
  One agent, for someone given a watch link: what it says and does as it
  happens, and nothing to press. The token in the address is the key; it is
  checked when the page opens and again whenever the agent changes, so a link
  the owner ends stops working while it is open.

  There is no event here that writes. That is the whole of "watch-only": not
  a switch on the owner's page, a page that has no way to act. The only
  events are the reader's own scrolling: the piece of the conversation
  before or after what is on the page, drawn as on the agent's page
  (`Chat.Window`, `Chat.conversation/1` and the `Scroll` hook). Every step
  is written out, as a watcher has no turn's page to open a run of them in.
  """
  use LoopyardWeb, :live_view

  import LoopyardWeb.Chat

  alias Loopyard.Agents
  alias LoopyardWeb.Chat.Window

  # The reader's scrolling, and nothing else (see the moduledoc).
  @reads ~w(earlier later latest)

  @impl true
  def mount(%{"token" => token}, _session, socket) do
    case Agents.watched(token) do
      %{id: id} ->
        if connected?(socket), do: Agents.subscribe(id)
        view = Agents.conversation(id)

        {:ok,
         socket
         |> assign(id: id, token: token, base: "/watch/" <> token)
         |> assign(open: true)
         |> summary(view)
         |> stream_configure(:items, dom_id: &dom_id/1)
         |> Window.tail(view.items)}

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
    do:
      {:noreply,
       items
       |> Enum.filter(&in_conversation?/1)
       |> Enum.reduce(socket, &Window.arrive/2)}

  # A rewind took items away: drawn again from what is left, on its end.
  def handle_info({:agent_rewound, id}, %{assigns: %{id: id}} = socket),
    do: {:noreply, Window.tail(socket, Agents.conversation(id).items)}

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

  # Scrolled near either end of the page, or the arrow to the latest.
  @impl true
  def handle_event(read, _params, %{assigns: %{id: id}} = socket)
      when read in @reads and is_binary(id) do
    items = fn -> Agents.conversation(id).items end

    {:noreply,
     case read do
       "earlier" -> Window.earlier(socket, items.())
       "later" -> Window.later(socket, items.())
       "latest" -> Window.latest(socket, items)
     end}
  end

  @impl true
  def render(%{id: nil} = assigns) do
    ~H"""
    <main class="mx-auto max-w-3xl px-mid py-apart">
      <h1 class="px-mid text-title font-semibold">This watch link does not work</h1>
      <.note class="px-mid pt-near">
        It was ended by the agent's owner, or it was never a link. Ask them for a new one.
      </.note>
    </main>
    """
  end

  def render(assigns) do
    ~H"""
    <.focus title={@agent.name} facts={@facts} flash={@flash}>
      <:mark>
        <% {word, tone} = status_words(@status) %>
        <.agent_mark tone={tone} label={word} />
      </:mark>
      <.conversation
        id="items"
        items={@streams.items}
        earlier={@earlier}
        later={@later}
        base={@base}
        watching
      >
        Nothing yet.
      </.conversation>
    </.focus>
    """
  end
end
