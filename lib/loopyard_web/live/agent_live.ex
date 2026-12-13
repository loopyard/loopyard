defmodule LoopyardWeb.AgentLive do
  @moduledoc """
  One agent's conversation: what Claude said and did (with screenshots where
  they happened), the box to write in, and what can be done to the agent —
  interrupt, stop, change model, continue on another account.

  The page is a fixed shell: the bar and the message box stay put and only the
  conversation scrolls. At `/agents/:id/chat` (`:chat`) it is the chat alone,
  with no columns beside it, to be torn off into a window of its own; what is
  set about the agent is under the bar's gear there.
  """
  use LoopyardWeb, :live_view

  import LoopyardWeb.Chat

  alias Loopyard.{Accounts, Agents, Ports}
  alias LoopyardWeb.Chat.Stack

  @impl true
  def mount(%{"id" => id} = params, _session, socket) do
    case Loopyard.id?(id) && Agents.get(id) do
      %{archived: false} ->
        if connected?(socket) do
          Agents.subscribe(id)
          Accounts.subscribe()
          Ports.subscribe()

          # With no left column to say so, the page itself says who is here.
          if socket.assigns.live_action == :chat and socket.assigns[:me],
            do: LoopyardWeb.Presence.here(socket.assigns.me, id)
        end

        view = Agents.view(id)

        socket =
          socket
          |> assign(
            id: id,
            panel: false,
            # The app shows a picture itself (Quick Look); a browser follows
            # the link to the picture's page.
            pictures: "preview",
            # In the native app + and the model open sheets the app draws
            # (`AttachLive`, `ModelLive`); in a browser, menus over the box.
            # Off until they are walked on a real phone and Mac: on 0.15–0.17
            # a fit sheet drew its page outside it on a phone, and on a Mac
            # the page took the whole window with no way back.
            # "native_sheets": true in settings.json turns them on.
            app: LoopyardWeb.Shell.app?(socket) and Loopyard.Settings.get("native_sheets", false),
            attached: Loopyard.Attached.list(id, socket.assigns[:me]),
            # Sent while a file was still on its way up: the words, sent
            # once every file is up.
            send_waiting: nil,
            editing: nil,
            # A rewind being looked at: the message it goes back to before,
            # and what would go, said in the message box's place.
            rewinding: nil,
            accounts: Accounts.list(),
            in_app: LoopyardWeb.Shell.app?(socket),
            watch_url: nil,
            origin: ""
          )
          |> assign(open: Loopyard.Settings.get("open_tools", false))
          |> assign(links: %{}, looking: nil, ports: Ports.for_agent(id))
          |> summary(view)
          |> stream_configure(:items, dom_id: &dom_id/1)
          |> then(fn socket ->
            # The app opens a turn or a picture as a sheet: a page of its own
            # that shows only that. The conversation it would lie over is not
            # drawn there, only counted, until the page is led somewhere else.
            # The right column alone (`:side`) draws no conversation at all.
            alone =
              socket.assigns.live_action == :side or
                (socket.assigns.live_action in [:turn, :picture] and
                   LoopyardWeb.Shell.app?(socket))

            socket
            |> assign(alone: alone)
            |> tail(
              view.items,
              if(alone, do: length(view.items), else: opening(view.items, at(params)))
            )
          end)
          |> allow_upload(:files,
            # Any file. What Claude can take of it is settled when it is
            # sent (`Loopyard.Attachments`): a picture, a PDF, or text in
            # the message; anything else only saved on the agent's machine.
            # The size stays under the runner link's 96 MB frame.
            accept: :any,
            max_entries: 10,
            max_file_size: 80_000_000,
            auto_upload: true,
            progress: &up/3
          )
          # A page process of its own, new (a first load, or back after the
          # server restarted): it holds no files yet. The box gives back
          # what it is holding (`fresh`, app.js).
          |> then(
            &if(connected?(&1),
              do:
                push_event(&1, "fresh", %{
                  build: LoopyardWeb.Endpoint.static_path("/assets/app.js")
                }),
              else: &1
            )
          )

        {:ok, socket}

      _ ->
        {:ok,
         socket |> put_flash(:error, "That agent does not exist.") |> push_navigate(to: ~p"/")}
    end
  end

  # The address this page was opened at, so a link made here works from
  # wherever the person is (this Mac's name, a Tailscale address).
  @impl true
  def handle_params(params, uri, socket) do
    %URI{scheme: scheme, authority: authority} = URI.parse(uri)

    at = at(params)
    socket = assign(socket, origin: "#{scheme}://#{authority}", at: at)

    # Led from a sheet's page to the conversation itself: it is drawn now.
    # Or led to an address that is not on the page, before it or after it:
    # the page is drawn again around it. (The page is drawn once in a
    # render: a stream drawn again keeps what was put in it before.)
    socket =
      cond do
        socket.assigns.alone and socket.assigns.live_action not in [:turn, :picture, :side] ->
          items = Agents.view(socket.assigns.id).items
          socket |> assign(alone: false) |> tail(items, opening(items, at))

        is_binary(at) ->
          items = Agents.view(socket.assigns.id).items

          if Enum.any?(said(items), &(dom_id(&1) == at and &1.id in socket.assigns.held)),
            do: tail(socket, items, opening(items, at)),
            else: socket

        true ->
          socket
      end

    # A turn or a picture opened at its own address (`/agents/:id/turns/:item`,
    # where the item is any one in the turn; `/agents/:id/pictures/:sha`):
    # it, among what happened before and after.
    socket =
      assign(socket,
        look:
          case socket.assigns.live_action do
            :turn -> look(socket.assigns.id, {:turn, params["item"]})
            :picture -> look(socket.assigns.id, {:picture, params["sha"]})
            _ -> nil
          end
      )

    {:noreply, if(at, do: push_event(socket, "at", %{id: at}), else: socket)}
  end

  # A turn (a person's message and all that followed it, up to the next) or
  # a picture, at its own address: a page that shows it alone.
  defp look(id, {kind, key} = at) when is_binary(key) do
    slides =
      Agents.view(id).items
      |> Enum.reject(&(&1[:waiting] || &1[:gone]))
      |> Enum.chunk_while([], &turn_chunk/2, fn
        [] -> {:cont, []}
        turn -> {:cont, Enum.reverse(turn), []}
      end)
      |> Enum.flat_map(&slides/1)

    # The newest turn is the one still going while the agent works.
    newest = slides |> Enum.filter(&(&1.kind == :turn)) |> List.last()

    slide =
      Enum.find(slides, fn
        %{kind: :turn, keys: keys} -> kind == :turn and key in keys
        %{kind: :picture, sha: sha} -> kind == :picture and sha == key
      end)

    slide && %{at: at, here: slide.id, slides: [Map.put(slide, :newest, slide == newest)]}
  end

  defp look(_id, _at), do: nil

  defp turn_chunk(%{kind: :user} = item, []), do: {:cont, [item]}
  defp turn_chunk(%{kind: :user} = item, turn), do: {:cont, Enum.reverse(turn), [item]}
  defp turn_chunk(item, turn), do: {:cont, [item | turn]}

  defp slides([first | rest] = turn) do
    {sent, made} = if first.kind == :user, do: {[first], rest}, else: {[], turn}
    keys = Enum.map(turn, &key/1)

    pictures(sent) ++
      [%{kind: :turn, id: "t-" <> hd(keys), keys: keys, items: turn}] ++ pictures(made)
  end

  defp pictures(items) do
    for item <- items, image <- item[:images] || [] do
      %{kind: :picture, id: "p-" <> image.sha, sha: image.sha}
    end
  end

  defp key(item), do: String.replace_prefix(dom_id(item), "i-", "")

  defp slide_path(id, %{kind: :turn, keys: [key | _]}), do: ~p"/agents/#{id}/turns/#{key}"
  defp slide_path(id, %{kind: :picture, sha: sha}), do: ~p"/agents/#{id}/pictures/#{sha}"

  # The conversation moved while it is open: it is read again.
  defp look_changed(%{assigns: %{look: %{at: at} = look}} = socket),
    do: assign(socket, look: look(socket.assigns.id, at) || look)

  defp look_changed(socket), do: socket

  # A conversation opens on its end: only the latest items are drawn, which
  # is what is looked at and is quick however long the conversation is.
  # Scrolled up to, the piece before is drawn (`earlier`); scrolled back down
  # to, the piece after (`later`), `@tail` items at a time. The page is a
  # window that never holds more than `@window` items (a stack is one), so
  # what a piece adds at one end comes off the other: a phone kept every
  # item it had been scrolled past, and on a long conversation dropped
  # frames and grew hot (Brad, 2026-12-08: "treat DOM as a very scarce
  # resource... render what's coming and remove what's gone").
  #
  # `page` is what is on the page, top to bottom: the ids of its items and
  # stacks. `held` is every item that is not, above it or below it, so a
  # late change to one of those is not mistaken for something new; `earlier`
  # and `later` count them. While `later` is not 0 the page does not reach
  # the newest item, and what arrives is held too, not drawn after a gap.
  @tail 60
  @window 120

  defp tail(socket, items, from \\ nil, to \\ nil) do
    said = said(items)
    total = length(said)
    to = min(to || if(from, do: from + @tail, else: total), total)
    # Never more than the window, even where every step is drawn.
    from = (from || to - @tail) |> max(to - @window) |> max(0) |> min(to)
    {before, rest} = Enum.split(said, from)
    {shown, beyond} = Enum.split(rest, to - from)

    {shown, stacks, in_stack, last} = stacked(shown, socket)

    socket
    |> assign(
      earlier: from,
      later: length(beyond),
      held: MapSet.new(before ++ beyond, & &1.id),
      queued: Enum.filter(items, & &1[:waiting]),
      asks: Enum.filter(items, &open_ask?/1),
      page: Enum.map(shown, & &1.id),
      stacks: stacks,
      in_stack: in_stack,
      last: if(beyond == [], do: last)
    )
    |> stream(:items, shown, reset: true)
  end

  # The conversation, without the messages still waiting to be sent.
  defp said(items), do: Enum.reject(items, & &1[:waiting])

  # Come from one message's or command's own page (`ItemLive`, "View in
  # chat"): the conversation opens on it and marks it for a moment. Only
  # what an item's id in the page can be made of is let through, since it is
  # written into a style rule.
  defp at(%{"at" => item}) when is_binary(item),
    do: if(item =~ ~r/\A[A-Za-z0-9_-]+\z/, do: "i-" <> item)

  defp at(_params), do: nil

  # Where the page starts to show the item at an address: just before it,
  # unless the conversation's end already shows it.
  defp opening(_items, nil), do: nil

  defp opening(items, at) do
    said = said(items)

    case Enum.find_index(said, &(dom_id(&1) == at)) do
      index when is_integer(index) and index < length(said) - @tail -> max(index - 3, 0)
      _ -> nil
    end
  end

  # Where the page lies in the conversation: the index of its first item and
  # one past its last. Found by id, since the conversation the agent gives
  # is its latest few hundred items, which move on as it grows.
  defp bounds(%{assigns: %{page: []}} = socket, said) do
    at = min(socket.assigns.earlier, length(said))
    {at, at}
  end

  defp bounds(%{assigns: %{page: page, stacks: stacks}}, said) do
    first = page |> hd() |> sources(stacks) |> hd()
    last = page |> List.last() |> sources(stacks) |> List.last()
    from = Enum.find_index(said, &(&1.id == first)) || 0
    {from, (Enum.find_index(said, &(&1.id == last)) || length(said) - 1) + 1}
  end

  # The items one thing on the page stands for: a stack's steps, or itself.
  defp sources(id, stacks) do
    case stacks do
      %{^id => stack} -> Enum.map(stack.steps, & &1.id)
      _ -> [id]
    end
  end

  defp on_page?(socket, id),
    do: Map.has_key?(socket.assigns.in_stack, id) or id in socket.assigns.page

  # The stack the page ends on, if it does: where the next step goes.
  defp ending(page, stacks) do
    last = List.last(page)
    if is_map_key(stacks, last), do: last
  end

  # Over the window, things come off the page at one end, whole (a stack
  # with all its steps), and are held, counted on that side.
  defp trim(socket, side) do
    %{page: page, stacks: stacks, in_stack: in_stack, held: held} = socket.assigns
    over = length(page) - @window

    if over <= 0 do
      socket
    else
      {gone, kept} =
        case side do
          :top -> Enum.split(page, over)
          :bottom -> page |> Enum.split(-over) |> then(fn {kept, gone} -> {gone, kept} end)
        end

      ids = Enum.flat_map(gone, &sources(&1, stacks))

      gone
      |> Enum.reduce(socket, &stream_delete_by_dom_id(&2, :items, dom_id(%{id: &1})))
      |> assign(
        page: kept,
        stacks: Map.drop(stacks, gone),
        in_stack: Map.drop(in_stack, ids),
        held: MapSet.union(held, MapSet.new(ids))
      )
      |> then(fn socket ->
        case side do
          :top -> update(socket, :earlier, &(&1 + length(ids)))
          :bottom -> socket |> update(:later, &(&1 + length(ids))) |> assign(last: nil)
        end
      end)
    end
  end

  # Runs of steps are stacks (`Chat.Stack`), unless the owner chose to see
  # what every tool was given and gave back: then each step is drawn.
  defp stacked(items, socket) do
    if socket.assigns.open, do: {items, %{}, %{}, nil}, else: Stack.fold(items)
  end

  # One item onto the page. A step joins the stack it is in, or the one the
  # page ends on, or begins one; anything else is drawn as itself and ends
  # the run.
  defp show(socket, item, opts \\ []) do
    %{stacks: stacks, in_stack: in_stack, last: last, open: open} = socket.assigns

    cond do
      open or not Stack.stackable?(item) ->
        socket |> assign(last: nil) |> stream_insert(:items, item, opts) |> drawn(item.id)

      id = in_stack[item.id] || last ->
        stack = Stack.put(stacks[id], item)

        socket
        |> assign(stacks: Map.put(stacks, id, stack), in_stack: Map.put(in_stack, item.id, id))
        |> stream_insert(:items, stack)

      true ->
        stack = Stack.new(item)

        socket
        |> assign(
          stacks: Map.put(stacks, stack.id, stack),
          in_stack: Map.put(in_stack, item.id, stack.id),
          last: stack.id
        )
        |> stream_insert(:items, stack, at: -1)
        |> drawn(stack.id)
    end
  end

  # Something new at the end of the page: the oldest goes once it is over.
  defp drawn(socket, id) do
    if id in socket.assigns.page,
      do: socket,
      else: socket |> update(:page, &(&1 ++ [id])) |> trim(:top)
  end

  # A message that is waiting is not in the conversation yet: it is held over
  # the message box, and takes its place at the end when it is sent.
  defp arrive(item, socket) do
    queued = Enum.reject(socket.assigns.queued, &(&1.id == item.id))
    was? = length(queued) != length(socket.assigns.queued)

    cond do
      MapSet.member?(socket.assigns.held, item.id) ->
        socket

      item[:waiting] ->
        assign(socket, queued: Enum.sort_by([item | queued], & &1.n))

      item[:gone] ->
        assign(socket, queued: queued)

      # The page stops short of the end: what is new there is held below it.
      socket.assigns.later > 0 and (was? or not on_page?(socket, item.id)) ->
        socket
        |> assign(queued: queued, held: MapSet.put(socket.assigns.held, item.id))
        |> update(:later, &(&1 + 1))

      was? ->
        socket |> assign(queued: queued) |> show(item, at: -1)

      true ->
        show(socket, item)
    end
  end

  defp summary(socket, view) do
    assign(socket,
      agent: view.agent,
      status: view.status,
      meter: view.meter,
      models: view.models,
      model_now: view.model_now,
      effort_now: view[:effort_now],
      going: view.going,
      proposals: view[:proposals] || [],
      spent: view.spent,
      # A window left open says what its agent is doing in its tab.
      page_title: "#{view.agent.name} · #{view.status |> status_words() |> elem(0)}"
    )
    |> look()
  end

  # A background command that serves something says where in what it prints
  # (a dev server's "listening on http://localhost:3000"). While one is going
  # with no address found yet, the end of its output is asked for every few
  # seconds; found, it is a link beside the command.
  defp look(socket) do
    missing? =
      Enum.any?(
        socket.assigns.going,
        &(not &1.agent and not is_map_key(socket.assigns.links, &1.tool))
      )

    if connected?(socket) and missing? and socket.assigns.looking == nil,
      do: assign(socket, looking: Process.send_after(self(), :look, 3_000)),
      else: socket
  end

  defp address(text) do
    case Regex.run(
           ~r"https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?\]):(\d{2,5})(/[\x21-\x7E]*)?",
           text
         ) do
      [_, port] -> {port, "/"}
      [_, port, path] -> {port, path}
      _ -> nil
    end
  end

  # The same port on the machine this page was reached at: `localhost` in a
  # command's output means the agent's machine, not the reader's.
  defp link_to(origin, {port, path}) do
    case Loopyard.Ports.reach(LoopyardWeb.PortsLive.host(origin), port) do
      nil -> nil
      at -> at <> path
    end
  end

  # Where the agent's `localhost` is for the reader of this page, for the links
  # in what Claude writes (`Markdown.to_html/2`). Read on the machine itself,
  # `localhost` is already right.
  defp there(origin, ports) do
    host = LoopyardWeb.PortsLive.host(origin)
    if host in ["localhost", "127.0.0.1", "[::1]"], do: nil, else: {host, ports}
  end

  # --- from the agent ---

  @impl true
  def handle_info({:agent_items, _id, items}, socket),
    do: {:noreply, items |> Enum.reduce(socket, &arrive/2) |> asked(items) |> look_changed()}

  # A rewind took items away: the page is drawn again from the conversation
  # as it now is, on its end.
  def handle_info({:agent_rewound, id}, socket),
    do: {:noreply, socket |> assign(rewinding: nil) |> tail(Agents.view(id).items)}

  def handle_info({:agent_view, id}, socket) do
    case Agents.summary(id) do
      %{agent: _} = view -> {:noreply, summary(socket, view)}
      _ -> {:noreply, push_navigate(socket, to: ~p"/")}
    end
  end

  # What the Attach sheet kept for this person's next message.
  def handle_info({:attached, _id}, socket),
    do:
      {:noreply,
       assign(socket, attached: Loopyard.Attached.list(socket.assigns.id, socket.assigns[:me]))}

  def handle_info({:ports, :changed}, socket),
    do: {:noreply, assign(socket, ports: Ports.for_agent(socket.assigns.id))}

  def handle_info({:accounts, _}, socket),
    do: {:noreply, assign(socket, accounts: Accounts.list())}

  def handle_info(:look, socket) do
    socket = assign(socket, looking: nil)

    for task <- socket.assigns.going,
        not task.agent,
        not is_map_key(socket.assigns.links, task.tool),
        do: Agents.peek(socket.assigns.id, task.tool)

    {:noreply, look(socket)}
  end

  def handle_info({:task_output, tool, tail}, socket) when is_binary(tail) do
    case address(tail) do
      nil -> {:noreply, socket}
      found -> {:noreply, update(socket, :links, &Map.put(&1, tool, found))}
    end
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  # --- from the person ---

  @impl true
  def handle_event("validate", _params, socket), do: {:noreply, socket}

  # Whether every tool's input and output is shown without being asked for.
  # It is the owner's choice for every agent, so it is kept, and what is on
  # the page is drawn again with it.
  def handle_event("open_tools", %{"open" => open}, socket) do
    open = open == "true"
    Loopyard.Settings.put("open_tools", open)

    items = Agents.view(socket.assigns.id).items
    {from, to} = bounds(socket, said(items))

    {:noreply, socket |> assign(open: open) |> tail(items, from, to)}
  end

  # The piece before what is on the page, put above it; as much comes off
  # the bottom as the page is then over the window.
  def handle_event("earlier", _params, socket) do
    said = said(Agents.view(socket.assigns.id).items)
    {from, _to} = bounds(socket, said)
    piece = Enum.slice(said, max(from - @tail, 0), min(from, @tail))
    {shown, stacks, in_stack, _last} = stacked(piece, socket)

    socket =
      shown
      |> Enum.reverse()
      |> Enum.reduce(socket, &stream_insert(&2, :items, &1, at: 0))

    {:noreply,
     socket
     |> assign(
       earlier: from - length(piece),
       page: Enum.map(shown, & &1.id) ++ socket.assigns.page,
       held: Enum.reduce(piece, socket.assigns.held, &MapSet.delete(&2, &1.id)),
       stacks: Map.merge(socket.assigns.stacks, stacks),
       in_stack: Map.merge(socket.assigns.in_stack, in_stack)
     )
     |> trim(:bottom)}
  end

  # The piece after what is on the page, put below it, and as much off the
  # top. Once the page reaches the end it follows what arrives again.
  def handle_event("later", _params, socket) do
    said = said(Agents.view(socket.assigns.id).items)
    {_from, to} = bounds(socket, said)
    piece = Enum.slice(said, to, @tail)
    rest = max(length(said) - to - length(piece), 0)
    {shown, stacks, in_stack, _last} = stacked(piece, socket)
    socket = Enum.reduce(shown, socket, &stream_insert(&2, :items, &1, at: -1))
    page = socket.assigns.page ++ Enum.map(shown, & &1.id)
    stacks = Map.merge(socket.assigns.stacks, stacks)

    {:noreply,
     socket
     |> assign(
       later: rest,
       page: page,
       held: Enum.reduce(piece, socket.assigns.held, &MapSet.delete(&2, &1.id)),
       stacks: stacks,
       in_stack: Map.merge(socket.assigns.in_stack, in_stack),
       last: if(rest == 0, do: ending(page, stacks))
     )
     |> trim(:top)}
  end

  # The arrow to the latest, from a page that stops short of it: the page is
  # drawn again on the conversation's end.
  def handle_event("latest", _params, socket) do
    if socket.assigns.later > 0,
      do: {:noreply, tail(socket, Agents.view(socket.assigns.id).items)},
      else: {:noreply, socket}
  end

  def handle_event("drop_attached", %{"ref" => ref}, socket) do
    Loopyard.Attached.drop(socket.assigns.id, socket.assigns[:me], ref)
    {:noreply, socket}
  end

  def handle_event("drop_file", %{"ref" => ref}, socket),
    do: {:noreply, cancel_upload(socket, :files, ref)}

  # Sent with a file still on its way up (a busy machine, a slow link):
  # the message waits for it, with its words, and goes when it is up.
  # Consumed half up, the page fell over and took every file with it.
  def handle_event("send", %{"text" => text} = params, socket) do
    socket = drop_failed(socket) |> assign(stamp: params["stamp"])

    case uploaded_entries(socket, :files) do
      {_done, [_ | _]} -> {:noreply, assign(socket, send_waiting: text)}
      _ -> send_message(socket, text)
    end
  end

  def handle_event(event, %{"n" => n}, socket) when event in ["unsend", "send_now"] do
    case Integer.parse(n) do
      {n, ""} when event == "unsend" -> Agents.unsend(socket.assigns.id, n)
      {n, ""} -> Agents.send_now(socket.assigns.id, n)
      _ -> :ok
    end

    {:noreply, socket}
  end

  def handle_event("rewind", %{"n" => n}, socket) do
    rewind(socket, n)
  end

  # A rewind looked at: the message it goes back to is drawn again with the
  # question above it (`Chat.rewind_here`), and what would go turns grey;
  # the place is brought into view. One at a time.
  def handle_event("rewind_ask", %{"n" => n}, socket) do
    socket = unask_rewind(socket)
    items = Agents.view(socket.assigns.id).items
    id = "u:#{n}"

    case Enum.find_index(items, &(&1.id == id)) do
      nil ->
        {:noreply, socket}

      at ->
        start = Enum.at(items, at)

        ask =
          (Agents.rewind_scope(socket.assigns.id, n) ||
             %{yours: 1, theirs: 0, steps: 0, commands: 0, files: [], since: nil})
          |> Map.put(:working, socket.assigns.status.phase not in [:ready, :idle])

        {:noreply,
         socket
         |> assign(rewinding: id)
         |> stream_insert(:items, Map.put(start, :rewind_ask, ask))
         |> push_event("at", %{id: LoopyardWeb.Chat.dom_id(start)})}
    end
  end

  def handle_event("rewind_cancel", _params, socket),
    do: {:noreply, unask_rewind(socket)}

  def handle_event("interrupt", _params, socket),
    do: act(socket, Agents.interrupt(socket.assigns.id))

  def handle_event("stop", _params, socket),
    do: act(assign(socket, panel: false), Agents.stop(socket.assigns.id))

  def handle_event("panel", _params, socket), do: {:noreply, update(socket, :panel, &(not &1))}

  # One row of the settings is open at a time; pressing the open one shuts it.
  def handle_event("edit", %{"row" => row}, socket),
    do: {:noreply, update(socket, :editing, &if(&1 == row, do: nil, else: row))}

  def handle_event("answer", %{"id" => request_id, "answer" => answer}, socket)
      when answer in ["allow", "deny"],
      do:
        act(socket, Agents.answer(socket.assigns.id, request_id, String.to_existing_atom(answer)))

  def handle_event(
        "answer_question",
        %{"request_id" => request_id, "text" => texts} = params,
        socket
      ) do
    answers =
      for {index, question} <- texts, into: %{} do
        typed = String.trim(get_in(params, ["other", index]) || "")
        chosen = params |> get_in(["choice", index]) |> List.wrap() |> Enum.join(", ")
        {question, if(typed != "", do: typed, else: chosen)}
      end

    # What was answered goes; a question left blank is sent as left to
    # Claude. Refused (said under the button, where the eye is: a flash is
    # off screen with a phone's keys up) only when nothing was answered.
    if Enum.all?(answers, fn {_question, answer} -> answer == "" end) do
      {:noreply, blank_ask(socket, request_id)}
    else
      answers =
        Map.new(answers, fn
          {question, ""} -> {question, Loopyard.Claude.unanswered()}
          pair -> pair
        end)

      act(socket, Agents.answer(socket.assigns.id, request_id, {:answers, answers}))
    end
  end

  def handle_event("move", %{"to" => to, "mode" => mode}, socket) when mode in ["drain", "now"],
    do:
      act(
        assign(socket, panel: false, editing: nil),
        Agents.move(socket.assigns.id, to, String.to_existing_atom(mode))
      )

  def handle_event("model", %{"model" => model}, socket),
    do: act(assign(socket, editing: nil), Agents.set_model(socket.assigns.id, model))

  def handle_event("effort", %{"effort" => effort}, socket),
    do: act(assign(socket, editing: nil), Agents.set_effort(socket.assigns.id, effort))

  def handle_event("decide", %{"ref" => ref, "answer" => answer}, socket)
      when answer in ["yes", "no"],
      do: act(socket, Agents.decide(socket.assigns.id, ref, answer == "yes", socket.assigns[:me]))

  def handle_event("auto_approve", %{"auto" => auto}, socket),
    do:
      act(
        assign(socket, editing: nil),
        Agents.set_auto_approve(socket.assigns.id, auto == "true")
      )

  def handle_event("rename", params, socket),
    do: act(assign(socket, editing: nil), Agents.update(socket.assigns.id, params))

  # The token is shown once, here, and kept nowhere.
  def handle_event("watch_link", _params, socket) do
    case Agents.watch_link(socket.assigns.id) do
      {:ok, token} ->
        {:noreply, assign(socket, watch_url: "#{socket.assigns.origin}/watch/#{token}")}

      other ->
        act(socket, other)
    end
  end

  def handle_event("unwatch", %{"id" => link_id}, socket),
    do: act(assign(socket, watch_url: nil), Agents.unwatch(socket.assigns.id, link_id))

  def handle_event("archive", _params, socket) do
    Agents.archive(socket.assigns.id)
    {:noreply, push_navigate(socket, to: ~p"/")}
  end

  defp up(:files, _entry, %{assigns: %{send_waiting: text}} = socket) when is_binary(text) do
    socket = drop_failed(socket)

    case uploaded_entries(socket, :files) do
      {_done, []} -> send_message(assign(socket, send_waiting: nil), text)
      _ -> {:noreply, socket}
    end
  end

  defp up(:files, _entry, socket), do: {:noreply, socket}

  # A file that could not come up (too big, the link gone) is not waited for.
  defp drop_failed(socket) do
    Enum.reduce(socket.assigns.uploads.files.entries, socket, fn entry, socket ->
      if upload_errors(socket.assigns.uploads.files, entry) != [],
        do: cancel_upload(socket, :files, entry.ref),
        else: socket
    end)
  end

  defp send_message(socket, text) do
    # The names of the box's files this message takes: the page lets go of
    # those only. A file still coming up stays in the box for the next one.
    {names, fitted} =
      socket
      |> consume_uploaded_entries(:files, fn %{path: path}, entry ->
        {:ok,
         {entry.client_name, Loopyard.Attachments.fit(path, entry.client_type, entry.client_name)}}
      end)
      |> Enum.unzip()

    fitted =
      fitted ++
        Loopyard.Attached.take(
          socket.assigns.id,
          socket.assigns[:me],
          &Loopyard.Attachments.fit/3
        )

    lost = for {:error, why} <- fitted, do: why
    files = for {:ok, file} <- fitted, do: file
    text = String.trim(text)

    # A file Claude cannot take is said, by name; the rest still goes.
    socket = if lost == [], do: socket, else: put_flash(socket, :error, Enum.join(lost, " "))

    if text == "" and files == [] do
      {:noreply, socket}
    else
      # What is sent is seen arrive: a page that stops short of the end is
      # drawn on it first.
      socket =
        if socket.assigns.later > 0,
          do: tail(socket, Agents.view(socket.assigns.id).items),
          else: socket

      stamp =
        if is_binary(socket.assigns[:stamp]) and socket.assigns.stamp != "",
          do: socket.assigns.stamp

      Agents.send_message(socket.assigns.id, text, files, socket.assigns.me, stamp)
      {:noreply, push_event(socket, "sent", %{files: names})}
    end
  end

  # The message a rewind was asked at, drawn again as itself.
  defp unask_rewind(%{assigns: %{rewinding: id}} = socket) when is_binary(id) do
    socket = assign(socket, rewinding: nil)

    case Enum.find(Agents.view(socket.assigns.id).items, &(&1.id == id)) do
      nil -> socket
      item -> stream_insert(socket, :items, item)
    end
  end

  defp unask_rewind(socket), do: socket

  defp rewind(socket, n) do
    case Integer.parse("#{n}") do
      {n, ""} -> act(assign(socket, rewinding: nil), Agents.rewind(socket.assigns.id, n))
      _ -> {:noreply, socket}
    end
  end

  defp act(socket, :ok), do: {:noreply, socket}
  defp act(socket, {:error, text}), do: {:noreply, put_flash(socket, :error, text)}
  defp act(socket, _other), do: {:noreply, socket}

  # --- wording ---

  defp account(accounts, id), do: Enum.find(accounts, &(&1.id == id))

  defp upload_error(:too_large), do: "That file is larger than 80 MB."
  defp upload_error(:too_many_files), do: "Ten files at most."
  defp upload_error(_), do: "That file could not be attached."

  # What the person attached that is kept on the agent's machine.
  defp files_word(id) do
    case Loopyard.Uploads.list(id) do
      [] -> "None kept"
      files -> "#{length(files)}, #{size(Enum.sum(Enum.map(files, &(&1["bytes"] || 0))))}"
    end
  end

  @impl true
  # The right column as a page of its own: what the agent page's column
  # shows, and nothing else, for the app's split to stand beside it.
  def render(%{live_action: :side} = assigns) do
    ~H"""
    <meta name="shell:title" content={@agent.name} />
    <div class="page-shade h-page overflow-y-auto overscroll-contain bg-brand-paper-shade safe-area-top dark:bg-brand-ink-raised">
      <.about
        at="side"
        pane
        socket={@socket}
        id={@id}
        agent={@agent}
        accounts={@accounts}
        status={@status}
        models={@models}
        model_now={@model_now}
        effort_now={@effort_now}
        going={@going}
        spent={@spent}
        links={@links}
        ports={@ports}
        origin={@origin}
        watch_url={@watch_url}
        open={@open}
        editing={@editing}
      />
    </div>
    """
  end

  def render(assigns) do
    ~H"""
    <%!-- The native app's bar says the agent's name alone; its state is in
    the column of agents and the right column. The window's title (a
    browser tab's) keeps both. --%>
    <meta name="shell:title" content={@agent.name} />
    <.focus
      socket={@live_action != :chat && !@alone && @socket}
      panes={assigns[:panes] == true}
      me={assigns[:me]}
      current={@id}
      add_label="New agent"
      present={@live_action in [:turn, :picture] && "sheet"}
      side_pane={~p"/agents/#{@id}/side"}
      drop={!@alone && @uploads.files.ref}
      back={
        cond do
          @live_action == :chat -> ~p"/agents/#{@id}"
          @in_app -> ~p"/agents"
          # In a browser the agents are where it starts (`/`).
          true -> ~p"/"
        end
      }
      back_label={if @live_action == :chat, do: "Open in Loopyard", else: "Agents"}
      title={if @live_action in [:turn, :picture], do: "What happened", else: @agent.name}
      facts={@live_action not in [:turn, :picture] && elem(status_words(@status), 0)}
      flash={@flash}
    >
      <:mark :if={@live_action not in [:turn, :picture]}>
        <% {word, tone} = status_words(@status) %>
        <.agent_mark tone={tone} label={word} />
      </:mark>
      <:action>
        <%!-- On a wide screen what this opens is the right column, always there;
        the chat alone has no right column, so it is always here. --%>
        <%!-- In the native app its bar's button (`data-shell-item`): the gear, then Done. --%>
        <%!-- A picture's is to share it. The page's own stands in the bar over
        the picture; this one is the app's. --%>
        <%!-- The app's window for a turn or a picture has no buttons in the
        page: these are its toolbar's, and a press on one clicks it here.
        Share what is in view, and open it in the browser (app.js). --%>
        <button
          :if={@alone}
          type="button"
          hidden
          data-look-do="share"
          data-shell-item="share"
          data-shell-icon="square.and.arrow.up"
          data-shell-label="Share"
          data-shell-toolbar
        ></button>
        <button
          :if={@alone}
          type="button"
          hidden
          data-look-do="browser"
          data-shell-item="browser"
          data-shell-icon="safari"
          data-shell-label="Open in browser"
          data-shell-toolbar
        ></button>
        <button
          :if={@live_action not in [:turn, :picture]}
          type="button"
          id="settings-open"
          phx-click="panel"
          data-shell-item="action"
          data-shell-icon={!@panel && "gear"}
          data-shell-label={if @panel, do: "Done", else: "Agent settings"}
          aria-expanded={to_string(@panel)}
          aria-controls="panel"
          class="focus-ring tap-target inline-flex min-h-11 min-w-8 items-center justify-end text-lead"
          aria-label={if @panel, do: "Back to the conversation", else: "Agent settings"}
        >
          <.gear_icon :if={!@panel} class="h-6 w-6" />
          <span :if={@panel} class={["text-body", tone_class(:live)]}>Done</span>
        </button>
      </:action>
      <%!-- On a small screen the agent's settings take the screen over; on a
      wide one they are the right column, always there. --%>
      <:cover :if={@panel}>
        <div id="panel" class="mx-auto max-w-3xl">
          <%!-- On a wide screen the bar with its Done is not there (the right
          column says what it would), so the way back is here. --%>
          <div class="flex items-center gap-3 px-6 pt-6 md:px-9">
            <h2 class="min-w-0 flex-1 text-title font-semibold">Agent settings</h2>
            <span class="hidden xl:block">
              <.button id="settings-done" phx-click="panel">Done</.button>
            </span>
          </div>
          <.about
            at="panel"
            lone={@live_action == :chat}
            id={@id}
            agent={@agent}
            accounts={@accounts}
            status={@status}
            models={@models}
            model_now={@model_now}
            effort_now={@effort_now}
            going={@going}
            spent={@spent}
            links={@links}
            ports={@ports}
            origin={@origin}
            watch_url={@watch_url}
            open={@open}
            editing={@editing}
          />
        </div>
      </:cover>
      <:detail :if={@look}>
        <%!-- In the app this is a sheet, whose bar names it and closes it. --%>
        <div
          :if={not @alone}
          data-shell-chrome="detail"
          class="flex h-14 flex-none items-center pl-5 pr-2"
        >
          <h2 class="min-w-0 flex-1 truncate text-body font-semibold">What happened</h2>
          <.share
            :if={@live_action == :picture}
            id="share-picture"
            agent={@id}
            sha={elem(@look.at, 1)}
          />
          <.link
            id="close-turn"
            patch={~p"/agents/#{@id}"}
            data-shell="dismiss"
            aria-label="Close"
            title="Close"
            class={[
              "focus-ring inline-flex h-11 w-11 flex-none items-center justify-center rounded-lg",
              hover_class()
            ]}
          >
            <.line_icon name={:cross} class="h-6 w-6" weight="1.7" />
          </.link>
        </div>
        <div id="look" class="flex min-h-0 flex-1 flex-col">
          <section
            :for={slide <- @look.slides}
            id={slide.id}
            data-slide={slide.kind}
            phx-hook={slide.kind == :turn && "Tail"}
            data-live={
              slide.kind == :turn && slide.newest && @status[:phase] in [:working, :starting]
            }
            class="min-h-0 w-full flex-1 overflow-y-auto overscroll-y-contain"
          >
            <%!-- A page of its own, at an address that stays: shared as a
            link, or opened in the browser. --%>
            <.link_to_share
              id={"share-" <> slide.id}
              url={@origin <> slide_path(@id, slide)}
              app={@alone}
              picture={slide.kind == :picture && ~p"/agents/#{@id}/artifacts/#{slide.sha}"}
            />
            <%!-- A picture alone, to look at: pinched larger and dragged about
            (`data-zoom`). Its size is its layout, so moving over it is the
            browser's own scrolling. --%>
            <div
              :if={slide.kind == :picture}
              data-zoom
              class="flex h-full touch-pan-x touch-pan-y overflow-auto p-3"
            >
              <img
                src={~p"/agents/#{@id}/artifacts/#{slide.sha}"}
                alt="Image from the conversation"
                class="m-auto max-h-full max-w-full rounded-lg object-contain ring-1 ring-black/10 dark:ring-white/10"
              />
            </div>
            <%!-- Every step, drawn as itself. Ids differ from the conversation's,
            which holds the same items stacked. --%>
            <div
              :if={slide.kind == :turn}
              id={slide.id == @look.here && "turn"}
              class={[
                "mx-auto w-full max-w-3xl space-y-4 px-5 pb-6",
                if(@alone, do: "pt-4", else: "pt-1")
              ]}
            >
              <div :for={item <- slide.items} id={"turn-" <> dom_id(item)} data-kind={item.kind}>
                <.item
                  item={item}
                  base={~p"/agents/#{@id}"}
                  accounts={@accounts}
                  there={there(@origin, @ports)}
                  pictures={@pictures}
                  at={~p"/agents/#{@id}/items/#{key(item)}"}
                  scope="turn"
                />
              </div>
            </div>
          </section>
        </div>
      </:detail>
      <:side :if={@live_action != :chat and not @alone}>
        <.about
          at="side"
          socket={@socket}
          id={@id}
          agent={@agent}
          accounts={@accounts}
          status={@status}
          models={@models}
          model_now={@model_now}
          effort_now={@effort_now}
          going={@going}
          spent={@spent}
          links={@links}
          ports={@ports}
          origin={@origin}
          watch_url={@watch_url}
          open={@open}
          editing={@editing}
        />
      </:side>
      <style :if={@at}>
        #<%= @at %> { outline: 2px solid transparent; outline-offset: 6px; border-radius: 12px; animation: at-flash 2.4s ease-out; }
      </style>
      <%!-- Reaching the top asks for the piece before (the Scroll hook presses
      this, and keeps the place); it can be pressed as well. --%>
      <.more :if={@earlier > 0 and not @alone} id="earlier" count={@earlier} way="earlier" />
      <.items
        id="items"
        items={@streams.items}
        base={~p"/agents/#{@id}"}
        link
        step="window"
        pictures={@pictures}
        accounts={@accounts}
        open={@open}
        there={there(@origin, @ports)}
      >
        Nothing yet. Claude starts in <span class="literal">{Agents.full_folder(@agent)}</span>
        when you send the first message.
      </.items>
      <%!-- The page stops short of the end: reaching the bottom asks for the
      piece after (the Scroll hook presses this); the arrow to the latest
      goes to the end itself. --%>
      <.more :if={@later > 0 and not @alone} id="later" count={@later} way="later" />
      <.waiting
        :if={
          @queued != [] or @status.phase == :working or @going != [] or
            Enum.any?(@status[:activity] || [], &(&1 > 0))
        }
        queued={@queued}
        working={@status.phase == :working}
        doing={@status[:doing]}
        since={@status[:since]}
        tokens_k={@status[:tokens_k] || 0}
        activity={@status[:activity] || []}
        going={@going}
        account={(a = @agent && account(@accounts, @agent.account_id)) && a.name}
      />
      <%!-- The app's window for a turn or a picture shows only that: no box to
      write in, so dictation stays with the window that has one. --%>
      <:foot :if={not @alone}>
        <.asks :if={assigns[:asks] not in [nil, []] and not @alone} asks={@asks} id={@id} />
        <%!-- What Claude waits on the person to allow takes the box's place
        until it is answered: Claude is paused on it, and nothing else here
        moves it on. The draft stays in the box, hidden. --%>
        <.proposals :if={assigns[:proposals] not in [nil, []]} proposals={@proposals} />
        <form
          id="composer"
          phx-hook="Composer"
          phx-change="validate"
          phx-submit="send"
          data-agent={@id}
          class={["pb-box", assigns[:proposals] not in [nil, []] && "hidden"]}
        >
          <%!-- The stamp a send goes with (app.js): sent again after a reload,
          the same message goes once. --%>
          <input type="hidden" name="stamp" value="" data-stamp />
          <div class="relative mx-auto max-w-3xl px-4 md:px-6">
            <p
              :for={error <- upload_errors(@uploads.files)}
              class={["pt-2 text-meta", tone_class(:bad)]}
            >
              {upload_error(error)}
            </p>
            <%!-- The box is a card of its own: what is typed on top, and under it
            the paperclip at one end and Send at the other. Send is a grey arrow, as plain
            as the paperclip, while there is nothing to send and filled once there is (the box's own
            `:placeholder-shown`, so no script is asked). Images can be dropped
            anywhere in the conversation (see `focus`); this box alone lights up
            while one is held over it. --%>
            <%!-- Its own corners, rounder than a card's: `card_class` would
            bring its smaller radius with it. It sits under the conversation,
            not over it (`focus`), solid, with a shadow. On a wide page it
            stands out past the conversation's edges; on a phone it keeps the
            text's own edge, the same distance from each side as from the bottom. --%>
            <div
              data-dropbox
              data-files={@uploads.files.entries != [] or @attached != []}
              class="group relative mb-2 rounded-4xl bg-white md:-mx-4 p-2.5 shadow-[0_6px_14px_-6px_rgb(0_0_0/0.18)] ring-1 ring-black/10 focus-within:ring-brand-iris/50 dark:bg-brand-ink-raised dark:shadow-[0_6px_14px_-6px_rgb(0_0_0/0.6)] dark:ring-white/10"
            >
              <%!-- The files going with this message, inside the box over
              what is typed. A press on one shows it whole (a web popover:
              light-dismissed, no script); × takes it out. --%>
              <div
                :if={@uploads.files.entries != [] or @attached != []}
                id="composer-files"
                class="flex flex-wrap gap-2 px-1.5 pb-1 pt-1.5"
              >
                <%!-- From the Attach sheet, waiting for this message. --%>
                <div :for={file <- @attached} class="relative min-w-0 max-w-full" data-attachment>
                  <.file_chip name={file.name} />
                  <.unattach event="drop_attached" ref={file.ref} name={file.name} />
                </div>
                <div
                  :for={entry <- @uploads.files.entries}
                  class="relative min-w-0 max-w-full"
                  data-upload-entry
                  data-attachment
                >
                  <button
                    type="button"
                    popovertarget={"see-" <> entry.ref}
                    title={entry.client_name}
                    class="focus-ring block max-w-full rounded-lg"
                  >
                    <.live_img_preview
                      :if={String.starts_with?(entry.client_type || "", "image/")}
                      entry={entry}
                      class="h-14 w-14 rounded-lg object-cover ring-1 ring-black/10 dark:ring-white/15"
                    />
                    <.file_chip
                      :if={not String.starts_with?(entry.client_type || "", "image/")}
                      name={entry.client_name}
                    />
                  </button>
                  <div id={"see-" <> entry.ref} popover class="file-look">
                    <.live_img_preview
                      :if={String.starts_with?(entry.client_type || "", "image/")}
                      entry={entry}
                      id={"see-img-" <> entry.ref}
                      class="block max-h-[80vh] max-w-full rounded-xl object-contain"
                    />
                    <p class="truncate pt-2 text-meta">
                      {entry.client_name}
                      <span class={quiet_class()}>· {LoopyardWeb.UI.Words.size(entry.client_size)}</span>
                    </p>
                  </div>
                  <.unattach event="drop_file" ref={entry.ref} name={entry.client_name} />
                  <p
                    :for={error <- upload_errors(@uploads.files, entry)}
                    class={["text-meta", tone_class(:bad)]}
                  >
                    {upload_error(error)}
                  </p>
                </div>
              </div>
              <%!-- The box's top padding is the text's own, so a long message
              scrolls up under the box's edge and is cut off by it. --%>
              <div id="composer-box" phx-update="ignore" class="-mt-2.5">
                <textarea
                  name="text"
                  rows="1"
                  placeholder="Message"
                  aria-label="Message"
                  enterkeyhint="send"
                  class="block max-h-64 min-h-11 w-full resize-none rounded-t-[1.6rem] border-0 bg-transparent px-2.5 pt-5 pb-2.5 text-lead leading-6 outline-none focus:outline-none focus:ring-0"
                ></textarea>
                <%!-- Shown by the Composer hook while a send waits for the connection. --%>
                <p data-owed hidden class={["px-2.5 pb-1 text-meta", tone_class(:warn)]}>
                  Not connected. This sends itself when the page is back; type to take it back.
                </p>
                <%!-- What dictation has to say when it cannot hear (Composer hook). --%>
                <p
                  data-dictation-said
                  hidden
                  role="status"
                  class={["px-2.5 pb-1 text-meta", tone_class(:warn)]}
                >
                </p>
                <%!-- In a browser on a Mac, an iPhone or an iPad: dictation is the
                app's, and the crossed-out microphone opens this page there
                (dictation.js). This line is where to get it, should nothing open. --%>
                <p
                  data-dictation-app
                  hidden
                  role="status"
                  class="px-2.5 pb-1 text-meta text-neutral-500 dark:text-neutral-400"
                >
                  Opening the Loopyard app, where you can dictate.
                  <a
                    href="https://loopyard.ai/features/dictation"
                    target="_blank"
                    rel="noopener"
                    class="underline underline-offset-2 hover:text-neutral-900 dark:hover:text-neutral-100"
                  >Don't have it? Get the app</a>
                </p>
              </div>
              <%!-- Files, the model, the microphone and Send: shown on a
              phone too, used or not (app.css). --%>
              <div data-box-tools class="flex items-center justify-between">
                <%!-- A native sheet in a phone-width window; in a wide one (a
                Mac, an iPad) the menu over the box and the system's file
                panel, as in a browser. --%>
                <a
                  :if={@app}
                  href={~p"/agents/#{@id}/attach"}
                  data-shell="sheet"
                  class={[round_class(:plain), "md:!hidden"]}
                  title="Attach files"
                >
                  <.line_icon name={:plus} class="h-5 w-5" weight="2" />
                  <span class="sr-only">Attach files</span>
                </a>
                <%!-- + is the page's own file input: a click opens the
                system's chooser (on a phone, its Photo Library / Take Photo /
                Choose File menu). Files can be pasted or dropped as well. --%>
                <label
                  id="attach"
                  class={[round_class(:plain), "cursor-pointer", @app && "max-md:!hidden"]}
                  title="Attach files, or drop them here"
                >
                  <.line_icon name={:plus} class="h-5 w-5" weight="2" />
                  <span class="sr-only">Attach files</span>
                  <.live_file_input upload={@uploads.files} class="sr-only" />
                </label>
                <.using_menu
                  :if={@live_action != :chat}
                  app={@app}
                  id={@id}
                  models={@models}
                  agent={@agent}
                  model_now={@model_now}
                  effort_now={@effort_now}
                />
                <div class="ml-auto flex items-center gap-1">
                  <%!-- Speech to text, shown by the Composer hook where an engine
                can hear (dictation.js: today the app's, on the device). The hook
                keeps its state on it, so LiveView leaves it alone. --%>
                  <span id="mic-slot" phx-update="ignore" class="mic-combo">
                    <button
                      type="button"
                      data-mic
                      data-state="idle"
                      data-label-start="Dictate"
                      data-label-stop="Stop dictating"
                      data-label-app="Dictate in the Loopyard app"
                      aria-label="Dictate"
                      aria-pressed="false"
                      hidden
                      class={[round_class(:plain), "mic relative"]}
                    >
                      <span data-mic-ring aria-hidden="true"></span>
                      <svg
                        class="relative h-5 w-5"
                        viewBox="0 0 24 24"
                        fill="none"
                        stroke="currentColor"
                        stroke-width="2"
                        stroke-linecap="round"
                        stroke-linejoin="round"
                        aria-hidden="true"
                      >
                        <rect x="9" y="3" width="6" height="11" rx="3" />
                        <path d="M5.5 11a6.5 6.5 0 0 0 13 0M12 17.5V21" />
                        <path data-mic-slash d="M3.5 3.5l17 17" />
                      </svg>
                    </button>
                    <%!-- Which microphone hears (mic_picker.js): shown where the
                  app can say, and there is more than one to choose from. Then
                  the two are one control, a pill: the microphone at its head,
                  the choice at its tail (`.mic-combo`). --%>
                    <button
                      type="button"
                      data-mic-pick
                      aria-label="Choose microphone"
                      aria-haspopup="menu"
                      aria-expanded="false"
                      title="Choose microphone"
                      hidden
                      class={["mic-pick", quiet_class()]}
                    >
                      <.line_icon name={:down} class="h-3.5 w-3.5" weight="2" />
                    </button>
                  </span>
                  <button
                    type="submit"
                    aria-label="Send"
                    data-shell-feedback
                    title="Send (Enter)"
                    class={[
                      round_class(:go),
                      (@uploads.files.entries == [] and @attached == []) &&
                        "group-has-[textarea:placeholder-shown]:bg-transparent group-has-[textarea:placeholder-shown]:text-neutral-500 dark:group-has-[textarea:placeholder-shown]:text-neutral-400"
                    ]}
                  >
                    <svg
                      class="h-5 w-5"
                      viewBox="0 0 24 24"
                      fill="none"
                      stroke="currentColor"
                      stroke-width="2.4"
                      stroke-linecap="round"
                      stroke-linejoin="round"
                      aria-hidden="true"
                    >
                      <path d="M12 19V5M5.5 11.5 12 5l6.5 6.5" />
                    </svg>
                  </button>
                  <%!-- Away from the end with the box not in use, Send's place is
                  the way back to the latest (app.css; the Scroll hook takes the
                  press). The microphone stays, so dictation starts from anywhere. --%>
                  <button
                    type="button"
                    data-bottom
                    data-box-down
                    aria-label="Go to the latest"
                    title="Go to the latest"
                    class={[
                      round_class(:ink),
                      "gap-1.5"
                    ]}
                  >
                    <%!-- Something new came in below while the reader was away
                    (the Scroll hook marks it): the button says so. --%>
                    <span data-fresh-label class="text-meta font-semibold">New</span>
                    <svg
                      class="h-5 w-5"
                      viewBox="0 0 24 24"
                      fill="none"
                      stroke="currentColor"
                      stroke-width="2.4"
                      stroke-linecap="round"
                      stroke-linejoin="round"
                      aria-hidden="true"
                    >
                      <path d="M12 5v14M5.5 12.5 12 19l6.5-6.5" />
                    </svg>
                  </button>
                </div>
              </div>
            </div>
          </div>
        </form>
      </:foot>
    </.focus>
    """
  end

  # What Claude is waiting on a person for, kept apart from where it stands
  # in the conversation: the work of sub-agents and background commands goes
  # on under an open question and carries it up out of sight, so each is
  # also held over the message box until it is answered.
  defp blank_ask(socket, request_id) do
    case Enum.find(socket.assigns[:asks] || [], &(&1[:request_id] == request_id)) do
      nil -> socket
      item -> stream_insert(socket, :items, Map.put(item, :blank, true))
    end
  end

  defp open_ask?(item), do: item[:kind] in [:question, :permission] and item[:status] == :open

  defp asked(socket, items) do
    Enum.reduce(items, socket, fn
      %{kind: kind, id: id} = item, socket when kind in [:question, :permission] ->
        rest = Enum.reject(socket.assigns[:asks] || [], &(&1.id == id))
        assign(socket, asks: if(open_ask?(item), do: rest ++ [item], else: rest))

      _other, socket ->
        socket
    end)
  end

  attr :proposals, :list, required: true

  # The message box becomes the decision bar while Claude waits on the
  # person (`Loopyard.Actions`): the same place and shape, in the orange of
  # waiting on them, and nothing to do here but answer. The oldest first;
  # answered, it goes into the conversation as what was decided.
  defp proposals(assigns) do
    ~H"""
    <section id="proposals" aria-label="Decide" class="pb-box">
      <div class="relative mx-auto max-w-3xl px-4 md:px-6">
        <%!-- The box's own shape and place (`data-dropbox`'s corners, edge and
        shadow), its edge lit flame (app.css `[data-decide]`): blocked on a
        person. Words where the typing goes, answers where the box's
        buttons are: Not now on the left, Approve where Send is. --%>
        <div
          :for={p <- Enum.take(@proposals, 1)}
          id={"proposal-" <> p.ref}
          data-proposal
          data-decide
          role="alertdialog"
          aria-labelledby={"proposal-title-" <> p.ref}
          class="relative mb-2 rounded-4xl bg-white p-2.5 md:-mx-4 dark:bg-brand-ink-raised"
        >
          <div class="px-3 pb-3 pt-2.5">
            <p class={["text-meta", tone_class(:ask)]}>
              <span class="font-semibold">
                {if p.routine, do: "Claude asks", else: "Needs your approval"}
              </span>
              <span :if={length(@proposals) > 1}>· 1 of {length(@proposals)}</span>
            </p>
            <p id={"proposal-title-" <> p.ref} class="pt-1 text-title font-semibold">{p.title}</p>
            <dl :if={p.rows != []} class="space-y-1 pt-3 text-lead">
              <div :for={{label, from, to} <- p.rows} class="flex flex-wrap items-baseline gap-x-3">
                <dt class={["text-meta", quiet_class()]}>{label}</dt>
                <dd class="min-w-0">
                  <span class={["line-through decoration-1", quiet_class()]}>{from}</span>
                  <span aria-hidden="true" class={["px-1", tone_class(:ask)]}>→</span>
                  <span class="sr-only">becomes</span>
                  <span class="font-semibold">{to}</span>
                </dd>
              </div>
            </dl>
            <p :if={p.why} class={["pt-2 text-body", quiet_class()]}>{p.why}</p>
          </div>
          <div class="flex items-center justify-between gap-3">
            <button
              type="button"
              phx-click="decide"
              phx-value-ref={p.ref}
              phx-value-answer="no"
              class={[
                "focus-ring inline-flex h-11 items-center rounded-full px-4 text-body",
                quiet_class(),
                hover_class()
              ]}
            >
              Not now
            </button>
            <button
              type="button"
              phx-click="decide"
              phx-value-ref={p.ref}
              phx-value-answer="yes"
              data-shell-feedback
              class="focus-ring inline-flex h-11 items-center gap-2 rounded-full bg-brand-flame px-6 text-body font-semibold text-white hover:brightness-110 dark:bg-brand-flame-bright dark:text-brand-ink"
            >
              <.line_icon name={:check} class="h-5 w-5" weight="2.5" /> Approve
            </button>
          </div>
        </div>
      </div>
    </section>
    """
  end

  attr :asks, :list, required: true
  attr :id, :string, required: true

  # What Claude is waiting on a person for, held over the message box however
  # far the conversation has moved on: a permission is answered here; a
  # question leads to its card, where its choices are.
  defp asks(assigns) do
    ~H"""
    <section
      id="asks"
      phx-hook="Asks"
      aria-label="Waiting on you"
      class="mx-auto w-full max-w-3xl space-y-2 px-4 pb-2 md:px-6"
    >
      <div
        :for={ask <- @asks}
        id={"pin-" <> dom_id(ask)}
        data-ask={dom_id(ask)}
        class="rounded-xl bg-brand-paper shadow-md dark:bg-brand-ink"
      >
        <div class={[
          ask_class(),
          "flex items-center gap-3 !px-4 !py-2.5 sm:!py-3",
          ask.kind == :permission && "flex-wrap gap-y-2"
        ]}>
          <%!-- One row: on a phone the question is one line, the keys and
          the conversation need the room. Allow and Deny stand under it. --%>
          <p class={[
            "min-w-0 flex-1 text-meta",
            ask.kind == :permission && "max-sm:basis-full"
          ]}>
            <span class={["block font-semibold", tone_class(:ask)]}>Waiting on you</span>
            <span class="line-clamp-1 sm:line-clamp-2">{ask_line(ask)}</span>
          </p>
          <span class="flex flex-none gap-2">
            <%!-- A hand-off is decided where every word of it shows: its
            card, which Show leads to. --%>
            <.button
              :if={ask.kind == :permission and !handoff?(ask)}
              kind={:primary}
              phx-click="answer"
              phx-value-id={ask.request_id}
              phx-value-answer="allow"
            >
              Allow
            </.button>
            <.button
              :if={ask.kind == :permission and !handoff?(ask)}
              phx-click="answer"
              phx-value-id={ask.request_id}
              phx-value-answer="deny"
            >
              Deny
            </.button>
            <%!-- To its card in the conversation (`?at=` takes the item's
            key, without the page's `i-`). --%>
            <.link patch={~p"/agents/#{@id}?at=#{key(ask)}"} class={button_class()}>
              {if ask.kind == :question, do: "Answer", else: "Show"}
            </.link>
          </span>
        </div>
      </div>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :count, :integer, required: true
  attr :way, :string, required: true, doc: "\"earlier\" or \"later\""

  # Where the page stops short of the conversation: a quiet line across it,
  # what is past it in the middle. It loads by itself as it comes near (the
  # Scroll hook presses it), so it is mostly passed by: no button's fill,
  # only a tint when pointed at.
  defp more(assigns) do
    ~H"""
    <button
      id={@id}
      type="button"
      phx-click={@way}
      data-earlier={@way == "earlier"}
      data-later={@way == "later"}
      class={[
        "focus-ring group flex w-full items-center gap-3 rounded-full py-2 text-meta",
        quiet_class(),
        if(@way == "earlier", do: "mb-4", else: "mt-4")
      ]}
    >
      <span class="h-px flex-1 bg-black/10 dark:bg-white/10" aria-hidden="true"></span>
      <span class="flex items-center gap-1.5 rounded-full px-3 py-1 transition-colors group-hover:bg-black/5 group-hover:text-neutral-900 dark:group-hover:bg-white/10 dark:group-hover:text-neutral-100">
        <.line_icon name={if @way == "earlier", do: :up, else: :down} class="h-3.5 w-3.5" weight="2" />
        {@count} {@way}
      </span>
      <span class="h-px flex-1 bg-black/10 dark:bg-white/10" aria-hidden="true"></span>
    </button>
    """
  end

  # Ten bars on a scale of at least six steps a minute, so a slow minute
  # stays short; a turn just begun shows its one bar.
  defp working_bars(steps) do
    steps = if steps == [], do: List.duplicate(0, 10), else: steps
    top = max(Enum.max(steps), 6)
    Enum.map(steps, &max(min(&1, top) / top, 0.08))
  end

  defp handoff?(ask), do: ask[:tool] == "SendMessage"

  defp ask_line(%{kind: :permission, tool: "SendMessage"} = ask),
    do: "Claude wants to send a message to #{LoopyardWeb.Chat.handoff_to(ask)}"

  defp ask_line(%{kind: :permission} = ask),
    do:
      "Claude wants to use #{ask.tool}" <>
        if(ask[:description], do: ": #{ask.description}", else: "")

  defp ask_line(%{questions: [%{"question" => text} | rest]}),
    do: text <> if(rest != [], do: " (and #{length(rest)} more)", else: "")

  defp ask_line(_ask), do: "Claude has a question"

  attr :event, :string, required: true
  attr :ref, :string, required: true
  attr :name, :string, required: true, doc: "the file's name, for its label"

  # Taking a file back off the message: a round ✕ on the attachment's
  # corner, standing out of it so it reads as the attachment's own, drawn
  # large enough to see and with a finger's reach on a phone. The file goes
  # from the box at the press: on a slow link the server's word comes only
  # after the piece of the file already on its way, seconds later, and the
  # ✕ looked like it did nothing.
  defp unattach(assigns) do
    ~H"""
    <button
      type="button"
      phx-click={
        JS.push(@event, value: %{ref: @ref})
        |> JS.hide(to: {:closest, "[data-attachment]"})
      }
      data-drop-name={@name}
      class="focus-ring tap-target absolute -right-2 -top-2 flex h-6 w-6 items-center justify-center rounded-full bg-neutral-800 text-white shadow ring-2 ring-white dark:bg-neutral-200 dark:text-neutral-900 dark:ring-brand-ink"
      aria-label={"Remove " <> @name}
      title="Remove"
    >
      <svg
        class="h-3 w-3"
        viewBox="0 0 12 12"
        fill="none"
        stroke="currentColor"
        stroke-width="1.8"
        stroke-linecap="round"
        aria-hidden="true"
      >
        <path d="M3 3l6 6M9 3l-6 6" />
      </svg>
    </button>
    """
  end

  attr :queued, :list, required: true
  attr :working, :boolean, required: true
  attr :doing, :any, default: nil, doc: "Claude's latest step, in a few words"
  attr :since, :any, default: nil, doc: "when the turn began, ms"
  attr :tokens_k, :integer, default: 0, doc: "tokens the turn has used so far, in thousands"
  attr :activity, :list, default: [], doc: "steps a minute, the last ten, oldest first"
  attr :going, :list, default: [], doc: "sub-agents and background commands running now"
  attr :account, :string, default: nil, doc: "the account the turn is paid from"

  # The end of the conversation while Claude works: a line that says so, with
  # Stop at its far end (nowhere near Send), and under it what has been typed
  # and not yet sent, each where it will land when it is. A waiting message
  # is a fainter copy of a said one: it is not said yet. Each can be taken back;
  # "Send now" hands all of them to Claude as one message.
  defp waiting(assigns) do
    ~H"""
    <section
      id="queue"
      class="space-y-4 pt-6 [&:not(:has(*))]:hidden"
      aria-label="Waiting to send"
    >
      <% busy = @working or @going != [] %>
      <div
        :if={busy or Enum.any?(@activity, &(&1 > 0))}
        id="working"
        data-working={@working}
        class="flex items-center gap-2.5 md:gap-3 md:py-1"
      >
        <%!-- Two lines: what it is doing now, and under it the turn so far
        (how long, what it has used, what it has running beside it, and on
        a wide screen whose account pays), which move while it works.
        Before them its steps a minute, the last ten, the newest breathing:
        the same bars as its row in the column, from the same real count. --%>
        <.spark
          bars={working_bars(@activity)}
          look={if busy, do: :vivid, else: :still}
          live={busy}
          label={"#{Enum.sum(@activity)} steps in the last ten minutes"}
          class="h-6 w-9 flex-none md:h-8 md:w-12"
        />
        <%!-- Its turn over, with sub-agents or commands still going: it is
        still at work, in the background, and says so. --%>
        <div :if={not @working} class={["min-w-0 flex-1", !busy && quiet_class()]}>
          <p class={["truncate text-body", busy && "font-medium"]}>
            {if busy, do: "Working in the background", else: "Ready"}
          </p>
          <p class={["truncate text-meta tabular-nums", busy && quiet_class()]}>
            <span :for={{label, n} <- beside(@going)} :if={busy} data-working-beside>
              {n} {label} ·
            </span>
            {Enum.sum(@activity)} steps in the last ten minutes<span
              :if={@account}
              class="max-md:hidden"
            > · {@account}</span>
          </p>
        </div>
        <div :if={@working} class="min-w-0 flex-1">
          <p id="working-now" class="truncate text-body font-medium">
            {@doing || "Working"}
          </p>
          <p class={["truncate text-meta tabular-nums", quiet_class()]}>
            <span :if={@since} id="working-for" phx-hook="Elapsed" data-since={@since}></span>
            <span :if={@tokens_k > 0} id="working-tokens">
              <span :if={@since}>·</span> {count(@tokens_k * 1000)} tokens
            </span>
            <span :for={{label, n} <- beside(@going)} data-working-beside>
              · {n} {label}
            </span>
            <span :if={@account} id="working-account" class="max-md:hidden">
              · {@account}
            </span>
          </p>
        </div>
        <button
          type="button"
          phx-click="interrupt"
          title={if @working, do: "Stop what Claude is doing", else: "Nothing to stop"}
          aria-label="Stop"
          disabled={not @working}
          class={[
            round_class(if @working, do: :stop, else: :idle),
            "tap-target max-md:h-9 max-md:w-9"
          ]}
        >
          <span aria-hidden="true" class="h-3 w-3 rounded-[3px] bg-current md:h-3.5 md:w-3.5"></span>
        </button>
      </div>
      <div
        :for={item <- @queued}
        id={"q-#{item.n}"}
        class="rounded-xl bg-brand-iris-wash/50 px-4 py-3 dark:bg-brand-iris-wash-dark/50"
      >
        <button
          type="button"
          phx-click="unsend"
          phx-value-n={item.n}
          aria-label="Remove"
          title="Remove"
          class={[
            "focus-ring tap-target float-right -mr-2 -mt-1 ml-2 inline-flex h-8 w-8 items-center justify-center rounded-full",
            faint_class(),
            hover_class()
          ]}
        >
          <svg
            class="h-3.5 w-3.5"
            viewBox="0 0 14 14"
            fill="none"
            stroke="currentColor"
            stroke-width="1.6"
            stroke-linecap="round"
            aria-hidden="true"
          >
            <path d="M3.5 3.5l7 7M10.5 3.5l-7 7" />
          </svg>
        </button>
        <p class={["placard pb-1", quiet_class()]}>Waiting</p>
        <p class={["whitespace-pre-wrap break-words text-body", soft_class()]} phx-no-format>{if item.text == "", do: "Images", else: item.text}</p>
      </div>
      <div :if={@queued != []} class="flex justify-end">
        <button
          type="button"
          phx-click="send_now"
          phx-value-n={hd(@queued).n}
          class={[
            "focus-ring tap-target -mr-2 inline-flex min-h-9 items-center rounded-lg px-2 text-meta",
            tone_class(:live),
            "hover:bg-brand-iris/10"
          ]}
        >
          Send {if length(@queued) == 1, do: "it", else: "these"} now
        </button>
      </div>
    </section>
    """
  end

  attr :at, :string, required: true, doc: "where this copy is: `panel` or `side`"

  attr :pane, :boolean,
    default: false,
    doc: "a page of its own beside the main one, in the app's split"

  attr :id, :string, required: true
  attr :agent, :map, required: true
  attr :accounts, :list, required: true
  attr :status, :map, required: true
  attr :models, :list, required: true
  attr :model_now, :string, default: nil
  attr :effort_now, :string, default: nil
  attr :going, :list, default: []
  attr :spent, :list, default: []
  attr :links, :map, default: %{}
  attr :ports, :list, default: []
  attr :origin, :string, default: ""
  attr :watch_url, :string, default: nil
  attr :open, :boolean, default: false
  attr :editing, :string, default: nil
  attr :lone, :boolean, default: false, doc: "the chat alone: no right column beside the panel"
  attr :socket, :any, default: nil, doc: "for the line of what it takes, beside the conversation"

  # About the agent and what can be done to it. The same parts are the panel
  # under the bar on a small screen and the right column on a wide one, in
  # four groups, most wanted first: what it is; what is live in it now; what
  # it has used; what is set. Each group is a `section` (one spacing between
  # groups, owned there); every word sits on the rows' left edge.
  defp about(assigns) do
    day =
      Enum.filter(assigns.spent, &(is_integer(&1.at) and &1.at >= Loopyard.now() - 86_400_000))

    account = account(assigns.accounts, assigns.agent.account_id)
    usd = day |> Enum.map(& &1.usd) |> Enum.sum()
    tokens = day |> Enum.map(& &1.tokens) |> Enum.sum()

    assigns =
      assign(assigns,
        account: account,
        groups: Agents.groups(),
        windows: if(account, do: Accounts.windows(account), else: []),
        # This agent's own spend, said as such (the bars above are the
        # account's).
        used: (usd > 0 or tokens > 0) && %{usd: usd, tokens: tokens},
        account_state: account && account_word(account),
        choices: if(account, do: LoopyardWeb.AgentAccountLive.choices(), else: [])
      )

    ~H"""
    <div class={[if(@at == "panel", do: "px-3 md:px-6", else: "px-4"), "pb-8 pt-4"]}>
      <%!-- The column is one set of parts (`LoopyardWeb.UI.Panel`): groups
      that say what they are on their first line, rows of word | picture |
      figure, grey and calm unless something needs a person, and every
      value that can be changed a tap that opens where it is changed. --%>
      <div :if={@at != "panel"} class="px-3 pb-3">
        <%!-- The name is the column's title and the state stands under it in
        its own colour: the two things looked for first. Over the
        conversation the bar above already says both. --%>
        <div class="flex items-start gap-2">
          <h2 class="min-w-0 flex-1 truncate text-title font-semibold">{@agent.name}</h2>
          <%!-- Its settings, from the column's top right corner. The app has
          the same gear in its toolbar (`in-toolbar` hides this one there). --%>
          <button
            type="button"
            id="column-settings"
            phx-click={!@pane && "panel"}
            data-bus-to={@pane && "main"}
            data-bus-name={@pane && "agent-settings"}
            title="Agent settings"
            aria-label="Agent settings"
            class={[
              "in-toolbar focus-ring tap-target -mr-1.5 inline-flex h-9 w-9 flex-none items-center justify-center rounded-lg",
              quiet_class(),
              hover_class()
            ]}
          >
            <.gear_icon class="h-5 w-5" />
          </button>
        </div>
        <p class="pt-1"><.status status={@status} /></p>
      </div>
      <%!-- The machine it runs on, and where on it (its path), then what its
      process takes now: redrawn on its own (AgentVitalsLive). In the panel,
      the path alone. --%>
      <.panel_group :if={@at == "panel"} class="!pt-0">
        <.panel_fact label="Path" mono title={Agents.full_folder(@agent)}>
          {Agents.full_folder(@agent)}
        </.panel_fact>
      </.panel_group>
      {@socket && @at != "panel" &&
        live_render(@socket, LoopyardWeb.AgentVitalsLive,
          id: "agent-vitals-" <> @id,
          session: %{
            "id" => @id,
            "path" => Agents.full_folder(@agent),
            "machine" => @agent.machine_id
          },
          container: {:div, class: "empty:hidden"}
        )}
      <%!-- What it draws on: the account, named on the group's line, opens
      every account, where the agent is moved. Beside the conversation on a
      wide screen; in the panel only where there is no right column. --%>
      <.panel_group
        :if={@account || @at != "panel"}
        id={"inference-" <> @at}
        label="Inference"
        identity={@account && moving_words(@account, @accounts, @status[:moving])}
        navigate={@account && ~p"/agents/#{@id}/account"}
        shell="sheet"
        title="Every account, and moving this agent"
        class={["pt-6", @at == "panel" && !@lone && "xl:hidden"]}
      >
        <:popover :if={@account}>
          <.account_choices
            label="Move this agent to"
            rows={@choices}
            current={@account.id}
            moving={@status[:moving]}
            popover={"inference-" <> @at <> "-pop"}
          />
          <p class={["px-3 pb-2 pt-1 text-meta", quiet_class()]}>
            It finishes its thought, then carries on there.
          </p>
        </:popover>
        <%!-- The model it thinks with, and how hard: a menu in place, the
        same one the message box opens. --%>
        <.panel_fact
          :if={@at != "panel"}
          label="Model"
          popover={"model-" <> @at <> "-pop"}
          data-runs-on
        >
          {model_label(@models, @agent.model, @model_now)}<span :if={@agent.effort || @effort_now}> · {effort_label(
            @agent.effort,
            @effort_now
          )}</span>
        </.panel_fact>
        <.model_menu
          :if={@at != "panel"}
          id={"model-" <> @at <> "-pop"}
          models={@models}
          agent={@agent}
          model={chosen(@models, @agent.model, @model_now)}
          effort={@agent.effort || @effort_now}
        />
        <.panel_stat
          :for={window <- windows_in_order(@windows)}
          label={first_up(window_name(window.name))}
          used={if Accounts.out?(@account), do: 1.0, else: window.used}
          figure={"#{percent_text(window.used)}%"}
          tone={window_alarm(window)}
          title={until(window.resets_at) && "Resets " <> until(window.resets_at)}
          data-window={window.name}
        />
        <.panel_stat
          :if={@account_state}
          label="Plan"
          figure={elem(@account_state, 0)}
          tone={elem(@account_state, 1)}
        />
        <.panel_stat
          :if={@used}
          label="Tokens"
          figure={count(@used.tokens)}
          title="This agent, last 24 hours"
        />
        <.panel_stat
          :if={@used}
          label="Cost"
          figure={money(@used.usd)}
          title="This agent, last 24 hours, at API prices"
        />
      </.panel_group>

      <%!-- What the conversation shows: each run of steps as one line, or
      every step with what it was given and gave back. --%>
      <.panel_group :if={@at != "panel"} label="Conversation" id="conversation-look">
        <.panel_fact label="Steps" popover="steps-pop">
          {if @open, do: "Every step", else: "Summarised"}
        </.panel_fact>
      </.panel_group>
      <div
        :if={@at != "panel"}
        id="steps-pop"
        popover
        role="menu"
        class="panel-popover"
        style="position-anchor: --steps-pop"
      >
        <.menu_group label="Steps">
          <.menu_choice
            on={!@open}
            sub="A run of steps is one line; open it to see each"
            phx-click={JS.push("open_tools", value: %{"open" => "false"})}
            popovertarget="steps-pop"
            popovertargetaction="hide"
          >
            Summarised
          </.menu_choice>
          <.menu_choice
            on={@open}
            sub="Each command and edit, with what it gave back"
            phx-click={JS.push("open_tools", value: %{"open" => "true"})}
            popovertarget="steps-pop"
            popovertargetaction="hide"
          >
            Every step
          </.menu_choice>
        </.menu_group>
      </div>

      <.section :if={@at == "panel"} label="Settings">
        <div class={box_class()}>
          <%!-- The name is changed where it stands: typed over, kept on
          Enter or on leaving the field. No button beside it. --%>
          <form
            id={"rename-" <> @at}
            phx-submit="rename"
            phx-change="rename"
            class="flex min-h-11 w-full items-center gap-3 px-3 py-1 text-body"
          >
            <input type="hidden" name="group" value={@agent.group} />
            <label for={"name-" <> @at} class={["flex-none", quiet_class()]}>Name</label>
            <input
              id={"name-" <> @at}
              name="name"
              value={@agent.name}
              phx-debounce="blur"
              autocomplete="off"
              required
              class="focus-ring min-w-0 flex-1 rounded-sm bg-transparent px-1 py-1 text-right"
            />
            <span aria-hidden="true" class="w-3 flex-none"></span>
          </form>
          <.setting
            row="group"
            label="Group"
            value={@agent.group || "None"}
            editing={@editing}
            at={@at}
          >
            <%!-- The groups there are, one press each; then a box for a new one. --%>
            <form
              :if={@groups != [] or @agent.group}
              id={"groups-" <> @at}
              phx-submit="rename"
              class="flex flex-wrap gap-2 pb-4"
            >
              <input type="hidden" name="name" value={@agent.name} />
              <.button
                :for={group <- @groups}
                type="submit"
                name="group"
                value={group}
                kind={if group == @agent.group, do: :primary, else: :plain}
              >
                {group}
              </.button>
              <.button
                type="submit"
                name="group"
                value=""
                kind={if @agent.group, do: :plain, else: :primary}
              >
                None
              </.button>
            </form>
            <form id={"group-new-" <> @at} phx-submit="rename" class="flex gap-2">
              <input type="hidden" name="name" value={@agent.name} />
              <.input
                name="group"
                value=""
                aria-label="New group"
                placeholder="A new group"
                autocomplete="off"
              />
              <.button type="submit">Add</.button>
            </form>
          </.setting>
          <.setting
            row="account"
            label="Account"
            value={(@account && account_label(@account)) || "None"}
            editing={@editing}
            at={@at}
          >
            <.note :if={length(@accounts) < 2}>
              <.text_link navigate={~p"/accounts"}>Add a second account</.text_link>
              to move this agent when one runs low.
            </.note>
            <ul class="space-y-4">
              <li :for={account <- @accounts} :if={account.id != @agent.account_id}>
                <p class="break-all text-body font-semibold">{account_label(account)}</p>
                <.note small quiet class="pb-2">
                  {usage(account) || "Usage not reported yet"}
                </.note>
                <.actions>
                  <.button
                    kind={:primary}
                    phx-click="move"
                    phx-value-to={account.id}
                    phx-value-mode="drain"
                  >Move here</.button>
                  <.button
                    :if={@status.phase == :working}
                    phx-click="move"
                    phx-value-to={account.id}
                    phx-value-mode="now"
                  >Move now</.button>
                </.actions>
              </li>
            </ul>
            <.note :if={@status.phase == :working and length(@accounts) > 1} small quiet class="pt-3">
              Move here asks Claude for a note of where it is first. Move now stops it as it is.
            </.note>
          </.setting>
          <.setting
            row="model"
            label="Model"
            value={model_label(@models, @agent.model, @model_now) || "Not set"}
            editing={@editing}
            at={@at}
          >
            <%!-- Opened from the message box it may be below the fold: taking
            the focus brings it into view, with no script of ours. --%>
            <form id={"model-" <> @at} phx-change="model" phx-mounted={JS.focus_first()}>
              <.choice
                label="Model"
                quiet
                name="model"
                value={chosen(@models, @agent.model, @model_now)}
                options={model_choices(@models, @agent.model)}
              />
            </form>
          </.setting>
          <.setting
            row="effort"
            label="Effort"
            value={effort_label(@agent.effort, @effort_now)}
            editing={@editing}
            at={@at}
          >
            <form id={"effort-" <> @at} phx-change="effort">
              <.choice
                label="Effort"
                quiet
                name="effort"
                value={@agent.effort || @effort_now}
                options={for e <- Agents.efforts(), do: {effort_name(e), e}}
              />
            </form>
            <.note small quiet class="pt-3">
              How hard Claude thinks before it answers. Takes hold with its next message.
            </.note>
          </.setting>
          <.setting
            row="tools"
            label="Tool output"
            value={if @open, do: "Always shown", else: "Folded"}
            editing={@editing}
            at={@at}
          >
            <form id={"open-tools-" <> @at} phx-change="open_tools">
              <.choice
                quiet
                label="Tool output, for every agent"
                name="open"
                value={to_string(@open)}
                options={[{"Folded", "false"}, {"Always shown", "true"}]}
              />
            </form>
          </.setting>
          <.setting
            row="approve"
            label="Changes it asks for"
            value={if @agent.auto_approve, do: "Routine ones made", else: "Ask me"}
            editing={@editing}
            at={@at}
          >
            <.note small class="pb-3">
              Claude can ask to change this agent (its name, model, effort, group, account) and to do things outside Loopyard, such as a deploy. You approve each, and it waits until you do. Routine changes can be made without asking; anything else always asks.
            </.note>
            <form id={"auto-approve-" <> @at} phx-change="auto_approve">
              <.choice
                quiet
                label="Changes Claude asks for"
                name="auto"
                value={to_string(@agent.auto_approve == true)}
                options={[{"Ask me", "false"}, {"Make routine ones", "true"}]}
              />
            </form>
          </.setting>
          <.setting
            row="watch"
            label="Watch links"
            value={watching(@agent.watch || [])}
            editing={if @watch_url, do: "watch", else: @editing}
            at={@at}
          >
            <.note small class="pb-3">
              A watch link lets someone follow this agent as it works, without signing in. They see everything in the conversation and can press nothing.
            </.note>
            <div :if={@watch_url} class="pb-3">
              <.input
                id={if @at == "panel", do: "watch-url", else: "watch-url-side"}
                name="watch_url"
                value={@watch_url}
                literal
                readonly
                aria-label="The new watch link"
              />
              <.note small quiet class="pt-1.5">
                Copy it now. It is not kept, so it cannot be shown again.
              </.note>
            </div>
            <ul class="space-y-2 pb-3">
              <li :for={link <- @agent.watch || []} class="flex items-center gap-3">
                <p class="min-w-0 flex-1 text-body">Made {ago(link["at"])}</p>
                <.button phx-click="unwatch" phx-value-id={link["id"]}>End it</.button>
              </li>
            </ul>
            <.button phx-click="watch_link">Make a watch link</.button>
          </.setting>
          <%!-- The conversation alone, to set beside others; no use on a phone. --%>
          <div class="hidden md:block">
            <.setting
              row="window"
              label="Chat only"
              value="New window"
              window={~p"/agents/#{@id}/chat"}
              at={@at}
            />
          </div>
          <%!-- What is seldom wanted is a step away: the process, stopping it, archiving. --%>
          <.setting
            row="process"
            label="Process"
            value={if @status.phase == :idle, do: "Not running", else: "Running"}
            navigate={~p"/agents/#{@id}/process"}
            at={@at}
          />
          <.setting
            row="files"
            label="Files"
            value={files_word(@id)}
            navigate={~p"/agents/#{@id}/files"}
            at={@at}
          />
        </div>
      </.section>

      <%!-- Last, because it comes and goes: nothing under it to push about. --%>
      <.section
        :if={@going != [] or @ports != []}
        id={@ports != [] && @at <> "-ports"}
        label="Running now"
      >
        <%!-- Counted by kind, each named by what the agent said it was for;
        a long list shows five and folds the rest. --%>
        <div :for={{label, tasks} <- going_groups(@going)} class="mb-4" data-going-group>
          <p class="flex items-baseline gap-2 px-3 pb-1.5 text-meta">
            <span class="font-semibold">{label}</span>
            <span class={["tabular-nums", quiet_class()]}>
              {length(tasks)}
            </span>
          </p>
          <div class={[box_class(), "divide-y divide-black/5 dark:divide-white/10"]}>
            <.going_row
              :for={task <- Enum.take(tasks, 5)}
              task={task}
              id={@id}
              links={@links}
              origin={@origin}
            />
            <details :if={length(tasks) > 5} class="group/more">
              <summary class={[
                "focus-ring cursor-pointer list-none px-3 py-2 text-meta",
                tone_class(:link)
              ]}>
                Show {length(tasks) - 5} more
              </summary>
              <.going_row
                :for={task <- Enum.drop(tasks, 5)}
                task={task}
                id={@id}
                links={@links}
                origin={@origin}
              />
            </details>
          </div>
        </div>
        <.rows>
          <.row
            :for={port <- @ports}
            :if={Loopyard.Ports.reach(LoopyardWeb.PortsLive.host(@origin), port.listen)}
            href={Loopyard.Ports.reach(LoopyardWeb.PortsLive.host(@origin), port.listen) <> "/"}
            target="_blank"
            rel="noopener"
          >
            <span class={["literal block truncate", tone_class(:live)]}>
              {URI.parse(Loopyard.Ports.reach(LoopyardWeb.PortsLive.host(@origin), port.listen)).authority}
            </span>
            <span class={["block truncate text-meta", quiet_class()]}>
              {port.name || "Port #{port.port}"} · port {port.port} there
            </span>
            <:trail><span aria-hidden="true">↗</span></:trail>
          </.row>
        </.rows>
      </.section>
    </div>
    """
  end

  # Sub-agents first, then background commands: each kind with its count.
  # What runs beside the turn, counted: "2 sub-agents", "1 command".
  defp beside(going) do
    {agents, commands} = Enum.split_with(going, & &1.agent)

    [{agents, "sub-agent"}, {commands, "command"}]
    |> Enum.reject(fn {tasks, _} -> tasks == [] end)
    |> Enum.map(fn {tasks, word} ->
      {if(length(tasks) == 1, do: word, else: word <> "s"), length(tasks)}
    end)
  end

  defp going_groups(going) do
    {agents, commands} = Enum.split_with(going, & &1.agent)

    [{"Sub-agents", agents}, {"Background commands", commands}]
    |> Enum.reject(fn {_label, tasks} -> tasks == [] end)
  end

  attr :task, :map, required: true
  attr :id, :string, required: true
  attr :links, :map, required: true
  attr :origin, :string, required: true

  # One thing running now, as a line: what kind it is drawn at its head (a
  # sub-agent as the mark, a command as a prompt), what the agent said it
  # was for, and the way in to watch it. Under it, the address it serves.
  defp going_row(assigns) do
    ~H"""
    <.link
      navigate={~p"/agents/#{@id}/tasks/#{@task.tool}"}
      data-shell="sheet"
      data-going
      class={["focus-ring flex min-h-11 items-center gap-3 px-3 py-1.5 text-meta", hover_class()]}
    >
      <%!-- Its kind in a small tile at its head: what can be opened looks
      like something, not a line of the column. --%>
      <span
        :if={@task.agent}
        class={[
          "grid size-7 flex-none place-items-center rounded-md bg-black/[.05] dark:bg-white/10",
          tone_class(:live)
        ]}
      >
        <Brand.mark class="h-4 w-4" />
      </span>
      <span
        :if={!@task.agent}
        class="grid size-7 flex-none place-items-center rounded-md bg-black/[.05] dark:bg-white/10"
      >
        <svg
          class={["h-4 w-4 flex-none", quiet_class()]}
          viewBox="0 0 20 20"
          fill="none"
          stroke="currentColor"
          stroke-width="1.8"
          stroke-linecap="round"
          stroke-linejoin="round"
          aria-hidden="true"
        >
          <path d="M4.5 6.5 8 10l-3.5 3.5M10.5 14h5" />
        </svg>
      </span>
      <span class="min-w-0 flex-1 truncate">{@task.description}</span>
      <span aria-hidden="true" class={faint_class()}>›</span>
    </.link>
    <a
      :if={@links[@task.tool]}
      href={link_to(@origin, @links[@task.tool])}
      target="_blank"
      rel="noopener"
      data-shell="external"
      class={[
        "focus-ring flex min-h-8 items-center gap-2 rounded-lg pl-9 pr-3 text-meta",
        tone_class(:link),
        hover_class()
      ]}
    >
      <span class="literal min-w-0 flex-1 truncate">{link_to(@origin, @links[@task.tool])}</span>
      <span aria-hidden="true">↗</span>
    </a>
    """
  end

  defp watching([]), do: "None"
  defp watching([_]), do: "1 link"
  defp watching(links), do: "#{length(links)} links"

  def effort_name("xhigh"), do: "Extra high"
  def effort_name(effort), do: String.capitalize(effort)

  # An account by whose it is: the Claude login noted for it (an email, as a
  # rule), else the name it was given. Claude does not say whose a token is.
  defp account_label(%{login: login}) when is_binary(login) and login != "", do: login
  defp account_label(account), do: account.name

  # The effort that holds: the one set, else the one Claude says is in force.
  defp effort_label(set, now) do
    case set || now do
      nil -> "Not set"
      effort -> effort_name(effort)
    end
  end

  attr :app, :boolean, default: false
  attr :id, :string, default: nil
  attr :models, :list, required: true
  attr :agent, :map, required: true
  attr :model_now, :any, required: true
  attr :effort_now, :any, required: true

  # What will answer, in the message box: the model and its effort, and
  # pressed, a small menu over the box to choose each. It opens and shuts in
  # the page (`JS.toggle`); a choice is the same event the settings send.
  defp using_menu(assigns) do
    assigns =
      assign(assigns,
        model: chosen(assigns.models, assigns.agent.model, assigns.model_now),
        effort: assigns.agent.effort || assigns.effort_now
      )

    ~H"""
    <%!-- In the native app, a sheet of its own (`ModelLive`). --%>
    <a
      :if={@app}
      href={~p"/agents/#{@id}/model"}
      data-shell="sheet"
      title="Model and effort"
      class={[
        "focus-ring mr-auto flex min-h-11 min-w-0 items-center gap-1 rounded-full px-3 text-meta md:!hidden",
        quiet_class(),
        hover_class()
      ]}
    >
      <span class="truncate">{using(@models, @agent, @model_now, @effort_now)}</span>
      <.line_icon name={:down} class="h-3.5 w-3.5" weight="2" />
    </a>
    <div class={["mr-auto min-w-0", @app && "max-md:!hidden"]}>
      <button
        type="button"
        id="using"
        aria-haspopup="menu"
        popovertarget="using-menu"
        style="anchor-name: --using-menu"
        title="Model and effort"
        class={[
          "focus-ring flex min-h-11 min-w-0 items-center gap-1 rounded-full px-3 text-meta",
          quiet_class(),
          hover_class()
        ]}
      >
        <span class="truncate">{using(@models, @agent, @model_now, @effort_now)}</span>
        <.line_icon name={:down} class="h-3.5 w-3.5" weight="2" />
      </button>
      <.model_menu id="using-menu" up model={@model} effort={@effort} models={@models} agent={@agent} />
    </div>
    """
  end

  attr :id, :string, required: true, doc: "the popover's id; its opener is anchored as `--<id>`"

  attr :up, :boolean,
    default: false,
    doc: "opens above its opener (the message box's), else below"

  attr :models, :list, required: true
  attr :agent, :map, required: true
  attr :model, :any, required: true, doc: "the model in force"
  attr :effort, :any, required: true, doc: "the effort in force"

  # The one menu of model and effort, wherever it is opened (the message box,
  # the side column): a web popover under or over what opened it. A choice is
  # made and the menu shuts. The same everywhere, so the two never differ.
  defp model_menu(assigns) do
    ~H"""
    <div
      id={@id}
      popover
      role="menu"
      class={["panel-popover", @up && "pop-up"]}
      style={"position-anchor: --#{@id}"}
    >
      <.menu_group label="Model">
        <.menu_choice
          :for={{name, value} <- model_choices(@models, @agent.model)}
          on={value == @model}
          phx-click={JS.push("model", value: %{"model" => value})}
          popovertarget={@id}
          popovertargetaction="hide"
        >
          {name}
        </.menu_choice>
      </.menu_group>
      <.menu_group label="Effort">
        <.menu_choice
          :for={effort <- Agents.efforts()}
          on={effort == @effort}
          phx-click={JS.push("effort", value: %{"effort" => effort})}
          popovertarget={@id}
          popovertargetaction="hide"
        >
          {effort_name(effort)}
        </.menu_choice>
      </.menu_group>
    </div>
    """
  end

  # The model and effort in force, as short as they go: "Opus 5.5 · High".
  def using(models, agent, model_now, effort_now) do
    [
      model_label(models, agent.model, model_now),
      (agent.effort || effort_now) |> then(&(&1 && effort_name(&1)))
    ]
    |> Enum.filter(& &1)
    |> case do
      [] -> "Choose a model"
      parts -> Enum.join(parts, " · ")
    end
  end

  # A model by its name and version ("Opus 5.5"): the one set, else the one
  # Claude says it is using. Never "default": that names nothing.
  defp model_label(models, set, now) do
    case chosen(models, set, now) do
      nil -> model_name(if(set in [nil, ""], do: now, else: set))
      value -> Enum.find_value(model_choices(models, set), fn {name, v} -> v == value && name end)
    end
  end

  # Which of the choices holds: the one set, else the one that is the model
  # Claude says it is using.
  def chosen(models, set, now) do
    choices = model_choices(models, set)

    cond do
      set not in [nil, "", "default"] -> set
      true -> Enum.find_value(choices, fn {name, value} -> name == model_name(now) && value end)
    end
  end

  # Claude's own list once it is running, each by name and version; before
  # that, the short list an agent is made with. The agent's own model is
  # there too if neither has it.
  def model_choices(models, current) do
    listed =
      case for(m <- models, m.value != "default", do: {listed_name(m), m.value}) do
        [] -> for(m <- LoopyardWeb.AgentsLive.models(), do: {m.title, m.value})
        named -> named
      end

    if current in [nil, "", "default"] or Enum.any?(listed, &(elem(&1, 1) == current)),
      do: listed,
      else: listed ++ [{model_name(current), current}]
  end

  # "Opus 5.5": what the name resolves to, else the start of Claude's own
  # line about it, else what Claude calls it.
  defp listed_name(%{resolved: resolved}) when is_binary(resolved), do: model_name(resolved)

  defp listed_name(%{description: line} = model) when is_binary(line),
    do:
      line
      |> String.split(" · ", parts: 2)
      |> hd()
      |> then(&if(&1 == "", do: model.name, else: &1))

  defp listed_name(model), do: model.name

  attr :id, :string, required: true
  attr :agent, :string, required: true

  attr :sha, :string,
    required: true,
    doc: "the picture opened; the page points it at the one in view"

  attr :class, :string, default: nil
  attr :rest, :global

  # A picture is shared by a link that downloads it, as a link does: a browser
  # keeps the file, and the app opens the system's share sheet with it.
  defp share(assigns) do
    ~H"""
    <a
      id={@id}
      href={~p"/agents/#{@agent}/artifacts/#{@sha}"}
      download={"loopyard-" <> String.slice(@sha, 0, 8)}
      data-share
      aria-label="Share"
      title="Share"
      class={[
        "focus-ring h-11 w-11 flex-none items-center justify-center rounded-lg",
        hover_class(),
        @class || "inline-flex"
      ]}
      {@rest}
    >
      <.line_icon name={:share} class="h-6 w-6" weight="1.7" />
    </a>
    """
  end

  attr :id, :string, required: true
  attr :url, :string, required: true
  attr :app, :boolean, default: false
  attr :picture, :any, default: false

  # A turn or a picture at its own address: the link, to the system's share
  # sheet, and in the app the way to the browser. In the app these are not
  # seen: its toolbar's Share and browser buttons click the ones of the slide
  # in view (app.js), and a picture is shared as the file itself.
  defp link_to_share(assigns) do
    ~H"""
    <div class={["justify-end gap-1 px-3 pb-1", if(@app, do: "hidden", else: "flex")]}>
      <a
        :if={@app && @picture}
        href={@picture}
        download={"loopyard-" <> (@picture |> Path.basename() |> String.slice(0, 8))}
        data-slide-share
      ></a>
      <button
        id={@id}
        type="button"
        phx-hook="ShareLink"
        data-slide-share
        data-url={@url}
        aria-label="Share link"
        title="Share link"
        class={[
          "focus-ring inline-flex h-11 w-11 items-center justify-center rounded-lg",
          hover_class()
        ]}
      >
        <.line_icon name={:share} class="h-6 w-6" weight="1.7" />
      </button>
      <a
        :if={@app}
        id={@id <> "-browser"}
        data-slide-browser
        href={@url}
        target="_blank"
        rel="noopener"
        data-shell="external"
        aria-label="Open in browser"
        title="Open in browser"
        class={[
          "focus-ring inline-flex h-11 w-11 items-center justify-center rounded-lg",
          hover_class()
        ]}
      >
        <.line_icon name={:browser} class="h-6 w-6" weight="1.7" />
      </a>
    </div>
    """
  end

  # A window is quiet until it is nearly gone: then, and only then, its
  # figure and bar take a colour.
  defp window_alarm(window) do
    cond do
      window[:status] == "rejected" or window.used >= 1 -> :bad
      window.used >= 0.9 -> :warn
      true -> nil
    end
  end

  defp first_up(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest
  defp first_up(other), do: other

  # The account it is on, or while it moves, from where to where.
  defp moving_words(account, accounts, to) when is_binary(to) do
    case Enum.find(accounts, &(&1.id == to)) do
      %{name: name} -> "#{account.name} → #{name}"
      _ -> account.name
    end
  end

  defp moving_words(account, _accounts, _to), do: account.name

  defp account_word(account) do
    cond do
      Accounts.out?(account) and Accounts.credit?(account) -> {"On credit", :warn}
      Accounts.out?(account) -> {"Plan used up", :bad}
      true -> nil
    end
  end
end
