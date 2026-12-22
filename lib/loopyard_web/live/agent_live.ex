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
  import LoopyardWeb.Models

  # What the right column shows, switched from the top right: what the agent
  # uses (Activity), what it thinks with (Inference), and what it is (Agent).
  # The column's two views: the agent and what it thinks with (named in
  # its button by its model, the part that matters most), and its machine.
  # "agent" was a third, folded into the first; an old address still lands.
  @views ~w(inference machine)

  # The group menu's "New group…": no name a person would type.
  @new_group "__new_group__"
  defp new_group, do: @new_group

  @impl true
  def mount(%{"id" => id} = params, _session, socket) do
    case Loopyard.id?(id) && Agents.get(id) do
      %{archived: false} ->
        if connected?(socket) do
          Agents.subscribe(id)
          Accounts.subscribe()
          Ports.subscribe()

          # With no left column to say so, the page itself says who is here.
          if socket.assigns.live_action == :chat and socket.assigns[:person],
            do: LoopyardWeb.Presence.here(socket.assigns.person.id, id)
        end

        view = Agents.conversation(id)

        socket =
          socket
          |> assign(
            id: id,
            # The app shows a picture itself (a picture alone, Hyperkit); a
            # browser opens the picture file, as any web page links an image.
            pictures: if(LoopyardWeb.Shell.app?(socket), do: "preview"),
            # The app draws the bar and what opens from it: the gear there
            # opens the settings as a page the app shows its own way.
            app: LoopyardWeb.Shell.app?(socket),
            # The attachment sheet remains opt-in. The model is a toolbar
            # item with its own native presentation.
            native_sheets:
              LoopyardWeb.Shell.app?(socket) and Loopyard.Settings.get("native_sheets", false),
            upload_previews: %{},
            local_preview:
              connected?(socket) and get_connect_params(socket)["localPreview"] == true,
            attached: Loopyard.Attached.list(id, attaching(socket)),
            # Sent while a file was still on its way up: the words, sent
            # once every file is up.
            send_waiting: nil,
            # When a file on its way up last moved: a message waiting on
            # files that stopped moving is given back (`:upload_check`).
            upload_moved_at: nil,
            # Files the device could not read, left out of the message:
            # said in one line over the box, through the send they were
            # left out of, until the one after it (`files_note_sent`).
            files_note: nil,
            files_note_sent: false,
            naming_group: false,
            view: "inference",
            # A rewind being looked at: the message it goes back to before,
            # and what would go, said in the message box's place.
            rewinding: nil,
            accounts: Accounts.list(),
            watch_url: nil,
            origin: ""
          )
          |> assign(open: view.agent.every_step == true)
          |> assign(links: %{}, looking: nil, ports: Ports.for_agent(id))
          |> port_tick()
          |> summary(view)
          |> stream_configure(:items, dom_id: &dom_id/1)
          |> then(fn socket ->
            # The app opens a picture as a window or a sheet of its own that
            # shows only that. The conversation it would lie over is not
            # drawn there, only counted, until the page is led somewhere else.
            # (A turn has a page of its own, `TurnLive`.)
            # The right column alone (`:side`) draws no conversation at all,
            # and neither does a page of its settings (`:settings`).
            alone =
              socket.assigns.live_action in [:side, :settings] or
                (socket.assigns.live_action == :picture and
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
  # A picture's own address, in a browser: the picture itself, as any web
  # page shows an image. Only the app has a viewer, its own.
  def handle_params(
        %{"sha" => sha},
        _uri,
        %{assigns: %{live_action: :picture, pictures: nil}} = socket
      ),
      do: {:noreply, redirect(socket, to: ~p"/agents/#{socket.assigns.id}/artifacts/#{sha}")}

  def handle_params(params, uri, socket) do
    %URI{scheme: scheme, authority: authority} = URI.parse(uri)

    at = at(params)
    socket = assign(socket, origin: "#{scheme}://#{authority}", at: at)

    # The app's column is its own page: which view it shows is in its address.
    # With none, it shows what it showed before views (Activity and Inference).
    socket =
      case params["view"] do
        view when view in @views -> assign(socket, view: view)
        "agent" -> assign(socket, view: "inference")
        _ when socket.assigns.live_action == :side -> assign(socket, view: "both")
        _ -> socket
      end

    # Led from a sheet's page to the conversation itself: it is drawn now.
    # Or led to an address that is not on the page, before it or after it:
    # the page is drawn again around it. (The page is drawn once in a
    # render: a stream drawn again keeps what was put in it before.)
    socket =
      cond do
        socket.assigns.alone and socket.assigns.live_action not in [:picture, :side, :settings] ->
          items = Agents.conversation(socket.assigns.id).items
          socket |> assign(alone: false) |> tail(items, opening(items, at))

        is_binary(at) ->
          items = Agents.conversation(socket.assigns.id).items

          if Enum.any?(said(items), &(dom_id(&1) == at and &1.id in socket.assigns.held)),
            do: tail(socket, items, opening(items, at)),
            else: socket

        true ->
          socket
      end

    # A picture opened at its own address (`/agents/:id/pictures/:sha`), in
    # the app: it alone.
    socket =
      assign(socket,
        look:
          if(socket.assigns.live_action == :picture,
            do: look(socket.assigns.id, {:picture, params["sha"]})
          )
      )

    {:noreply, if(at, do: push_event(socket, "at", %{id: at}), else: socket)}
  end

  # A picture, at its own address: a page that shows it alone, when it is
  # one the conversation has.
  defp look(id, {:picture, sha} = at) when is_binary(sha) do
    seen? =
      Enum.any?(Agents.conversation(id).items, fn item ->
        Enum.any?(item[:images] || [], &(&1.sha == sha))
      end)

    seen? && %{at: at, here: "p-" <> sha, slides: [%{kind: :picture, id: "p-" <> sha, sha: sha}]}
  end

  defp look(_id, _at), do: nil

  defp slide_path(id, %{kind: :picture, sha: sha}), do: ~p"/agents/#{id}/pictures/#{sha}"

  defp key(item), do: String.replace_prefix(dom_id(item), "i-", "")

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
      item.kind == :plan and item.id in socket.assigns.page ->
        stream_insert(socket, :items, item)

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
    {agent, effort_now} = for_session(view)

    assign(socket,
      agent: agent,
      inference: view.session,
      status: view.status,
      meter: view.meter,
      models: available(view),
      model_now: view.model_now,
      effort_now: effort_now,
      going: view.going,
      proposals: Enum.map(view[:proposals] || [], &proposal_expiry/1),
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
  defp port_tick(socket) do
    if connected?(socket), do: Process.send_after(self(), :port_tick, 120_000)
    assign(socket, port_tick: System.os_time(:second))
  end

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
  defp link_to(_origin, nil), do: nil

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

  # The agent's choice of every step or a line a run changed, here or on
  # another page of it (the app's details are a page of their own): what is
  # on the page is drawn again with it, where it was.
  defp steps(socket) do
    open = socket.assigns.agent.every_step == true

    cond do
      open == socket.assigns.open ->
        socket

      socket.assigns.alone ->
        assign(socket, open: open)

      true ->
        items = Agents.conversation(socket.assigns.id).items
        {from, to} = bounds(socket, said(items))
        socket |> assign(open: open) |> tail(items, from, to)
    end
  end

  # Once: archiving here and hearing of it are the same leaving.
  defp leave(%{assigns: %{left: true}} = socket), do: socket
  defp leave(socket), do: socket |> assign(left: true) |> LoopyardWeb.Shell.done()

  # --- from the agent ---

  @impl true
  def handle_info({:agent_items, _id, items}, socket),
    do:
      {:noreply,
       items
       |> Enum.filter(&in_conversation?/1)
       |> Enum.reduce(socket, &arrive/2)
       |> asked(items)
       |> look_changed()}

  # A rewind took items away: the page is drawn again from the conversation
  # as it now is, on its end.
  def handle_info({:agent_rewound, id}, socket),
    do: {:noreply, socket |> assign(rewinding: nil) |> tail(Agents.conversation(id).items)}

  def handle_info({:agent_view, id}, socket) do
    case Agents.summary(id) do
      %{agent: _} = view -> {:noreply, socket |> summary(view) |> steps()}
      _ -> {:noreply, leave(socket)}
    end
  end

  # Archived, here or from another window: this page has nothing to show.
  def handle_info({:agent_archived, _id}, socket), do: {:noreply, leave(socket)}

  # What the Attach sheet kept for this person's next message.
  def handle_info({:attached, _id}, socket),
    do:
      {:noreply,
       assign(socket, attached: Loopyard.Attached.list(socket.assigns.id, attaching(socket)))}

  def handle_info({:ports, :changed}, socket),
    do: {:noreply, assign(socket, ports: Ports.for_agent(socket.assigns.id))}

  def handle_info({:accounts, _}, socket),
    do: {:noreply, assign(socket, accounts: Accounts.list())}

  # A port's links carry a ticket good for a few minutes: made again every
  # two, so one on the page is never close to running out.
  def handle_info(:port_tick, socket), do: {:noreply, port_tick(socket)}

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

  # A message waiting on its files: sent when they are up, and the page told
  # when they stopped moving (an upload that errored on the device, which
  # LiveView does not tell the server, a read that never answered, a link
  # that stalled). Waited for without a word, it said "Sending attachment…"
  # for good (2026-12-22). The page watches too (app.js): LiveView there
  # holds a submit back until the files are up, so this sees only a send
  # that got here first.
  def handle_info(:upload_check, %{assigns: %{send_waiting: text}} = socket)
      when is_binary(text) do
    socket = drop_failed(socket)
    {_done, coming} = uploaded_entries(socket, :files)
    coming = Enum.reject(coming, & &1.cancelled?)
    idle = System.monotonic_time(:millisecond) - (socket.assigns.upload_moved_at || 0)

    cond do
      coming == [] ->
        send_message(assign(socket, send_waiting: nil), text)

      # Still waiting: the page takes the files off (Send without it), or
      # gives copies first (Try again), and the message goes from here.
      idle >= stall_ms() ->
        check_uploads()

        {:noreply,
         socket
         |> assign(upload_moved_at: System.monotonic_time(:millisecond))
         |> push_event("send_stalled", %{
           stamp: socket.assigns[:stamp],
           refs: Enum.map(coming, & &1.ref),
           pictures: Enum.all?(coming, &String.starts_with?(&1.client_type || "", "image/")),
           count: length(coming)
         })}

      true ->
        check_uploads()
        {:noreply, socket}
    end
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  defp stall_ms, do: Application.get_env(:loopyard, :upload_stall_ms) || 30_000

  defp check_uploads,
    do: Process.send_after(self(), :upload_check, max(div(stall_ms(), 3), 100))

  # --- from the person ---

  @impl true
  def handle_event("validate", _params, socket), do: {:noreply, socket}

  # Whether this agent's conversation shows every step or each run of steps
  # as one line. The agent's own, so it is kept with it; every page open on
  # the agent hears of it and draws its conversation again (`steps/1`).
  def handle_event("open_tools", %{"open" => open}, socket) do
    Agents.set_every_step(socket.assigns.id, open == "true")
    {:noreply, socket}
  end

  # The piece before what is on the page, put above it; as much comes off
  # the bottom as the page is then over the window.
  def handle_event("earlier", _params, socket) do
    said = said(Agents.conversation(socket.assigns.id).items)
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
    said = said(Agents.conversation(socket.assigns.id).items)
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
      do: {:noreply, tail(socket, Agents.conversation(socket.assigns.id).items)},
      else: {:noreply, socket}
  end

  def handle_event("drop_attached", %{"ref" => ref}, socket) do
    Loopyard.Attached.drop(socket.assigns.id, attaching(socket), ref)
    {:noreply, socket}
  end

  # Taken off: and a message that was waiting for it goes now, with what
  # is up. A file that never came up (one the device could no longer read)
  # kept the message waiting for good.
  # Pressed twice, or for a file the server never heard of (one the device
  # could not read): nothing to cancel, and the page process stays up.
  def handle_event("drop_file", %{"ref" => ref}, socket) do
    socket = forget_preview(ref, socket)

    socket =
      if Enum.any?(socket.assigns.uploads.files.entries, &(&1.ref == ref)),
        do: cancel_upload(socket, :files, ref),
        else: socket

    # A cancelled entry stays listed until the page lets go of it.
    {_done, coming} = uploaded_entries(socket, :files)

    case {socket.assigns.send_waiting, Enum.reject(coming, & &1.cancelled?)} do
      {text, []} when is_binary(text) ->
        send_message(assign(socket, send_waiting: nil), text)

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("commands", %{"query" => query, "generation" => token} = params, socket) do
    case Agents.command_page(socket.assigns.id, token, query, params["page"] || 0) do
      %{matches: _} = page -> {:reply, page, socket}
      _ -> {:reply, %{matches: [], page: 0, pages: 0}, socket}
    end
  end

  def handle_event("send", %{"text" => text, "command" => token} = params, socket)
      when is_binary(token) and token != "" do
    result =
      if socket.assigns.attached == [] and uploaded_entries(socket, :files) == {[], []} do
        Agents.send_command(
          socket.assigns.id,
          token,
          String.trim(text),
          person_id(socket),
          params["stamp"]
        )
      else
        {:error, "Send attachments separately from a command."}
      end

    case result do
      :ok ->
        {:noreply, push_event(socket, "sent", %{files: [], refs: []})}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, reason) |> push_event("command_refused", %{})}
    end
  end

  # Sent with a file still on its way up (a busy machine, a slow link):
  # the message waits for it, with its words, and goes when it is up.
  # Consumed half up, the page fell over and took every file with it.
  def handle_event("send", %{"text" => text} = params, socket) do
    socket = drop_failed(socket) |> assign(stamp: params["stamp"])

    case uploaded_entries(socket, :files) do
      {_done, [_ | _]} ->
        check_uploads()

        {:noreply,
         assign(socket, send_waiting: text, upload_moved_at: System.monotonic_time(:millisecond))}

      _ ->
        send_message(socket, text)
    end
  end

  # Files the device could not read (app.js): left out, and said so.
  def handle_event("files_left_out", %{"pictures" => pictures, "files" => files}, socket)
      when is_integer(pictures) and is_integer(files) do
    {:noreply, assign(socket, files_note: left_out(pictures, files), files_note_sent: false)}
  end

  def handle_event("stop_and_send", %{"n" => n, "since" => since}, socket) do
    with {n, ""} <- Integer.parse(n),
         {since, ""} <- Integer.parse(since) do
      act(socket, Agents.stop_and_send(socket.assigns.id, n, since))
    else
      _ -> {:noreply, socket}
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
    items = Agents.conversation(socket.assigns.id).items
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

  def handle_event("dont_wait", _params, socket),
    do: act(socket, Agents.dont_wait(socket.assigns.id))

  def handle_event("rewind_cancel", _params, socket),
    do: {:noreply, unask_rewind(socket)}

  def handle_event("interrupt", _params, socket),
    do: act(socket, Agents.interrupt(socket.assigns.id))

  def handle_event("process", %{"action" => action, "proc" => proc}, socket)
      when action in ["restart", "stop"] do
    command = if action == "restart", do: :restart, else: :stop
    act(socket, Agents.control(socket.assigns.id, command, proc))
  end

  def handle_event("stop", _params, socket),
    do: act(socket, Agents.stop(socket.assigns.id))

  def handle_event("readdress", %{"id" => request_id, "to" => to}, socket),
    do: act(socket, Agents.readdress(socket.assigns.id, request_id, to))

  def handle_event("answer", %{"id" => request_id, "answer" => answer}, socket)
      when answer in ["allow", "deny"],
      do:
        act(socket, Agents.answer(socket.assigns.id, request_id, String.to_existing_atom(answer)))

  def handle_event("always_allow", %{"id" => request_id}, socket),
    do: act(socket, Agents.always_allow(socket.assigns.id, request_id))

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
          {question, ""} -> {question, Loopyard.Inference.Protocol.unanswered()}
          pair -> pair
        end)

      act(socket, Agents.answer(socket.assigns.id, request_id, {:answers, answers}))
    end
  end

  def handle_event("move", %{"to" => to, "mode" => mode}, socket) when mode in ["drain", "now"],
    do:
      act(
        socket,
        Agents.move(socket.assigns.id, to, String.to_existing_atom(mode))
      )

  def handle_event("reconnect_tools", params, socket),
    do: act(socket, Agents.reconnect_tools(socket.assigns.id, params["generation"]))

  def handle_event("model", %{"model" => model} = params, socket),
    do:
      act(
        socket,
        Agents.change_setting(socket.assigns.id, params["generation"], :model, model)
      )

  def handle_event("effort", %{"effort" => effort} = params, socket),
    do:
      act(
        socket,
        Agents.change_setting(socket.assigns.id, params["generation"], :effort, effort)
      )

  def handle_event("decide", %{"ref" => ref, "answer" => answer} = params, socket)
      when answer in ["yes", "no"],
      do:
        act(
          socket,
          Agents.decide(
            socket.assigns.id,
            ref,
            answer == "yes",
            person_id(socket),
            params["generation"]
          )
        )

  def handle_event("auto_approve", %{"auto" => auto}, socket),
    do:
      act(
        socket,
        Agents.set_auto_approve(socket.assigns.id, auto == "true")
      )

  # A view's button at the top right: the column shows that view.
  def handle_event("inspect", %{"view" => view}, socket) when view in @views,
    do: {:noreply, assign(socket, view: view)}

  def handle_event("inspect", %{"view" => "agent"}, socket),
    do: {:noreply, assign(socket, view: "inference")}

  # "New group…" in the name's menu: a box takes the menu's place.
  def handle_event("rename", %{"group" => @new_group}, socket),
    do: {:noreply, assign(socket, naming_group: true)}

  # Sent as the name is typed: a name cleared on the way to another is not
  # one, and waits for the next.
  def handle_event("rename", %{"name" => name} = params, socket) when is_binary(name) do
    if String.trim(name) == "",
      do: {:noreply, socket},
      else: rename(socket, Map.put_new(params, "group", socket.assigns.agent.group))
  end

  def handle_event("rename", params, socket), do: rename(socket, params)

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
    {:noreply, leave(socket)}
  end

  defp up(:files, entry, socket),
    do: progressed(entry, assign(socket, upload_moved_at: System.monotonic_time(:millisecond)))

  defp progressed(_entry, %{assigns: %{send_waiting: text}} = socket) when is_binary(text) do
    socket = drop_failed(socket)

    case uploaded_entries(socket, :files) do
      {_done, []} -> send_message(assign(socket, send_waiting: nil), text)
      _ -> {:noreply, socket}
    end
  end

  # Older shells preview by URL. Postpone consumption so Send still owns the file.
  defp progressed(
         %{done?: true, cancelled?: false} = entry,
         %{assigns: %{app: true, local_preview: false}} = socket
       ) do
    file = %{type: entry.client_type, name: entry.client_name}

    if Loopyard.Attached.previewable?(file) and
         upload_errors(socket.assigns.uploads.files, entry) == [] and
         not Map.has_key?(socket.assigns.upload_previews, entry.ref) do
      ref =
        consume_uploaded_entry(socket, entry, fn %{path: path} ->
          {:postpone,
           Loopyard.Attached.register_preview(
             socket.assigns.id,
             attaching(socket),
             Map.put(file, :path, path)
           )}
        end)

      {:noreply, update(socket, :upload_previews, &Map.put(&1, entry.ref, ref))}
    else
      {:noreply, socket}
    end
  end

  defp progressed(_entry, socket), do: {:noreply, socket}

  defp forget_preview(ref, socket) do
    case Map.pop(socket.assigns.upload_previews, ref) do
      {nil, _} ->
        socket

      {preview, rest} ->
        Loopyard.Attached.forget_preview(socket.assigns.id, attaching(socket), preview)
        assign(socket, upload_previews: rest)
    end
  end

  # A file that could not come up (too big, the link gone) is not waited for.
  defp drop_failed(socket) do
    Enum.reduce(socket.assigns.uploads.files.entries, socket, fn entry, socket ->
      if upload_errors(socket.assigns.uploads.files, entry) != [],
        do: cancel_upload(socket, :files, entry.ref),
        else: socket
    end)
  end

  defp send_message(socket, text) do
    # The box's files this message takes, by the upload's ref (a pasted
    # picture has no name) and by name: the page lets go of those only. A
    # file still coming up stays in the box for the next one.
    # Each file that is up, one by one: one taken off a moment ago is
    # still listed, and taking them all at once refused while it was.
    {done, _coming} = uploaded_entries(socket, :files)

    {taken, fitted} =
      done
      |> Enum.map(fn entry ->
        consume_uploaded_entry(socket, entry, fn %{path: path} ->
          {:ok,
           {{entry.ref, entry.client_name},
            Loopyard.Attachments.fit(path, entry.client_type, entry.client_name)}}
        end)
      end)
      |> Enum.unzip()

    {refs, names} = Enum.unzip(taken)
    socket = Enum.reduce(refs, socket, &forget_preview/2)

    fitted =
      fitted ++
        Loopyard.Attached.take(
          socket.assigns.id,
          attaching(socket),
          &Loopyard.Attachments.fit/3
        )

    lost = for {:error, why} <- fitted, do: why
    files = for {:ok, file} <- fitted, do: file
    text = String.trim(text)

    socket =
      if socket.assigns.files_note_sent,
        do: assign(socket, files_note: nil, files_note_sent: false),
        else: assign(socket, files_note_sent: socket.assigns.files_note != nil)

    # A file Claude cannot take is said, by name; the rest still goes.
    socket = if lost == [], do: socket, else: put_flash(socket, :error, Enum.join(lost, " "))

    if text == "" and files == [] do
      {:noreply, push_event(socket, "send_empty", %{})}
    else
      # What is sent is seen arrive: a page that stops short of the end is
      # drawn on it first.
      socket =
        if socket.assigns.later > 0,
          do: tail(socket, Agents.conversation(socket.assigns.id).items),
          else: socket

      stamp =
        if is_binary(socket.assigns[:stamp]) and socket.assigns.stamp != "",
          do: socket.assigns.stamp

      Agents.send_message(socket.assigns.id, text, files, person_id(socket), stamp)
      {:noreply, push_event(socket, "sent", %{files: names, refs: refs})}
    end
  end

  # The message a rewind was asked at, drawn again as itself.
  defp unask_rewind(%{assigns: %{rewinding: id}} = socket) when is_binary(id) do
    socket = assign(socket, rewinding: nil)

    case Enum.find(Agents.conversation(socket.assigns.id).items, &(&1.id == id)) do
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

  defp rename(socket, params),
    do: act(assign(socket, naming_group: false), Agents.update(socket.assigns.id, params))

  defp act(socket, :ok), do: {:noreply, socket}
  defp act(socket, {:error, text}), do: {:noreply, put_flash(socket, :error, text)}
  defp act(socket, _other), do: {:noreply, socket}

  # --- wording ---

  defp account(accounts, id), do: Enum.find(accounts, &(&1.id == id))

  defp left_out(0, 0), do: nil
  defp left_out(1, 0), do: "A picture could not be read and was left out."
  defp left_out(n, 0), do: "#{n} pictures could not be read and were left out."
  defp left_out(0, 1), do: "A file could not be read and was left out."
  defp left_out(p, f), do: "#{p + f} files could not be read and were left out."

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
  # The agent's settings as a page of their own. The app shows it its own
  # way: a window on a Mac, a sheet on a phone or an iPad (every page of a
  # sheet declares it), so nothing of the page imitates one. A browser that
  # opens the address has the way back to the agent.
  def render(%{live_action: :settings} = assigns) do
    ~H"""
    <.window
      app={@app}
      back={~p"/agents/#{@id}"}
      back_label={@agent.name}
      title="Agent settings"
      named={@agent.name <> " settings"}
      follow={false}
      flash={@flash}
      column
      wide
    >
      <% machine = Loopyard.Machines.get(@agent.machine_id) %>
      <% account = account(@accounts, @agent.account_id) %>
      <section
        id="agent-controls"
        class="mx-minor border-b border-black/10 py-mid dark:border-white/10"
      >
        <div class="flex items-center gap-mid">
          <.agent_mark tone={elem(status_words(@status, account), 1)} />
          <h1 class="min-w-0 flex-1 break-words text-display font-semibold">{@agent.name}</h1>
          <.status status={@status} account={account} />
        </div>
        <p class={["mt-minor break-words text-meta", quiet_class()]}>
          <span :if={@agent.group}>{@agent.group} · </span><.name_link
            :if={machine}
            navigate={~p"/machines/#{machine.id}"}
          >{machine.name}</.name_link><span :if={machine}> · </span>{Agents.full_folder(@agent)}
        </p>
        <p class="mt-mid break-words text-body">
          {Enum.join(
            Enum.filter(
              [
                model_label(@models, @agent.model, @model_now),
                (@agent.effort || @effort_now) && effort_label(@agent.effort, @effort_now),
                account && account_label(account),
                context(@meter)
              ],
              & &1
            ),
            " · "
          )}
        </p>
        <.process_controls
          id={@id}
          agent={@agent}
          status={@status}
          inference={@inference}
          class="mt-mid"
        />
      </section>
      <.about
        at="panel"
        naming_group={@naming_group}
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
        person={@person.id}
        tick={@port_tick}
        origin={@origin}
        watch_url={@watch_url}
        open={@open}
      />
    </.window>
    """
  end

  # The right column as a page of its own: what the agent page's column
  # shows, and nothing else, for the app's split to stand beside it.
  def render(%{live_action: :side} = assigns) do
    ~H"""
    <.pane named={@agent.name}>
      <.about
        at="side"
        view={@view}
        naming_group={@naming_group}
        inference={@inference}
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
        person={@person.id}
        tick={@port_tick}
        origin={@origin}
        watch_url={@watch_url}
        open={@open}
      />
    </.pane>
    """
  end

  def render(assigns) do
    ~H"""
    <.focus
      named={@agent.name}
      done="/"
      socket={@live_action != :chat && !@alone && @socket}
      panes={assigns[:panes] == true}
      me={assigns[:person]}
      current={@id}
      add_label="New agent"
      present={@live_action == :picture && "sheet"}
      side_pane={~p"/agents/#{@id}/side?view=inference"}
      side_views={app_views(assigns)}
      drop={!@alone && @uploads.files.ref}
      back={
        cond do
          @live_action == :chat -> ~p"/agents/#{@id}"
          @app -> ~p"/agents"
          # In a browser the agents are where it starts (`/`).
          true -> ~p"/"
        end
      }
      back_label={if @live_action == :chat, do: "Open in Loopyard", else: "Agents"}
      title_link={(@live_action != :picture && ~p"/agents/#{@id}/settings") || nil}
      title={if @live_action == :picture, do: "What happened", else: @agent.name}
      facts={
        @live_action != :picture &&
          elem(status_words(@status, account(@accounts, @agent.account_id)), 0)
      }
      flash={@flash}
    >
      <:mark :if={@live_action != :picture}>
        <% {word, tone} = status_words(@status, account(@accounts, @agent.account_id)) %>
        <.agent_mark tone={tone} label={word} />
      </:mark>
      <:destination :if={@live_action == :show}>
        <%!-- A browser wide enough for the right column has the column's
        Inference view for this (the buttons below); a phone, its popover. --%>
        <.using_menu
          class={!@app && "md:hidden"}
          toolbar={@app && "compact"}
          accounts={@accounts}
          status={@status}
          models={@models}
          agent={@agent}
          model_now={@model_now}
          effort_now={@effort_now}
          spent={@spent}
        />
      </:destination>
      <:action>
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
        ></button>
        <button
          :if={@alone}
          type="button"
          hidden
          data-look-do="browser"
          data-shell-item="browser"
          data-shell-icon="safari"
          data-shell-label="Open in browser"
        ></button>
        <%!-- In the app the settings are a page the app shows its own way,
        a window on a Mac and a sheet on a phone or an iPad
        (`data-shell="window"`): the toolbar's gear follows this link, and
        nothing of the web imitates a window there. --%>
        <a
          :if={@app and @live_action != :picture}
          hidden
          id="settings-window"
          href={~p"/agents/#{@id}/settings"}
          target="_blank"
          data-shell="window"
          data-shell-item="action"
          data-shell-icon="gear"
          data-shell-label="Agent settings"
          data-shell-toolbar="compact"
        ></a>
        <.link
          :if={!@app and @live_action != :picture}
          navigate={~p"/agents/#{@id}/settings"}
          data-shell="window"
          id="settings-open"
          accesskey=","
          title="Agent settings"
          aria-label="Agent settings"
          class={[
            "focus-ring tap-target inline-flex min-h-11 min-w-8 items-center justify-end text-lead",
            @live_action == :show && "md:hidden"
          ]}
        >
          <.gear_icon class="h-6 w-6" />
        </.link>
        <.view_buttons
          :if={!@app and @live_action == :show}
          view={@view}
          model={model_label(@models, @agent.model, @model_now) || "Model"}
        />
      </:action>
      <:detail :if={@look}>
        <%!-- The app's window (a sheet on a phone) on one picture, whose bar
        names it and closes it. A browser is shown the picture file. --%>
        <div id="look" class="flex min-h-0 flex-1 flex-col">
          <section
            :for={slide <- @look.slides}
            id={slide.id}
            data-slide={slide.kind}
            class="min-h-0 w-full flex-1 overflow-y-auto overscroll-y-contain"
          >
            <%!-- A page of its own, at an address that stays: shared as the
            file, or opened in the browser. --%>
            <.link_to_share
              id={"share-" <> slide.id}
              url={@origin <> slide_path(@id, slide)}
              app={@alone}
              picture={~p"/agents/#{@id}/artifacts/#{slide.sha}"}
            />
            <%!-- A picture alone, to look at: pinched larger and dragged about
            (`data-zoom`). Its size is its layout, so moving over it is the
            browser's own scrolling. --%>
            <div data-zoom class="flex h-full touch-pan-x touch-pan-y overflow-auto p-mid">
              <img
                src={~p"/agents/#{@id}/artifacts/#{slide.sha}"}
                alt="Image from the conversation"
                class="m-auto max-h-full max-w-full rounded-lg object-contain ring-1 ring-black/10 dark:ring-white/10"
              />
            </div>
          </section>
        </div>
      </:detail>
      <:side :if={@live_action != :chat and not @alone}>
        <.about
          at="side"
          view={@view}
          naming_group={@naming_group}
          inference={@inference}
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
          person={@person.id}
          tick={@port_tick}
          origin={@origin}
          watch_url={@watch_url}
          open={@open}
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
        pictures={@pictures}
        accounts={@accounts}
        there={there(@origin, @ports)}
      >
        Nothing yet. {@agent.inference.name} starts in
        <span class="literal">{Agents.full_folder(@agent)}</span>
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
        status={@status}
        queued={@queued}
        pictures={@pictures}
        agent_id={@id}
        working={@status.phase == :working}
        doing={@status[:doing]}
        since={@status[:since]}
        tokens_k={@status[:tokens_k] || 0}
        activity={@status[:activity] || []}
        going={@going}
        account={(a = @agent && account(@accounts, @agent.account_id)) && a.name}
      />
      <%!-- The local echo lasts until the matching server card arrives. --%>
      <div :if={not @alone} id="outgoing" phx-update="ignore" aria-live="polite" class="space-y-mid">
        <template>
          <div class="pt-mid">
            <.turn_card state="sending">
              <p data-send-state class={["placard pb-minor", quiet_class()]}>Queued</p>
              <.turn_excerpt />
              <%!-- Its files stopped coming up (app.js, `send_stalled`): the
              message is kept, to try again or to send without them. --%>
              <div data-send-stalled hidden>
                <div class="flex flex-wrap items-center gap-near pt-near">
                  <span data-stalled-words class={["placard mr-auto", tone_class(:warn)]}></span>
                  <div class="flex gap-near">
                    <.button data-send-retry>Try again</.button>
                    <.button data-send-without>Send without it</.button>
                  </div>
                </div>
              </div>
            </.turn_card>
          </div>
        </template>
      </div>
      <%!-- A window showing a single turn has no composer. --%>
      <:foot :if={not @alone}>
        <.asks :if={assigns[:asks] not in [nil, []] and not @alone} asks={@asks} id={@id} />
        <%!-- What Claude waits on the person to allow takes the box's place
        until it is answered: Claude is paused on it, and nothing else here
        moves it on. The draft stays in the box, hidden. --%>
        <.proposals
          :if={assigns[:proposals] not in [nil, []]}
          proposals={@proposals}
          base={~p"/agents/#{@id}"}
          pictures={@pictures}
        />
        <form
          id="composer"
          phx-hook="Composer"
          phx-change="validate"
          phx-submit="send"
          data-agent={@id}
          data-upload-stall={stall_ms()}
          data-command-token={if @agent.inference.command_count > 0, do: @agent.inference.token}
          data-command-ready={to_string(@agent.inference.ready)}
          class={["pb-safe", assigns[:proposals] not in [nil, []] && "hidden"]}
        >
          <%!-- The stamp a send goes with (app.js): sent again after a reload,
          the same message goes once. --%>
          <input type="hidden" name="stamp" value="" data-stamp />
          <input type="hidden" name="command" value="" />
          <div class="chat-column relative">
            <p
              :for={error <- upload_errors(@uploads.files)}
              class={["pt-near text-meta", tone_class(:bad)]}
            >
              {upload_error(error)}
            </p>
            <p :if={@files_note} data-files-note class={["pt-near text-meta", tone_class(:bad)]}>
              {@files_note}
            </p>
            <div
              data-dropbox
              data-files={@uploads.files.entries != [] or @attached != []}
              class="group relative md:mb-near rounded-4xl bg-white p-near shadow-[0_6px_14px_-6px_rgb(0_0_0/0.18)] ring-1 ring-black/10 focus-within:ring-brand-iris/50 dark:bg-brand-ink-raised dark:shadow-[0_6px_14px_-6px_rgb(0_0_0/0.6)] dark:ring-white/10"
            >
              <%!-- The files going with this message, inside the box over
              what is typed. A press on one shows it whole (a web popover:
              light-dismissed, no script); × takes it out. --%>
              <div
                :if={@uploads.files.entries != [] or @attached != []}
                id="composer-files"
                class="flex flex-wrap gap-mid px-near pb-minor pt-near"
              >
                <%!-- From the Attach sheet, waiting for this message. --%>
                <%!-- Each has an id of its own: without one the page reused a
                file's box for the next file when one was taken off, and the
                ✕'s own hiding (below) stayed on it, so a file still attached
                was not shown, could not be taken off, and came back with every
                reload. --%>
                <div
                  :for={file <- @attached}
                  id={"attached-" <> file.ref}
                  class="relative min-w-0 max-w-full"
                  data-attachment
                >
                  <% path = ~p"/agents/#{@id}/attached/#{file.ref}" %>
                  <%= if Loopyard.Artifacts.image?(file.type) do %>
                    <.link
                      href={path}
                      target={unless @app, do: "_blank"}
                      rel="noopener"
                      title={file.name}
                      class="focus-ring block rounded-lg"
                    >
                      <img src={path} alt={file.name} class={thumbnail_class()} />
                    </.link>
                  <% else %>
                    <.file_chip
                      name={file.name}
                      href={if @app and Loopyard.Attached.previewable?(file), do: path}
                      delivery={:preview}
                    />
                  <% end %>
                  <.unattach event="drop_attached" ref={file.ref} name={file.name} />
                </div>
                <div
                  :for={entry <- @uploads.files.entries}
                  id={"file-" <> entry.ref}
                  class="relative min-w-0 max-w-full"
                  data-upload-entry
                  data-ref={entry.ref}
                  data-progress={entry.progress}
                  data-picture={String.starts_with?(entry.client_type || "", "image/")}
                  data-attachment
                >
                  <.dynamic_tag
                    tag_name={if @upload_previews[entry.ref], do: "a", else: "button"}
                    {if preview = @upload_previews[entry.ref],
                      do: [href: ~p"/agents/#{@id}/attached/#{preview}"],
                      else: [type: "button", popovertarget: "see-" <> entry.ref]}
                    data-preview-ref={entry.ref}
                    title={entry.client_name}
                    class="focus-ring block max-w-full rounded-lg"
                  >
                    <.live_img_preview
                      :if={String.starts_with?(entry.client_type || "", "image/")}
                      entry={entry}
                      class={thumbnail_class()}
                    />
                    <.file_chip
                      :if={not String.starts_with?(entry.client_type || "", "image/")}
                      name={entry.client_name}
                    />
                  </.dynamic_tag>
                  <div id={"see-" <> entry.ref} popover class="file-look">
                    <.live_img_preview
                      :if={String.starts_with?(entry.client_type || "", "image/")}
                      entry={entry}
                      id={"see-img-" <> entry.ref}
                      class="block max-h-[80vh] max-w-full rounded-xl object-contain"
                    />
                    <p class="truncate pt-near text-meta">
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
              <div id="composer-box" phx-update="ignore" class="-mt-near">
                <div
                  id="command-palette"
                  data-commands
                  role="group"
                  aria-label="Command picker"
                  hidden
                  class="absolute inset-x-0 bottom-full z-10 mb-near max-h-80 overflow-y-auto overscroll-contain rounded-2xl bg-white p-minor shadow-lg ring-1 ring-black/10 dark:bg-brand-ink-raised dark:ring-white/10"
                >
                </div>
                <textarea
                  name="text"
                  rows="1"
                  placeholder="Message"
                  aria-label="Message"
                  enterkeyhint="send"
                  class="block max-h-64 min-h-11 w-full resize-none rounded-t-[1.6rem] border-0 bg-transparent px-near pt-major pb-near text-lead leading-6 outline-none focus:outline-none focus:ring-0"
                ></textarea>
                <%!-- Shown by the Composer hook while a send waits for the connection. --%>
                <p data-owed hidden class={["px-near pb-minor text-meta", tone_class(:warn)]}>
                  Not connected. This sends itself when the page is back; type to take it back.
                </p>
                <%!-- What dictation has to say when it cannot hear (Composer hook). --%>
                <p
                  data-dictation-said
                  hidden
                  role="status"
                  class={["px-near pb-minor text-meta", tone_class(:warn)]}
                >
                </p>
                <%!-- In a browser on a Mac, an iPhone or an iPad: dictation is the
                app's, and the crossed-out microphone opens this page there
                (dictation.js). This line is where to get it, should nothing open. --%>
                <p
                  data-dictation-app
                  hidden
                  role="status"
                  class="px-near pb-minor text-meta text-neutral-500 dark:text-neutral-400"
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
              <div data-box-tools class="px-minor md:px-0 flex items-center justify-between">
                <%!-- A native sheet in a phone-width window; in a wide one (a
                Mac, an iPad) the menu over the box and the system's file
                panel, as in a browser. --%>
                <a
                  :if={@native_sheets}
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
                  class={[round_class(:plain), "cursor-pointer", @native_sheets && "max-md:!hidden"]}
                  title="Attach files, or drop them here"
                >
                  <.line_icon name={:plus} class="h-5 w-5" weight="2" />
                  <span class="sr-only">Attach files</span>
                  <.live_file_input upload={@uploads.files} class="sr-only" />
                </label>
                <div class="ml-auto flex items-center gap-minor">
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
                      <.line_icon name={:dictation} class="relative size-5" weight="2" />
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
                    <.line_icon name={:arrow_up} class="h-5 w-5" weight="2.4" />
                  </button>
                  <%!-- Away from the end with the box empty, Send's place is the
                  way back to the latest (app.css; the Scroll hook takes the
                  press), with the microphone on or off. --%>
                  <button
                    type="button"
                    data-bottom
                    data-box-down
                    aria-label="Go to the latest"
                    title="Go to the latest"
                    class={[
                      round_class(:ink),
                      "gap-minor"
                    ]}
                  >
                    <%!-- Something new came in below while the reader was away
                    (the Scroll hook marks it): the button says so. --%>
                    <span data-fresh-label class="text-meta font-semibold">New</span>
                    <.line_icon name={:arrow_down} class="h-5 w-5" weight="2.4" />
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

  defp proposal_expiry(%{expires_at: ms} = plan) when is_integer(ms),
    do: Map.put(plan, :expiry, until(div(ms, 1000)))

  defp proposal_expiry(plan), do: plan

  attr :proposals, :list, required: true
  attr :base, :string, required: true
  attr :pictures, :string, default: nil

  # The message box becomes the decision bar while Claude waits on the
  # person (`Loopyard.Actions`): the same place and shape, in the orange of
  # waiting on them, and nothing to do here but answer. The oldest first;
  # answered, it goes into the conversation as what was decided.
  defp proposals(assigns) do
    ~H"""
    <section id="proposals" aria-label="Decide" class="pb-safe">
      <div class="chat-column relative">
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
          class="relative mb-near rounded-4xl bg-white p-near dark:bg-brand-ink-raised"
        >
          <div class="px-mid pb-mid pt-near">
            <p class={["text-meta", tone_class(:ask)]}>
              <span class="font-semibold">
                {if p.routine, do: "Agent asks", else: "Needs your approval"}
              </span>
              <span :if={p[:expiry]}>· Expires {p.expiry}</span>
              <span :if={length(@proposals) > 1}>· 1 of {length(@proposals)}</span>
            </p>
            <p id={"proposal-title-" <> p.ref} class="pt-minor text-title font-semibold">{p.title}</p>
            <dl :if={p.rows != []} class="space-y-minor pt-mid text-lead">
              <div :for={{label, from, to} <- p.rows} class="flex flex-wrap items-baseline gap-x-mid">
                <dt class={["text-meta", quiet_class()]}>{label}</dt>
                <dd class="min-w-0">
                  <span class={["line-through decoration-1", quiet_class()]}>{from}</span>
                  <span aria-hidden="true" class={["px-minor", tone_class(:ask)]}>→</span>
                  <span class="sr-only">becomes</span>
                  <span class="font-semibold">{to}</span>
                </dd>
              </div>
            </dl>
            <div
              :if={p[:preview]}
              class="max-h-56 space-y-near overflow-y-auto overscroll-contain pt-near"
            >
              <p class={["break-words text-meta", quiet_class()]}>{p.recipient}</p>
              <p
                class="whitespace-pre-wrap break-words text-body"
                data-message-preview
                phx-no-format
              >{p.preview}</p>
            </div>
            <%!-- What goes with it, as the recipient will get it: the
            person approves the files too, not only the words. Outside the
            words' scroller, so a long message never hides one. --%>
            <div :if={p[:attachments] not in [nil, []]} data-message-attachments>
              <.attachments
                id={"proposal-" <> p.ref <> "-files"}
                files={p.attachments}
                base={@base}
                pictures={@pictures}
              />
            </div>
            <p :if={p.why} class={["pt-near text-body", quiet_class()]}>{p.why}</p>
          </div>
          <div class="flex items-center justify-between gap-mid">
            <button
              type="button"
              phx-click="decide"
              phx-value-ref={p.ref}
              phx-value-generation={p.generation}
              phx-value-answer="no"
              class={[
                "focus-ring inline-flex h-11 items-center rounded-full px-mid text-body",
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
              phx-value-generation={p.generation}
              phx-value-answer="yes"
              data-shell-feedback
              class="focus-ring inline-flex h-11 items-center gap-near rounded-full bg-brand-flame px-major text-body font-semibold text-white hover:brightness-110 dark:bg-brand-flame-bright dark:text-brand-ink"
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
      class="chat-column space-y-near pb-near"
    >
      <div
        :for={ask <- @asks}
        id={"pin-" <> dom_id(ask)}
        data-ask={dom_id(ask)}
        class="rounded-xl bg-brand-paper shadow-md dark:bg-brand-ink"
      >
        <div class={[
          ask_class(),
          "flex items-center gap-mid !px-mid !py-near sm:!py-mid",
          ask.kind == :permission && "flex-wrap gap-y-near"
        ]}>
          <%!-- One row: on a phone the question is one line, the keys and
          the conversation need the room. Allow and Deny stand under it. --%>
          <p class={[
            "min-w-0 flex-1 text-meta",
            ask.kind == :permission && "max-sm:basis-full"
          ]}>
            <span class={["block font-semibold", tone_class(:ask)]}>Waiting on you<span :if={
              ask[:task_name]
            }> · {ask.task_name}</span></span>
            <span class="line-clamp-1 sm:line-clamp-2">{ask_line(ask)}</span>
          </p>
          <span class="flex flex-none gap-near">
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
        "focus-ring group flex w-full items-center gap-mid rounded-full py-near text-meta",
        quiet_class(),
        if(@way == "earlier", do: "mb-mid", else: "mt-mid")
      ]}
    >
      <span class="h-px flex-1 bg-black/10 dark:bg-white/10" aria-hidden="true"></span>
      <span class="flex items-center gap-minor rounded-full px-mid py-minor transition-colors group-hover:bg-black/5 group-hover:text-neutral-900 dark:group-hover:bg-white/10 dark:group-hover:text-neutral-100">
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

  defp handoff?(ask), do: not is_nil(ask[:messaging])

  defp ask_line(%{kind: :permission, messaging: module} = ask) when not is_nil(module),
    do: "#{ask.harness} wants to send a message to #{LoopyardWeb.Chat.handoff_to(ask)}"

  defp ask_line(%{kind: :permission} = ask),
    do:
      "#{ask.harness} wants to use #{ask.tool}" <>
        if(ask[:description], do: ": #{ask.description}", else: "")

  defp ask_line(%{questions: [%{"question" => text} | rest]}),
    do: text <> if(rest != [], do: " (and #{length(rest)} more)", else: "")

  defp ask_line(_ask), do: "The agent has a question"

  defp thumbnail_class,
    do: "h-20 w-20 rounded-lg object-contain ring-1 ring-black/10 dark:ring-white/15"

  attr :event, :string, required: true
  attr :ref, :string, required: true
  attr :name, :string, required: true, doc: "the file's name, for its label"

  # Taking a file back off the message: a round ✕ on the attachment's
  # corner, standing out of it so it reads as the attachment's own, drawn
  # large enough to see and with a finger's reach on a phone. The file goes
  # from the box at the press: on a slow link the server's word comes only
  # after the piece of the file already on its way, seconds later, and the
  # ✕ looked like it did nothing.
  # Not one of the form's own controls (`form` names no form): LiveView turns
  # a form's buttons off while a send is on its way, and a send waiting on a
  # file that never came up left that file's ✕ off for good (2026-12-22).
  defp unattach(assigns) do
    ~H"""
    <button
      type="button"
      form="unattached"
      phx-click={
        JS.push(@event, value: %{ref: @ref})
        |> JS.hide(to: {:closest, "[data-attachment]"})
      }
      data-drop-name={@name}
      data-drop-ref={@event == "drop_file" && @ref}
      class="focus-ring tap-target absolute -right-2 -top-2 flex h-6 w-6 items-center justify-center rounded-full bg-neutral-800 text-white shadow ring-2 ring-white dark:bg-neutral-200 dark:text-neutral-900 dark:ring-brand-ink"
      aria-label={"Remove " <> @name}
      title="Remove"
    >
      <.line_icon name={:cross} class="h-3 w-3" weight="3.6" />
    </button>
    """
  end

  attr :pictures, :string, default: nil
  attr :queued, :list, required: true
  attr :status, :map, required: true
  attr :agent_id, :string, required: true
  attr :working, :boolean, required: true
  attr :doing, :any, default: nil, doc: "Claude's latest step, in a few words"
  attr :since, :any, default: nil, doc: "when the turn began, ms"
  attr :tokens_k, :integer, default: 0, doc: "tokens the turn has used so far, in thousands"
  attr :activity, :list, default: [], doc: "steps a minute, the last ten, oldest first"
  attr :going, :list, default: [], doc: "sub-agents and background commands running now"
  attr :account, :string, default: nil, doc: "the account the turn is paid from"

  # The end of the conversation while Claude works: a line that says so, with
  # Stop at its far end (nowhere near Send), and under it what has been typed
  # and not yet sent. Queued turns have a removable header until delivery.
  # "Send now" hands all of them to Claude as one message.
  defp waiting(assigns) do
    ~H"""
    <% pending = @status[:interrupt] == :pending %>
    <% next_turn = @working and @status[:steering] == false and is_nil(@status[:moving]) %>
    <section
      id="queue"
      class="space-y-mid pt-major [&:not(:has(*))]:hidden"
      aria-label="Waiting to send"
    >
      <% busy = @working or @going != [] %>
      <div
        :if={busy or @queued != [] or Enum.any?(@activity, &(&1 > 0))}
        id="working"
        data-working={@working}
        class="flex items-center gap-near md:gap-mid md:py-minor"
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
            {if busy, do: "Working in the background", else: elem(status_words(@status), 0)}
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
            <%= case @status[:interrupt] do %>
              <% :pending -> %>
                Stopping…
              <% :delayed -> %>
                Still working ·
                <.link navigate={~p"/agents/#{@agent_id}/process"} data-shell="push" class="underline">View process</.link>
              <% _ -> %>
                {@doing || "Working"}
            <% end %>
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
          title={
            if pending,
              do: "Stopping…",
              else: if(@working, do: "Stop this turn", else: "Nothing to stop")
          }
          aria-label="Stop"
          disabled={not @working or pending}
          class={[
            round_class(if @working and not pending, do: :stop, else: :idle),
            "tap-target max-md:h-9 max-md:w-9"
          ]}
        >
          <span aria-hidden="true" class="h-3 w-3 rounded-sm bg-current md:h-3.5 md:w-3.5"></span>
        </button>
      </div>
      <.turn_card
        :for={item <- @queued}
        id={"q-#{item.n}"}
        state="queued"
        data-turn-stamp={item[:stamp]}
      >
        <div class="flex items-center gap-near pb-minor">
          <p class={["placard min-w-0", quiet_class()]}>
            {cond do
              item[:sending] -> "Sending to current turn…"
              next_turn -> "Queued until this turn ends"
              true -> "Queued"
            end}
          </p>
          <button
            :if={!item[:sending]}
            type="button"
            phx-click="unsend"
            phx-value-n={item.n}
            aria-label="Remove"
            title="Remove"
            class={[
              "focus-ring tap-target -my-minor -mr-near ml-auto flex-none inline-flex h-8 w-8 items-center justify-center rounded-full",
              faint_class(),
              hover_class()
            ]}
          >
            <.line_icon name={:cross} class="h-3.5 w-3.5" weight="2.74" />
          </button>
        </div>
        <.turn_content
          item={item}
          base={"/agents/#{@agent_id}"}
          pictures={@pictures}
          at={~p"/agents/#{@agent_id}/items/#{key(item)}"}
        />
      </.turn_card>
      <div
        :if={
          @queued != [] and not Enum.any?(@queued, & &1[:sending]) and is_nil(@status[:moving]) and
            (not @working or @status[:steering] == true or
               (next_turn and @status[:online] == true and is_integer(@since)))
        }
        class="flex justify-end"
      >
        <button
          type="button"
          phx-click={if next_turn, do: "stop_and_send", else: "send_now"}
          phx-value-n={hd(@queued).n}
          phx-value-since={next_turn && @since}
          disabled={next_turn && pending}
          class={[
            "focus-ring tap-target -mr-near inline-flex min-h-9 items-center rounded-lg px-near text-meta",
            tone_class(:live),
            "hover:bg-brand-iris/10"
          ]}
        >
          <%= cond do %>
            <% next_turn and pending -> %>
              Stopping…
            <% next_turn -> %>
              {if length(@queued) == 1, do: "Stop and send", else: "Stop and send all"}
            <% true -> %>
              Send {if length(@queued) == 1, do: "it", else: "these"} now
          <% end %>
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
  attr :person, :string, default: nil, doc: "the reader's id: whom a port's links are for"
  attr :tick, :integer, default: 0, doc: "when the ports' links were made"
  attr :origin, :string, default: ""
  attr :watch_url, :string, default: nil
  attr :open, :boolean, default: false
  attr :naming_group, :boolean, default: false, doc: "a box for a new group in the menu's place"

  attr :inference, :any, default: nil, doc: "the session, for its diagnostics"

  attr :view, :string,
    default: "both",
    doc: "the right column's view: machine, inference, agent; both is the first two"

  attr :socket, :any, default: nil, doc: "for the line of what it takes, beside the conversation"

  # About the agent and what can be done to it. The same parts are the panel
  # under the bar on a small screen and the right column on a wide one, in
  # four groups, most wanted first: what it is; what is live in it now; what
  # it has used; what is set. Each group is a `section` (one spacing between
  # groups, owned there); every word sits on the rows' left edge.
  defp about(assigns) do
    totals = Loopyard.Fleet.day_totals(assigns.spent, Loopyard.now())
    account = account(assigns.accounts, assigns.agent.account_id)

    assigns =
      assign(assigns,
        account: account,
        machine: assigns.agent.machine_id && Loopyard.Machines.get(assigns.agent.machine_id),
        groups: Agents.groups(),
        windows: if(account, do: Accounts.windows(account), else: []),
        # This agent's own spend, said as such (the bars above are the
        # account's).
        used: (totals.usd > 0 or totals.tokens > 0) && totals,
        api_estimate: api_cost(totals.usd, totals.unpriced, totals.tokens),
        account_state: account && account_word(account),
        choices: LoopyardWeb.AgentAccountLive.choices(assigns.accounts)
      )

    ~H"""
    <div class={if(@at == "panel", do: "px-minor pb-near pt-minor", else: "px-mid pb-major pt-mid")}>
      <%!-- The column is one set of parts (`LoopyardWeb.UI.Panel`): groups
      that say what they are on their first line, rows of word | picture |
      figure, grey and calm unless something needs a person, and every
      value that can be changed a tap that opens where it is changed. --%>
      <%!-- The name is the column's title, renamed where it stands, and the
      state under it in its own colour, as every column's head has it. --%>
      <%!-- The Machine view is headed by the machine, and whose it is here. --%>
      <.column_head :if={@at != "panel" and @view == "machine" and @machine} class="pb-mid">
        <.link
          id="machine-head"
          navigate={~p"/machines/#{@machine.id}"}
          data-shell="push"
          class="focus-ring rounded"
        >
          {@machine.name || @machine.id}
        </.link>
        <:mark><.line_icon name={:laptop} class="size-5" /></:mark>
        <%!-- What it is, as its maker names it: a second Mac of the same
        name is told apart by it. Nothing when its runner has not said. --%>
        <:sub :if={machine_made(Loopyard.Machines.facts(@machine.id)) != ""}>
          <span class={quiet_class()}>{machine_made(Loopyard.Machines.facts(@machine.id))}</span>
        </:sub>
      </.column_head>
      <.column_head :if={@at != "panel" and (@view != "machine" or !@machine)} class="pb-mid">
        <.edit_in_place
          id={"title-rename-" <> @at}
          name="name"
          value={@agent.name}
          event="rename"
          label="Agent name"
          class="text-lead font-semibold"
        >
          <input type="hidden" name="group" value={@agent.group} />
        </.edit_in_place>
        <:mark>
          <LoopyardWeb.UI.Rail.agent_mark tone={elem(status_words(@status, @account), 1)} />
        </:mark>
        <%!-- Its state in words: the mark beside the name already draws it. --%>
        <:sub>
          <span class={tone_class(elem(status_words(@status, @account), 1))}>
            {elem(status_words(@status, @account), 0)}
          </span>
        </:sub>
        <:action>
          <%!-- Its settings, from the column's top right corner. The app has
          the gear in its toolbar instead (`in-toolbar` hides this one there),
          and its column of details is a page that draws none. --%>
          <.link
            :if={!@pane and @view == "both"}
            navigate={~p"/agents/#{@id}/settings"}
            data-shell="window"
            id="column-settings"
            title="Agent settings"
            aria-label="Agent settings"
            class={[
              "in-toolbar focus-ring tap-target -mr-minor inline-flex h-9 w-9 flex-none items-center justify-center rounded-lg",
              quiet_class(),
              hover_class()
            ]}
          >
            <.gear_icon class="h-5 w-5" />
          </.link>
        </:action>
      </.column_head>
      <%!-- Its day, under its name: the hours drawn as its row on the left
      draws its minutes, and what they came to. --%>
      <.agent_day
        :if={@at != "panel" and @view != "machine"}
        spent={@spent}
        live={@status.phase == :working}
      />
      <%!-- Sub-agents are the model's work; background commands are
      processes on the machine, with its dev servers. --%>
      <.running_now
        :if={@at != "panel" and @view in ~w(both inference)}
        kinds={if @view == "both", do: ~w(agents commands)a, else: [:agents]}
        id={@id}
        name={@agent.name}
        going={@going}
        links={@links}
        origin={@origin}
      />
      <.running_now
        :if={@at != "panel" and @view == "machine"}
        kinds={[:commands]}
        id={@id}
        name={@agent.name}
        going={@going}
        links={@links}
        origin={@origin}
      />
      <.dev_servers
        :if={@at != "panel" and @view in ~w(both machine)}
        at={@at}
        ports={@ports}
        origin={@origin}
        person={@person}
        tick={@tick}
      />
      <%!-- Live machine usage belongs in the inspector. --%>
      <div :if={@socket && @at != "panel" && @view in ~w(both machine)} class="contents">
        {live_render(@socket, LoopyardWeb.AgentVitalsLive,
          id: "agent-vitals-" <> @id,
          session: %{
            "id" => @id,
            "path" => Agents.full_folder(@agent),
            "machine" => @agent.machine_id
          },
          container: {:div, class: "empty:hidden"}
        )}
      </div>
      <%!-- What it draws on: the account, named on the group's line, opens
      every account, where the agent is moved. Beside the conversation on a
      wide screen; in the panel only where there is no right column. --%>
      <.panel_group
        :if={@at != "panel" and @view in ~w(both inference)}
        id={"inference-" <> @at}
        label="Inference"
        class="pt-apart"
      >
        <%!-- The account it draws on, a row like Model and Effort: its menu
        moves the agent to another, and leads to the account's own page. --%>
        <.panel_fact
          :if={@account}
          id={"inference-" <> @at <> "-account"}
          label="Account"
          popover={"inference-" <> @at <> "-pop"}
          title="Every account, and moving this agent"
        >
          {moving_words(@account, @accounts, @status[:moving])}
        </.panel_fact>
        <.panel_popover :if={@account} id={"inference-" <> @at <> "-pop"} role="menu">
          <.account_choices
            label="Move this agent to"
            rows={@choices}
            current={@account.id}
            moving={@status[:moving]}
            working={@status.phase == :working}
            popover={"inference-" <> @at <> "-pop"}
          />
          <%!-- The account's own page: its limits and every agent on it. --%>
          <.menu_group>
            <.menu_item
              id={"inference-" <> @at <> "-account-page"}
              href={~p"/accounts/#{@account.id}"}
              data-phx-link="redirect"
              data-phx-link-state="push"
              data-shell="push"
            >
              <:icon><.line_icon name={:usage} class="size-4" weight="2" /></:icon>
              About {@account.name}
            </.menu_item>
          </.menu_group>
        </.panel_popover>
        <%!-- The model it thinks with, and how hard: two rows, each its own
        plain menu, so one is changed without the other in the way. --%>
        <.panel_fact
          :if={@at != "panel" and @view in ~w(both inference) and !@agent.inference.draining}
          label="Model"
          popover={"model-" <> @at <> "-pop"}
          data-runs-on
        >
          {model_label(@models, @agent.model, @model_now) || "Default"}
        </.panel_fact>
        <.panel_fact
          :if={
            @at != "panel" and @view in ~w(both inference) and !@agent.inference.draining and
              @agent.inference.efforts != []
          }
          label="Effort"
          popover={"effort-" <> @at <> "-pop"}
        >
          {effort_label(@agent.effort, @effort_now)}
        </.panel_fact>
        <.panel_stat
          :for={window <- windows_in_order(@windows)}
          label={first_up(window_name(window.name))}
          used={window.used}
          figure={"#{percent_text(window.used)}%"}
          tone={window_alarm(window)}
          limit={window.name}
          title={until(window.resets_at) && "Resets " <> until(window.resets_at)}
          data-window={window.name}
        />
        <.panel_stat
          :if={@account_state}
          label="Plan"
          figure={elem(@account_state, 0)}
          tone={elem(@account_state, 1)}
        />
      </.panel_group>
      <.model_menus
        :if={@at != "panel" and @view in ~w(both inference) and !@agent.inference.draining}
        at={@at}
        agent={@agent}
        models={@models}
        model_now={@model_now}
        effort_now={@effort_now}
      />

      <%!-- What the conversation shows: each run of steps as one line, or
      every step with what it was given and gave back. --%>
      <.panel_group
        :if={@at != "panel" and @view == "both"}
        label="Conversation"
        id="conversation-look"
      >
        <.panel_fact label="Steps" popover="steps-pop">
          {if @open, do: "Every step", else: "Summarised"}
        </.panel_fact>
      </.panel_group>
      <.panel_popover :if={@at != "panel" and @view == "both"} id="steps-pop" role="menu">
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
      </.panel_popover>

      <%!-- The column's Agent view: the same groups and rows as its other
      views, every setting a row that opens where it is changed. --%>
      <.agent_view
        :if={@at != "panel" and @view in ~w(inference machine)}
        part={@view}
        id={@id}
        at={@at}
        agent={@agent}
        status={@status}
        inference={@inference}
        groups={@groups}
        naming_group={@naming_group}
        open={@open}
        watch_url={@watch_url}
      />
      <div
        :if={@at == "panel"}
        id="panel"
        class="grid min-w-0 items-start gap-major pt-major md:grid-cols-2 md:gap-apart xl:grid-cols-3"
      >
        <%!-- Columns that stack on their own, so a long one (Inference)
        leaves no hole beside a short one: two from a tablet's width, three
        on a wide window. A phone has one, in the order that matters there
        (`contents` lets `order` reach the groups). --%>
        <div class={[
          "flex min-w-0 flex-col gap-major",
          @at == "panel" && "max-md:contents md:gap-apart"
        ]}>
          <.settings_group title="Agent">
            <%!-- The name is changed where it stands: typed over, and kept a
            moment after the typing stops, on Enter, or on leaving the field.
            No button beside it. Kept only on leaving, a sheet closed by the
            app's own Done went with the field still in focus, and the new
            name with it. --%>
            <%!-- The group is only where the name sits in the sidebar, so
            it is part of the name: a menu before it, `Loopyard / name`. "New
            group…" puts a box in the menu's place, kept on Enter or leaving.
            The name is changed where it stands: typed over, and kept a moment
            after the typing stops, on Enter, or on leaving the field. No
            button beside it. Kept only on leaving, a sheet closed by the app's
            own Done went with the field still in focus, and the new name with
            it. --%>
            <.name_form at={@at} agent={@agent} groups={@groups} naming_group={@naming_group} boxed />
          </.settings_group>
          <.settings_group title="Conversation" class="max-md:order-1">
            <.settings_field id="setting-tools-panel" label="Steps">
              <form id={"open-tools-" <> @at} phx-change="open_tools">
                <.choice
                  quiet
                  label="Steps"
                  compact
                  name="open"
                  value={to_string(@open)}
                  options={[{"Summarised", "false"}, {"Every step", "true"}]}
                />
              </form>
            </.settings_field>
            <.settings_field id="setting-approve-panel" label="Changes it asks for">
              <.note small class="pb-mid">
                Allow routine changes automatically or review each request. Other actions always need approval.
              </.note>
              <form id={"auto-approve-" <> @at} phx-change="auto_approve">
                <.choice
                  quiet
                  label="Changes the agent asks for"
                  name="auto"
                  value={to_string(@agent.auto_approve == true)}
                  options={[{"Ask me", "false"}, {"Make routine ones", "true"}]}
                />
              </form>
            </.settings_field>
          </.settings_group>
        </div>
        <.settings_group :if={@at == "panel"} title="Inference">
          <p :if={@used} class={["text-meta tabular-nums", quiet_class()]}>
            Last 24 hours · {count(@used.tokens)} tokens<span :if={@api_estimate}> · API estimate {@api_estimate}</span>
          </p>
          <.settings_field id="setting-account-panel" label="Account">
            <.note :if={length(@accounts) < 2}>
              <.text_link navigate={~p"/accounts/new"}>Add an account</.text_link>
            </.note>
            <%!-- The same menu the Inference group opens: every account with
            its week as a bar, so they are compared at a glance, the one in
            use ticked. Choosing another starts an account handoff. --%>
            <.account_choices
              :if={@choices != []}
              rows={@choices}
              current={@agent.account_id || ""}
              moving={@status[:moving]}
              working={@status.phase == :working}
            />
          </.settings_field>
          <.settings_field :if={not @agent.inference.draining} id="setting-model-panel" label="Model">
            <form id={"model-" <> @at} phx-change="model">
              <input type="hidden" name="generation" value={@agent.inference.token} />
              <.choice
                label="Model"
                quiet
                name="model"
                value={chosen(@models, @agent.model, @model_now)}
                options={
                  for {name, value} <- model_choices(@models, @agent.model),
                      do:
                        {name <>
                           if(LoopyardWeb.Models.model_out(@agent, name),
                             do: " · limit reached",
                             else: ""
                           ), value}
                }
              />
            </form>
          </.settings_field>
          <.settings_field
            :if={@agent.inference.efforts != []}
            id="setting-effort-panel"
            label="Effort"
          >
            <form id={"effort-" <> @at} phx-change="effort">
              <input type="hidden" name="generation" value={@agent.inference.token} />
              <.choice
                label="Effort"
                compact
                quiet
                name="effort"
                value={@agent.effort || @effort_now}
                options={for e <- @agent.inference.efforts, do: {effort_name(e), e}}
              />
            </form>
            <.note :if={@status.phase == :working} small quiet class="pt-mid">
              Applies to the next message.
            </.note>
          </.settings_field>
          <.live_component
            :if={@agent.inference.controls != []}
            module={LoopyardWeb.SessionControls}
            id="setting-session-panel"
            agent_id={@agent.id}
            session={@agent.inference}
            size="text-body"
          />
        </.settings_group>
        <div class={[
          "grid min-w-0 gap-major",
          @at == "panel" &&
            "max-md:contents md:col-span-2 md:grid-cols-2 md:gap-apart xl:col-span-1 xl:grid-cols-1 xl:content-start"
        ]}>
          <.settings_group title="Sharing" class="max-md:order-2">
            <.settings_field
              id="setting-watch-panel"
              label={"Watch links · #{watching(@agent.watch || [])}"}
            >
              <.note small class="pb-mid">
                A watch link lets someone follow this agent as it works, without signing in. They see everything in the conversation and can press nothing.
              </.note>
              <div :if={@watch_url} class="pb-mid">
                <.input
                  id={if @at == "panel", do: "watch-url", else: "watch-url-side"}
                  name="watch_url"
                  value={@watch_url}
                  literal
                  readonly
                  aria-label="The new watch link"
                />
                <.note small quiet class="pt-minor">
                  Copy it now. It is not kept, so it cannot be shown again.
                </.note>
              </div>
              <ul class="space-y-near pb-mid">
                <li :for={link <- @agent.watch || []} class="flex items-center gap-mid">
                  <p class="min-w-0 flex-1 text-body">Made {ago(link["at"])}</p>
                  <.button phx-click="unwatch" phx-value-id={link["id"]}>End it</.button>
                </li>
              </ul>
              <.button phx-click="watch_link">Make a watch link</.button>
            </.settings_field>
          </.settings_group>
          <.settings_group title="Window" class="hidden md:block">
            <div class={box_class()}>
              <%!-- The conversation alone, to set beside others; no use on a phone. --%>
              <.setting
                row="window"
                label="Chat only"
                value="New window"
                window={~p"/agents/#{@id}/chat"}
                at={@at}
              />
            </div>
          </.settings_group>
        </div>
        <%!-- The way to be rid of the agent, at the end of its settings where
        it is looked for, apart from the rows and asked about before it is
        done. (It is on the process's page too.) --%>
        <.ruled class={@at == "panel" && "max-md:order-3 md:col-span-2 xl:col-span-3"}>
          <.button
            id={"archive-" <> @at}
            kind={:danger}
            phx-click="archive"
            data-confirm={"Archive #{@agent.name}? Its process is stopped and it leaves the list."}
          >
            Archive agent
          </.button>
        </.ruled>
      </div>
    </div>
    """
  end

  attr :at, :string, required: true
  attr :agent, :map, required: true
  attr :models, :list, required: true
  attr :model_now, :string, default: nil
  attr :effort_now, :string, default: nil

  # The Model and Effort rows' menus: plain lists, the one in force ticked.
  # Models: the newest of each family, and the older behind More models,
  # by name (`LoopyardWeb.Models.newest_first/2`).
  defp model_menus(assigns) do
    model = chosen(assigns.models, assigns.agent.model, assigns.model_now)
    shown = if model in [nil, ""], do: assigns.model_now, else: model

    {newest, older} =
      for(
        {name, value} <- model_choices(assigns.models, shown),
        do: %{
          title: name,
          value: value,
          limit: model_out(assigns.agent, name),
          line: model_line(assigns.models, value)
        }
      )
      |> LoopyardWeb.Models.newest_first(shown)

    assigns =
      assign(assigns,
        newest: newest,
        older: older,
        model: shown,
        effort: assigns.agent.effort || assigns.effort_now,
        token: assigns.agent.inference.token,
        model_pop: "model-" <> assigns.at <> "-pop",
        effort_pop: "effort-" <> assigns.at <> "-pop"
      )

    ~H"""
    <.panel_popover id={@model_pop} role="menu" aria-label="Model">
      <.menu_group>
        <.model_choice :for={c <- @newest} choice={c} model={@model} token={@token} pop={@model_pop} />
        <.menu_choice
          :if={@older != []}
          id={@model_pop <> "-more"}
          phx-click={
            JS.toggle(to: "#" <> @model_pop <> "-older")
            |> JS.hide(to: "#" <> @model_pop <> "-more")
          }
        >
          More models…
        </.menu_choice>
      </.menu_group>
      <div :if={@older != []} id={@model_pop <> "-older"} class="hidden">
        <.menu_group label="Older models">
          <.model_choice :for={c <- @older} choice={c} model={@model} token={@token} pop={@model_pop} />
        </.menu_group>
      </div>
    </.panel_popover>
    <.panel_popover :if={@agent.inference.efforts != []} id={@effort_pop} role="menu">
      <.menu_group label="Effort">
        <.menu_choice
          :for={effort <- @agent.inference.efforts}
          on={effort == @effort}
          phx-click={JS.push("effort", value: %{generation: @token, effort: effort})}
          popovertarget={@effort_pop}
          popovertargetaction="hide"
        >
          <:icon><.effort_level levels={@agent.inference.efforts} value={effort} /></:icon>
          {effort_name(effort)}
        </.menu_choice>
      </.menu_group>
    </.panel_popover>
    """
  end

  attr :choice, :map, required: true
  attr :model, :string, default: nil
  attr :token, :any, required: true
  attr :pop, :string, required: true

  defp model_choice(assigns) do
    ~H"""
    <.menu_choice
      on={@choice.value == @model}
      disabled={@choice.value != @model and !!@choice.limit}
      sub={@choice.limit || @choice[:line]}
      phx-click={JS.push("model", value: %{generation: @token, model: @choice.value})}
      popovertarget={@pop}
      popovertargetaction="hide"
    >
      {@choice.title}
    </.menu_choice>
    """
  end

  attr :id, :string, required: true
  attr :going, :list, required: true
  attr :links, :any, required: true
  attr :origin, :string, required: true
  attr :kinds, :list, default: [:agents, :commands], doc: "`:agents`, `:commands`: which to show"

  attr :name, :string,
    default: nil,
    doc: "the agent's name: whose a command is, when not a sub-agent's"

  # What the agent has going right now, under its day: its sub-agents and
  # background commands, each kind a group of its own; each row one height
  # (`panel_item`), as every other group's.
  defp running_now(assigns) do
    ~H"""
    <.panel_group
      :for={{label, tasks} <- going_groups(@going, @kinds)}
      label={label}
      identity={to_string(length(tasks))}
      data-going-group
    >
      <.going_row
        :for={task <- tasks}
        task={task}
        id={@id}
        links={@links}
        origin={@origin}
        by={!task.agent && started_by(task, @going, @name)}
      />
    </.panel_group>
    """
  end

  attr :at, :string, required: true
  attr :ports, :list, required: true
  attr :origin, :string, required: true
  attr :person, :any, default: nil
  attr :tick, :any, default: nil

  # The dev servers in the agent's folder. They are the machine's to serve,
  # not the model's, so they are in the machine view, under its name.
  defp dev_servers(assigns) do
    ~H"""
    <.panel_group
      :if={@ports != []}
      id={@at <> "-ports"}
      label="Dev servers"
      identity={to_string(length(@ports))}
    >
      <%= for port <- @ports, host = LoopyardWeb.PortsLive.host(@origin) do %>
        <.panel_item
          id={"#{@at}-port-#{port.listen}"}
          popover={"#{@at}-port-#{port.listen}-pop"}
          detail={"port #{port.port}"}
        >
          <:icon><.line_icon name={:globe} class="size-4" /></:icon>
          {port.name || "Port #{port.port}"}
        </.panel_item>
        <.port_menu
          id={"#{@at}-port-#{port.listen}-pop"}
          port={port}
          host={host}
          person={@person}
          tick={@tick}
        />
      <% end %>
    </.panel_group>
    """
  end

  attr :id, :string, required: true
  attr :port, :map, required: true
  attr :host, :string, required: true
  attr :person, :any, default: nil
  attr :tick, :any, default: nil

  # A dev server's ways in, in a menu under its row: here (the app's own
  # browser window), a browser of the person's own, or a link to copy; its
  # address over them, and what a copied link does under them.
  defp port_menu(assigns) do
    host = assigns.host
    listen = assigns.port.listen

    assigns =
      assign(assigns,
        at: Loopyard.Ports.reach(host, listen),
        here: Loopyard.Ports.open_link(host, listen, assigns.person, assigns.tick),
        links:
          if(assigns.person,
            do:
              LoopyardWeb.UI.browser_links(
                host,
                listen,
                assigns.person,
                assigns.tick,
                assigns.port[:public_until]
              ),
            else: %{open: nil, copy: nil, cert: nil}
          )
      )

    ~H"""
    <.panel_popover id={@id} role="menu">
      <.menu_group label={URI.parse(@at).authority} keep_label>
        <.menu_item
          id={@id <> "-here"}
          href={@here || @at <> "/"}
          target="_blank"
          rel="noopener"
          popovertarget={@id}
          popovertargetaction="hide"
        >
          <:icon><.line_icon name={:window} class="size-4" weight="2" /></:icon>
          Open
        </.menu_item>
        <.menu_item
          :if={@links.open}
          id={@id <> "-browser"}
          href={@links.open}
          target="_blank"
          rel="noopener noreferrer"
          data-shell="external"
          popovertarget={@id}
          popovertargetaction="hide"
        >
          <:icon><.line_icon name={:browser} class="size-4" weight="2" /></:icon>
          Open in browser
        </.menu_item>
        <.menu_item :if={@links.copy} id={@id <> "-copy"} phx-hook="Copy" data-text={@links.copy}>
          <:icon><.line_icon name={:copy} class="size-4" weight="2" /></:icon>
          Copy link
        </.menu_item>
        <%!-- Its own page: who serves it, what it leads to, sharing it. --%>
        <.menu_item
          id={@id <> "-page"}
          href={~p"/ports/#{@port.listen}"}
          data-phx-link="redirect"
          data-phx-link-state="push"
          data-shell="push"
        >
          <:icon><.line_icon name={:plug} class="size-4" weight="2" /></:icon>
          About this port
        </.menu_item>
      </.menu_group>
      <p
        :if={@links.copy && !@port[:public_until]}
        class={["px-mid pb-near pt-minor text-meta", quiet_class()]}
      >
        A copied link opens it once, in any browser, for a few minutes.
      </p>
      <p :if={@port[:public_until]} class={["px-mid pb-near pt-minor text-meta", tone_class(:live)]}>
        Anyone with the link can open it, for {LoopyardWeb.UI.public_left(@port.public_until)} more.
      </p>
      <p :if={@links.cert == :own_key} class={["px-mid pb-near text-meta", quiet_class()]}>
        Your browser will warn about this address: its certificate is this server's own.
      </p>
    </.panel_popover>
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

  # Who started a command: the sub-agent whose call it was (by what it was
  # sent to do), one gone since, or the agent itself.
  defp started_by(%{by: by}, going, _name) when is_binary(by) do
    case Enum.find(going, &(&1.agent and &1.tool == by)) do
      %{description: what} when is_binary(what) -> "By the sub-agent: " <> what
      _ -> "By a sub-agent"
    end
  end

  defp started_by(_task, _going, name) when is_binary(name), do: "By " <> name
  defp started_by(_task, _going, _name), do: nil

  defp going_groups(going, kinds) do
    {agents, commands} = Enum.split_with(going, & &1.agent)

    [{:agents, "Sub-agents", agents}, {:commands, "Background commands", commands}]
    |> Enum.filter(fn {kind, _label, tasks} -> kind in kinds and tasks != [] end)
    |> Enum.map(fn {_kind, label, tasks} -> {label, tasks} end)
  end

  attr :task, :map, required: true
  attr :id, :string, required: true
  attr :links, :map, required: true
  attr :origin, :string, required: true
  attr :by, :any, default: nil, doc: "who started it, said under it"

  # One thing running now, as a line: what kind it is drawn at its head (a
  # sub-agent as the mark, a command as a prompt), what the agent said it
  # was for, and the way in to watch it: a window of its own, as from its row
  # in the conversation (`Chat.step_row`), with the same sign. Under it, the
  # address it serves.
  defp going_row(assigns) do
    assigns = assign(assigns, :served, link_to(assigns.origin, assigns.links[assigns.task.tool]))

    ~H"""
    <.panel_item
      href={~p"/agents/#{@id}/tasks/#{@task.tool}"}
      target="_blank"
      data-shell="window"
      data-going
      title="Open in a window of its own"
      sub={@by || nil}
      sign={:window}
    >
      <:icon>
        <span :if={@task.agent} class={["flex", tone_class(:live)]}>
          <Brand.mark class="size-4" />
        </span>
        <.line_icon :if={!@task.agent} name={:terminal} class="size-4" weight="2.16" />
      </:icon>
      {@task.description}
    </.panel_item>
    <.panel_item
      :if={@served not in [nil, ""]}
      href={@served}
      target="_blank"
      rel="noopener"
      data-shell="external"
      mono
      sign={:window}
    >
      <:icon><.line_icon name={:globe} class="size-4" /></:icon>
      {@served}
    </.panel_item>
    """
  end

  defp watching([]), do: "None"
  defp watching([_]), do: "1 link"
  defp watching(links), do: "#{length(links)} links"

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

  attr :models, :list, required: true
  attr :agent, :map, required: true
  attr :model_now, :any, required: true
  attr :effort_now, :any, required: true

  attr :accounts, :list, required: true
  attr :status, :map, required: true

  attr :spent, :list, required: true
  attr :class, :any, default: nil
  attr :toolbar, :any, default: nil, doc: "`compact`: the app draws it in a phone's bar only"

  # One short name in the bar. Hyperkit clicks this same button and
  # presents the choice as its own page, rendered by ModelLive.
  defp using_menu(assigns) do
    name = model_label(assigns.models, assigns.agent.model, assigns.model_now) || "Model"
    assigns = assign(assigns, :name, name)

    ~H"""
    <button
      type="button"
      id="using"
      aria-label={"Resources, " <> @name}
      aria-haspopup="dialog"
      popovertarget="using-menu"
      style="anchor-name: --using-menu"
      title="Model, effort, account and machine"
      data-shell-item="resources"
      data-shell-toolbar={@toolbar}
      data-shell-label={@name}
      data-shell="popover"
      data-shell-href={~p"/agents/#{@agent.id}/model"}
      class={[
        "focus-ring flex min-h-11 min-w-0 items-center gap-minor rounded-lg px-near text-body font-medium",
        quiet_class(),
        hover_class(),
        @class
      ]}
    >
      <span class="truncate">{@name}</span>
      <.line_icon name={:down} class="h-3.5 w-3.5 shrink-0" weight="2" />
    </button>
    <.panel_popover id="using-menu" role="dialog" aria-label="Resources" data-toolbar-popover>
      <.model_picker
        target="using-menu"
        agent={@agent}
        models={@models}
        model_now={@model_now}
        effort_now={@effort_now}
        accounts={@accounts}
        status={@status}
        spent={@spent}
      />
    </.panel_popover>
    """
  end

  attr :id, :string, required: true
  attr :at, :string, required: true
  attr :agent, :map, required: true
  attr :status, :map, required: true
  attr :inference, :any, default: nil
  attr :groups, :list, required: true
  attr :naming_group, :boolean, default: false
  attr :open, :boolean, default: false
  attr :watch_url, :string, default: nil
  attr :part, :string, required: true, doc: "`inference` or `machine`: which view of the column"

  # The agent's own rows, in the column's own parts (a group's label, rows
  # of word | value). The model view is all about the model: how the
  # conversation shows and what it may change. Everything else goes with
  # the machine: its process, its group, who may watch, and archiving it
  # last.
  defp agent_view(assigns) do
    assigns =
      assign(assigns,
        can_control:
          assigns.status.online and assigns.status.phase in [:ready, :working] and
            is_nil(assigns.status.moving),
        harness: assigns.inference && LoopyardWeb.SessionDiagnostics.harness(assigns.inference),
        watching: length(assigns.agent.watch || [])
      )

    ~H"""
    <div id={"agent-view-" <> @part}>
      <.panel_group :if={@part == "machine"} id="agent-process" label="Process" class="!pt-apart">
        <.panel_fact :if={@harness && elem(@harness, 0)} label="Runs">
          {elem(@harness, 0)}
        </.panel_fact>
        <.panel_stat
          :if={@harness && @status.phase != :idle}
          label="Tools"
          figure={elem(@harness, 1) |> String.replace_prefix("Tools ", "") |> first_up()}
          tone={elem(@harness, 2) == :down && :bad}
        />
        <.panel_stat :if={@status.phase == :idle} label="State" figure="Stopped" />
        <.panel_fact label="Activity" navigate={~p"/agents/#{@id}/process"} shell="window">
          Commands and output
        </.panel_fact>
        <.panel_fact label="Files" navigate={~p"/agents/#{@id}/files"} shell="window">
          {files_word(@id)}
        </.panel_fact>
        <div class="col-span-3 flex flex-wrap gap-near pt-near">
          <.button
            :for={
              {action, label, confirm} <- [
                {"restart", "Restart",
                 "Restart #{@agent.name}? This ends active work and reopens the same conversation without sending a message."},
                {"stop", "Stop",
                 "Stop #{@agent.name}? Active work ends. Your next message starts a new process."}
              ]
            }
            id={"agent-" <> action}
            disabled={!@can_control}
            phx-click="process"
            phx-value-action={action}
            phx-value-proc={Agents.proc_id(@agent)}
            data-confirm={confirm}
            small
          >{label}</.button>
        </div>
        <div :if={@inference} class="col-span-3">
          <LoopyardWeb.SessionDiagnostics.diagnostics session={@inference} compact />
        </div>
      </.panel_group>

      <%!-- Its name is changed in the column's head; here, the group it
      sits under in the sidebar, a row like every other, picked from a menu,
      then who may watch it; archiving it is last, under them. --%>
      <.panel_group :if={@part == "machine"} id="agent-name" label="Agent">
        <form
          :if={@naming_group}
          id="group-new-form"
          phx-submit="rename"
          phx-change="rename"
          class="col-span-3 flex min-h-8 items-center gap-mid text-body"
        >
          <label for="group-new-side" class={["flex-none", quiet_class()]}>Group</label>
          <input
            id="group-new-side"
            name="group"
            value=""
            placeholder="New group"
            autocomplete="off"
            phx-debounce="blur"
            phx-mounted={JS.focus()}
            class="focus-ring min-w-0 flex-1 rounded-sm bg-transparent px-minor text-right"
          />
        </form>
        <.panel_fact :if={!@naming_group} id="agent-group" label="Group" popover="side-group-pop">
          {@agent.group || "No group"}
        </.panel_fact>
        <.panel_stat
          label="Watching"
          figure={
            if @watching == 0,
              do: "No links",
              else: "#{@watching} #{if @watching == 1, do: "link", else: "links"}"
          }
          title="A watch link lets someone follow this agent as it works, without signing in. They see the conversation and can press nothing."
        />
        <div :if={@watch_url} class="col-span-3 space-y-minor pt-near">
          <.input
            id="watch-url-side"
            name="watch_url"
            value={@watch_url}
            literal
            readonly
            aria-label="The new watch link"
          />
          <p class={["text-meta", quiet_class()]}>Copy it now: it is not shown again.</p>
        </div>
        <div
          :for={link <- @agent.watch || []}
          class="col-span-3 grid min-h-9 grid-cols-subgrid items-center"
        >
          <span class={["col-span-2 truncate", quiet_class()]}>Made {ago(link["at"])}</span>
          <button
            type="button"
            phx-click="unwatch"
            phx-value-id={link["id"]}
            class={[
              "focus-ring justify-self-end rounded-md px-near py-minor text-right",
              hover_class()
            ]}
          >
            End it
          </button>
        </div>
        <div class="col-span-3 pt-near">
          <.button phx-click="watch_link" small>Make a watch link</.button>
        </div>
      </.panel_group>
      <.panel_popover :if={@part == "machine"} id="side-group-pop" role="menu">
        <.menu_group label="Group in the sidebar">
          <.menu_choice
            on={!@agent.group}
            phx-click={JS.push("rename", value: %{"group" => ""})}
            popovertarget="side-group-pop"
            popovertargetaction="hide"
          >
            No group
          </.menu_choice>
          <.menu_choice
            :for={group <- @groups}
            on={group == @agent.group}
            phx-click={JS.push("rename", value: %{"group" => group})}
            popovertarget="side-group-pop"
            popovertargetaction="hide"
          >
            {group}
          </.menu_choice>
          <.menu_choice
            phx-click={JS.push("rename", value: %{"group" => new_group()})}
            popovertarget="side-group-pop"
            popovertargetaction="hide"
          >
            New group…
          </.menu_choice>
        </.menu_group>
      </.panel_popover>

      <.panel_group
        :if={@part == "inference"}
        id="agent-conversation"
        label="Conversation"
        class="!pt-apart"
      >
        <.panel_fact label="Steps" popover="side-steps-pop">
          {if @open, do: "Every step", else: "Summarised"}
        </.panel_fact>
        <.panel_fact label="Changes" popover="side-approve-pop">
          {if @agent.auto_approve == true, do: "Routine ones made", else: "Ask me"}
        </.panel_fact>
      </.panel_group>
      <.panel_popover :if={@part == "inference"} id="side-steps-pop" role="menu">
        <.menu_group label="Steps">
          <.menu_choice
            on={!@open}
            sub="A run of steps is one line; open it to see each"
            phx-click={JS.push("open_tools", value: %{"open" => "false"})}
            popovertarget="side-steps-pop"
            popovertargetaction="hide"
          >
            Summarised
          </.menu_choice>
          <.menu_choice
            on={@open}
            sub="Each command and edit, with what it gave back"
            phx-click={JS.push("open_tools", value: %{"open" => "true"})}
            popovertarget="side-steps-pop"
            popovertargetaction="hide"
          >
            Every step
          </.menu_choice>
        </.menu_group>
      </.panel_popover>
      <.panel_popover :if={@part == "inference"} id="side-approve-pop" role="menu">
        <.menu_group label="Changes it asks for">
          <.menu_choice
            on={@agent.auto_approve != true}
            sub="Each request waits for you"
            phx-click={JS.push("auto_approve", value: %{"auto" => "false"})}
            popovertarget="side-approve-pop"
            popovertargetaction="hide"
          >
            Ask me
          </.menu_choice>
          <.menu_choice
            on={@agent.auto_approve == true}
            sub="Routine ones are made; other actions still ask"
            phx-click={JS.push("auto_approve", value: %{"auto" => "true"})}
            popovertarget="side-approve-pop"
            popovertargetaction="hide"
          >
            Make routine ones
          </.menu_choice>
        </.menu_group>
      </.panel_popover>

      <.ruled :if={@part == "machine"} class="mx-mid mt-major">
        <.button
          id={"archive-" <> @at}
          kind={:danger}
          small
          phx-click="archive"
          data-confirm={"Archive #{@agent.name}? Its process is stopped and it leaves the list."}
        >
          Archive agent
        </.button>
      </.ruled>
    </div>
    """
  end

  attr :at, :string, required: true
  attr :agent, :map, required: true
  attr :groups, :list, required: true
  attr :naming_group, :boolean, default: false
  attr :boxed, :boolean, default: false, doc: "a box of its own, as the settings page's fields"

  # The name, changed where it stands, after the group it sits under in the
  # sidebar: `Loopyard ⌄ / name`. "New group…" puts a box in the menu's
  # place, kept on Enter or leaving.
  defp name_form(assigns) do
    ~H"""
    <form
      id={"rename-" <> @at}
      phx-submit="rename"
      phx-change="rename"
      class={[
        "flex min-h-9 w-full items-center gap-mid px-mid py-minor text-body coarse:min-h-11",
        if(@boxed, do: box_class(), else: ["-mx-mid rounded-lg", hover_class()])
      ]}
    >
      <label for={"name-" <> @at} class={["flex-none", quiet_class()]}>Name</label>
      <div class="flex min-w-0 flex-1 items-center justify-end gap-minor">
        <input
          :if={@naming_group}
          id={"group-new-" <> @at}
          name="group"
          value=""
          aria-label="New group"
          placeholder="Group"
          autocomplete="off"
          phx-debounce="blur"
          phx-mounted={JS.focus()}
          class="focus-ring w-28 min-w-0 rounded-sm bg-transparent px-minor py-minor text-right"
        />
        <span
          :if={!@naming_group}
          class="relative flex min-w-0 max-w-[45%] flex-none items-center"
        >
          <select
            id={"group-" <> @at}
            name="group"
            aria-label="Group in the sidebar"
            class={[
              "focus-ring w-full min-w-0 cursor-pointer appearance-none truncate rounded-sm bg-transparent py-minor pl-minor pr-major text-right",
              hover_class(),
              (@agent.group && quiet_class()) || faint_class()
            ]}
          >
            <option value="" selected={!@agent.group}>No group</option>
            <option :for={group <- @groups} value={group} selected={group == @agent.group}>
              {group}
            </option>
            <option value={new_group()}>New group…</option>
          </select>
          <LoopyardWeb.UI.Display.line_icon
            name={:down}
            class={["pointer-events-none absolute right-minor h-3.5 w-3.5", faint_class()]}
          />
        </span>
        <span aria-hidden="true" class={["flex-none", faint_class()]}>/</span>
        <input
          id={"name-" <> @at}
          name="name"
          value={@agent.name}
          phx-debounce="500"
          autocomplete="off"
          required
          class="focus-ring w-0 min-w-0 flex-1 rounded-sm bg-transparent px-minor py-minor"
        />
      </div>
    </form>
    """
  end

  attr :spent, :list, default: []
  attr :live, :boolean, default: false

  # An agent's last day under its name in the right column: its tokens by
  # hour as a spark line in the left column's look (purple while it works,
  # grey at rest), and what they came to on one line.
  defp agent_day(assigns) do
    now = Loopyard.now()
    totals = Loopyard.Fleet.day_totals(assigns.spent, now)
    hours = Loopyard.Fleet.hourly(assigns.spent, now, :tokens)
    peak = max(Enum.max(hours, fn -> 0 end), 1)

    # The figure alone on the line; that some tokens had no price is said
    # to a pointer resting on it.
    cost = api_cost(totals.usd, totals.unpriced, totals.tokens)
    partial = is_binary(cost) and String.ends_with?(cost, " (partial)")

    assigns =
      assign(assigns,
        tokens: totals.tokens,
        cost: cost && String.replace_suffix(cost, " (partial)", ""),
        cost_note:
          if(partial,
            do: "At API prices, for the tokens with a known price",
            else: "At API prices"
          ),
        bars: Enum.map(hours, &(&1 / peak))
      )

    ~H"""
    <div :if={@tokens > 0} id="agent-day" class="px-mid pb-near">
      <.spark
        bars={@bars}
        look={if @live, do: :vivid, else: :still}
        live={@live}
        label="Tokens by hour over the last 24 hours"
        class={["h-8 w-full", !@live && "opacity-60"]}
      />
      <p class={[
        "flex items-baseline justify-between gap-mid whitespace-nowrap pt-minor text-meta tabular-nums",
        quiet_class()
      ]}>
        <span class="min-w-0 truncate">{count(@tokens)} tokens in 24 hours</span>
        <span :if={@cost} class="flex-none" title={@cost_note}>{@cost}</span>
      </p>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :agent, :map, required: true
  attr :status, :map, required: true
  attr :inference, :any, default: nil
  attr :class, :any, default: nil

  # Its process, by hand: restart it, stop it, or look at what it did and
  # what it has; in the settings and in the column's Agent view.
  defp process_controls(assigns) do
    assigns =
      assign(assigns,
        can_control:
          assigns.status.online and assigns.status.phase in [:ready, :working] and
            is_nil(assigns.status.moving)
      )

    ~H"""
    <div class={["grid grid-cols-2 gap-near sm:flex sm:flex-wrap sm:items-center", @class]}>
      <.button
        :for={
          {action, label, confirm} <- [
            {"restart", "Restart agent",
             "Restart #{@agent.name}? This ends active work and reopens the same conversation without sending a message."},
            {"stop", "Stop process",
             "Stop #{@agent.name}? Active work ends. Your next message starts a new process."}
          ]
        }
        id={"agent-" <> action}
        disabled={!@can_control}
        phx-click="process"
        phx-value-action={action}
        phx-value-proc={Agents.proc_id(@agent)}
        data-confirm={confirm}
      >{label}</.button>
      <.link navigate={~p"/agents/#{@id}/process"} data-shell="push" class={button_class(:quiet)}>Activity</.link>
      <.link
        navigate={~p"/agents/#{@id}/files"}
        data-shell="push"
        title={files_word(@id)}
        class={button_class(:quiet)}
      >Files</.link>
    </div>
    <LoopyardWeb.SessionDiagnostics.diagnostics :if={@inference} session={@inference} />
    <p :if={@status.phase == :idle} class={["mt-near text-meta", quiet_class()]}>
      The next message starts a new process.
    </p>
    """
  end

  # A wide app window's column switches between these from its toolbar
  # (Hyperkit's inspector views). A phone has the gear and the model's
  # popover instead (`compact`).
  defp app_views(%{app: true, live_action: :show} = assigns) do
    model = model_label(assigns.models, assigns.agent.model, assigns.model_now) || "Model"

    for {view, label, icon} <- [
          {"inference", model, nil},
          {"machine", "Machine", "laptopcomputer"}
        ] do
      %{pane: ~p"/agents/#{assigns.id}/side?view=#{view}", label: label, icon: icon}
    end
  end

  defp app_views(_assigns), do: []

  attr :view, :string, required: true
  attr :model, :string, required: true

  # The right column's views, Keynote's way: a press shows that view in the
  # column, opening it if it is shut; a press on the one showing shuts it
  # (`data-inspect`, app.js). One looks pressed only while the column shows
  # it (app.css), so a shut column has none pressed.
  defp view_buttons(assigns) do
    ~H"""
    <div id="views" role="group" aria-label="Details" class="hidden items-center gap-minor md:flex">
      <button
        :for={
          {view, label, icon} <- [
            {"inference", @model, nil},
            {"machine", "Machine", :laptop}
          ]
        }
        type="button"
        id={"view-" <> view}
        data-inspect={view}
        aria-pressed={to_string(@view == view)}
        aria-label={if icon, do: label, else: "Agent and model, " <> label}
        title={if icon, do: label, else: "Agent and model"}
        phx-click={JS.push("inspect", value: %{view: view})}
        class={[
          "focus-ring inline-flex min-h-9 min-w-9 items-center justify-center gap-minor rounded-lg px-near text-body font-medium",
          quiet_class(),
          hover_class()
        ]}
      >
        <.line_icon :if={icon} name={icon} class="h-5 w-5" />
        <span :if={!icon} class="max-w-40 truncate">{label}</span>
      </button>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :url, :string, required: true
  attr :app, :boolean, default: false
  attr :picture, :any, default: false

  # A picture at its own address: the link, to the system's share sheet,
  # and in the app the way to the browser. In the app these are not
  # seen: its toolbar's Share and browser buttons click the ones of the slide
  # in view (app.js), and a picture is shared as the file itself.
  defp link_to_share(assigns) do
    ~H"""
    <div class={["justify-end gap-minor px-mid pb-minor", if(@app, do: "hidden", else: "flex")]}>
      <a
        :if={@app && @picture}
        href={@picture}
        download={"loopyard-" <> (@picture |> Path.basename() |> String.slice(0, 8))}
        data-slide-share
      ></a>
      <.icon_button
        id={@id}
        phx-hook="ShareLink"
        data-slide-share
        data-url={@url}
        label="Share link"
        icon={:share}
      />
      <.icon_link
        :if={@app}
        id={@id <> "-browser"}
        data-slide-browser
        href={@url}
        target="_blank"
        rel="noopener"
        data-shell="external"
        label="Open in browser"
        icon={:browser}
      />
    </div>
    """
  end

  defp first_up(<<first::utf8, rest::binary>>), do: String.upcase(<<first::utf8>>) <> rest
  defp first_up(other), do: other

  defp account_word(account) do
    cond do
      Accounts.out?(account) and Accounts.credit?(account) -> {"On credit", :warn}
      true -> account_block(account)
    end
  end

  # Whose waiting files these are: the person, by the id they were given.
  # A name is only a name, and another person may take it later.
  defp attaching(socket), do: person_id(socket)

  # Who did something here: the person's id, what is kept (a message's
  # author, a decision's). Their name is looked up as it is drawn.
  defp person_id(socket) do
    case socket.assigns[:person] do
      %{id: id} -> id
      _ -> nil
    end
  end
end
