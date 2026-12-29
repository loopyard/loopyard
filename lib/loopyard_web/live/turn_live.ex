defmodule LoopyardWeb.TurnLive do
  @moduledoc """
  One turn of an agent's conversation, at its own address: a person's
  message and everything that followed it, up to the next. To be opened in
  a window of its own from the run of steps it was in, and watched.

  It reads like a programming book (`LoopyardWeb.Chat.Book`): what Claude
  said, then each command and what it printed, each file written or changed,
  in colour, nothing folded and nothing boxed. It opens on its end and keeps
  to it as the turn goes on, as the conversation does (the `Scroll` hook);
  scrolled up, it stays put and a button says when something new came.

  The address names any item in the turn (`/agents/:id/turns/:item`), so a
  row anywhere in it leads to the same page.
  """
  use LoopyardWeb, :live_view

  import LoopyardWeb.Chat

  alias Loopyard.{Accounts, Agents, People, Ports}

  @impl true
  def mount(%{"id" => id, "item" => key}, _session, socket) do
    with true <- Loopyard.id?(id),
         %{archived: false} = agent <- Agents.get(id),
         true <- key =~ ~r/\A[A-Za-z0-9_-]{1,128}\z/,
         [_ | _] = items <- turn(id, key) do
      if connected?(socket) do
        Agents.subscribe(id)
        Ports.subscribe()
      end

      {:ok,
       socket
       |> assign(
         id: id,
         key: key,
         agent: agent,
         ids: ids(items),
         accounts: Accounts.list(),
         ports: Ports.for_agent(id),
         origin: "",
         app: LoopyardWeb.Shell.app?(socket),
         # The app shows a picture itself; a browser opens the picture file.
         pictures: if(LoopyardWeb.Shell.app?(socket), do: "preview")
       )
       |> named(items)
       |> stream_configure(:items, dom_id: &("turn-" <> dom_id(&1)))
       |> stream(:items, items)}
    else
      _ ->
        {:ok,
         socket
         |> put_flash(:error, "That is not in this agent's conversation.")
         |> push_navigate(to: ~p"/")}
    end
  end

  # The address this page was opened at, for the link it shares.
  @impl true
  def handle_params(_params, uri, socket) do
    %URI{scheme: scheme, authority: authority} = URI.parse(uri)
    {:noreply, assign(socket, origin: "#{scheme}://#{authority}")}
  end

  # The turn as the conversation has it now: what changed in it is drawn
  # again in place, what came after its last step is added at the end.
  @impl true
  def handle_info({:agent_items, id, _items}, socket) do
    case turn(id, socket.assigns.key) do
      [_ | _] = items ->
        {:noreply,
         items
         |> Enum.reduce(socket, &stream_insert(&2, :items, &1))
         |> assign(ids: ids(items))
         |> named(items)}

      _ ->
        {:noreply, socket}
    end
  end

  # A rewind took the turn back, or part of it: drawn again as it now is.
  def handle_info({:agent_rewound, id}, socket) do
    case turn(id, socket.assigns.key) do
      [_ | _] = items ->
        {:noreply,
         socket |> assign(ids: ids(items)) |> named(items) |> stream(:items, items, reset: true)}

      _ ->
        {:noreply, Hyperkit.Shell.close(socket, ~p"/agents/#{id}")}
    end
  end

  def handle_info({:agent_view, id}, socket) do
    case Agents.get(id) do
      %{archived: false} = agent -> {:noreply, assign(socket, agent: agent)}
      _ -> {:noreply, Hyperkit.Shell.close(socket)}
    end
  end

  def handle_info({:ports, :changed}, socket),
    do: {:noreply, assign(socket, ports: Ports.for_agent(socket.assigns.id))}

  # Its agent was archived: nothing here is of anything now.
  def handle_info({:agent_archived, _id}, socket),
    do: {:noreply, Hyperkit.Shell.close(socket)}

  def handle_info(_other, socket), do: {:noreply, socket}

  # The turn an item is in: from the person's message before it (or the
  # start) up to the next one. A message waiting to be sent, or taken back,
  # is in no turn.
  defp turn(id, key) do
    Agents.view(id).items
    |> Enum.reject(&(&1[:waiting] || &1[:gone]))
    |> Enum.chunk_while([], &chunk/2, fn
      [] -> {:cont, []}
      turn -> {:cont, Enum.reverse(turn), []}
    end)
    |> Enum.find([], fn turn -> Enum.any?(turn, &(dom_id(&1) == "i-" <> key)) end)
  end

  defp chunk(%{kind: :user} = item, []), do: {:cont, [item]}
  defp chunk(%{kind: :user} = item, turn), do: {:cont, Enum.reverse(turn), [item]}
  defp chunk(item, turn), do: {:cont, [item | turn]}

  defp ids(items), do: Enum.map(items, & &1.id)

  # Named for what began it: the first line of the person's message, as a
  # window is named in the list of windows.
  defp named(socket, [%{kind: :user, text: text} | _]) when is_binary(text) and text != "" do
    title = text |> String.split("\n") |> hd() |> String.slice(0, 80)
    assign(socket, title: title, page_title: socket.assigns.agent.name <> " · " <> title)
  end

  defp named(socket, _items),
    do:
      assign(socket,
        title: "What happened",
        page_title: socket.assigns.agent.name <> " · What happened"
      )

  defp there(origin, ports, agent, person) do
    host = LoopyardWeb.PortsLive.host(origin)
    away = if host not in ["localhost", "127.0.0.1", "[::1]"], do: host
    %{host: away, ports: ports, at: if(People.owner?(person), do: agent.machine_id)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <%!-- A page of the turn alone (`window`). --%>
    <.window
      app={@app}
      back={~p"/agents/#{@id}"}
      back_label={@agent.name}
      title={@title}
      facts={@agent.name}
      flash={@flash}
    >
      <:action>
        <%!-- A link to the turn, for the system's share sheet. In the app
        these are its toolbar's (`data-shell-item`): Share, and the way to
        the browser. --%>
        <.icon_button
          id="share-turn"
          phx-hook="ShareLink"
          hidden={@app}
          data-url={@origin <> ~p"/agents/#{@id}/turns/#{@key}"}
          data-shell-item="share"
          data-shell-icon="square.and.arrow.up"
          data-shell-label="Share"
          label="Share link"
          icon={:share}
        />
        <a
          :if={@app}
          hidden
          href={@origin <> ~p"/agents/#{@id}/turns/#{@key}"}
          target="_blank"
          rel="noopener"
          data-shell="external"
          data-shell-item="browser"
          data-shell-icon="safari"
          data-shell-label="Open in browser"
        ></a>
      </:action>
      <.items
        id="turn"
        items={@streams.items}
        base={~p"/agents/#{@id}"}
        pictures={@pictures}
        accounts={@accounts}
        there={there(@origin, @ports, @agent, @person)}
      >
        Nothing in this turn yet.
      </.items>
    </.window>
    """
  end
end
