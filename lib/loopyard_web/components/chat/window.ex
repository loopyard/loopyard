defmodule LoopyardWeb.Chat.Window do
  @moduledoc """
  The part of a conversation a page holds: the agent's page (`AgentLive`)
  and a watch link's (`WatchLive`) both draw it this way, with the same
  `Scroll` hook and the same arrow back to the latest.

  A conversation opens on its end: only the latest items are drawn, which
  is what is looked at and is quick however long the conversation is.
  Scrolled up to, the piece before is drawn (`earlier/2`); scrolled back
  down to, the piece after (`later/2`), `@tail` items at a time. The page is
  a window that never holds more than `@window` items (a stack is one), so
  what a piece adds at one end comes off the other: a phone kept every item
  it had been scrolled past, and on a long conversation dropped frames and
  grew hot (Brad, 2026-12-08: "treat DOM as a very scarce resource...
  render what's coming and remove what's gone"). A watch link drew the
  whole conversation, every step written out, and took long to open (Brad,
  2026-12-22).

  The page's assigns: `page` is what is on it, top to bottom, the ids of
  its items and stacks. `held` is every item that is not, above it or below
  it, so a late change to one of those is not mistaken for something new;
  `earlier` and `later` count them. While `later` is not 0 the page does not
  reach the newest item, and what arrives is held too, not drawn after a
  gap. `open` (set by the page) draws every step rather than each run of
  steps as one line (`Chat.Stack`). `queued` are the messages still waiting
  to be sent, which are not in the conversation yet.

  The page streams the items as `:items`, configured with `Chat.dom_id/1`,
  and draws them with `Chat.conversation/1`.
  """
  import Phoenix.Component, only: [assign: 2, update: 3]
  import Phoenix.LiveView, only: [stream: 4, stream_insert: 3, stream_insert: 4]

  alias LoopyardWeb.Chat
  alias LoopyardWeb.Chat.Stack

  @tail 60
  @window 120

  @doc "How many items a piece is, and the page on opening."
  def piece, do: @tail

  @doc "The most items (a stack is one) a page holds at once."
  def size, do: @window

  @doc """
  The page drawn again from `items` (the conversation as the agent gives
  it), from index `from` to `to` of what was said; with neither, on its end.
  """
  def tail(socket, items, from \\ nil, to \\ nil) do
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
      page: Enum.map(shown, & &1.id),
      stacks: stacks,
      in_stack: in_stack,
      last: if(beyond == [], do: last)
    )
    |> stream(:items, shown, reset: true)
  end

  @doc """
  The same items drawn again where they were, with every step or not
  (`open`): the agent's choice changed.
  """
  def regroup(socket, items, open) do
    cond do
      open == socket.assigns.open ->
        socket

      # Nothing drawn yet: there is no place to keep, and what was said
      # meanwhile (the first message, still on its way here) is shown.
      socket.assigns.page == [] ->
        socket |> assign(open: open) |> tail(items)

      true ->
        said = said(items)
        {from, to} = bounds(socket, said)
        # A page on the conversation's end stays on it: what was said since
        # it was drawn, and is still on its way here, is the end now. Kept
        # to where it was, the page stopped short of that and held back
        # everything after it.
        to = if socket.assigns.later == 0, do: length(said), else: to
        socket |> assign(open: open) |> tail(items, from, to)
    end
  end

  @doc "The conversation, without the messages still waiting to be sent."
  def said(items), do: Enum.reject(items, & &1[:waiting])

  @doc """
  Where the page starts to show the item whose page id is `at`: just
  before it, unless the conversation's end already shows it (nil).
  """
  def opening(_items, nil), do: nil

  def opening(items, at) do
    said = said(items)

    case Enum.find_index(said, &(Chat.dom_id(&1) == at)) do
      index when is_integer(index) and index < length(said) - @tail -> max(index - 3, 0)
      _ -> nil
    end
  end

  @doc """
  Where the page lies in the conversation: the index of its first item and
  one past its last. Found by id, since the conversation the agent gives is
  its latest few hundred items, which move on as it grows.
  """
  def bounds(%{assigns: %{page: []}} = socket, said) do
    at = min(socket.assigns.earlier, length(said))
    {at, at}
  end

  def bounds(%{assigns: %{page: page, stacks: stacks}}, said) do
    first = page |> hd() |> sources(stacks) |> hd()
    last = page |> List.last() |> sources(stacks) |> List.last()
    from = Enum.find_index(said, &(&1.id == first)) || 0
    {from, (Enum.find_index(said, &(&1.id == last)) || length(said) - 1) + 1}
  end

  @doc """
  The piece before what is on the page, put above it; as much comes off
  the bottom as the page is then over the window.
  """
  def earlier(socket, items) do
    said = said(items)
    {from, _to} = bounds(socket, said)
    piece = Enum.slice(said, max(from - @tail, 0), min(from, @tail))
    {shown, stacks, in_stack, _last} = stacked(piece, socket)

    socket =
      shown
      |> Enum.reverse()
      |> Enum.reduce(socket, &stream_insert(&2, :items, &1, at: 0))

    socket
    |> assign(
      earlier: from - length(piece),
      page: Enum.map(shown, & &1.id) ++ socket.assigns.page,
      held: Enum.reduce(piece, socket.assigns.held, &MapSet.delete(&2, &1.id)),
      stacks: Map.merge(socket.assigns.stacks, stacks),
      in_stack: Map.merge(socket.assigns.in_stack, in_stack)
    )
    |> trim(:bottom)
  end

  @doc """
  The piece after what is on the page, put below it, and as much off the
  top. Once the page reaches the end it follows what arrives again.
  """
  def later(socket, items) do
    said = said(items)
    {_from, to} = bounds(socket, said)
    piece = Enum.slice(said, to, @tail)
    rest = max(length(said) - to - length(piece), 0)
    {shown, stacks, in_stack, _last} = stacked(piece, socket)
    socket = Enum.reduce(shown, socket, &stream_insert(&2, :items, &1, at: -1))
    page = socket.assigns.page ++ Enum.map(shown, & &1.id)
    stacks = Map.merge(socket.assigns.stacks, stacks)

    socket
    |> assign(
      later: rest,
      page: page,
      held: Enum.reduce(piece, socket.assigns.held, &MapSet.delete(&2, &1.id)),
      stacks: stacks,
      in_stack: Map.merge(socket.assigns.in_stack, in_stack),
      last: if(rest == 0, do: ending(page, stacks))
    )
    |> trim(:top)
  end

  @doc """
  The arrow to the latest, from a page that stops short of it: the page is
  drawn again on the conversation's end. `items` is a function, so the
  conversation is asked for only then.
  """
  def latest(socket, items) when is_function(items, 0) do
    if socket.assigns.later > 0, do: tail(socket, items.()), else: socket
  end

  @doc """
  What came from the agent, item by item, onto the page or held off it.
  A message that is waiting is not in the conversation yet: it is held in
  `queued` (the agent's page shows it over the message box), and takes its
  place at the end when it is sent.
  """
  def arrive(item, socket) do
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
      |> Enum.reduce(
        socket,
        &Phoenix.LiveView.stream_delete_by_dom_id(&2, :items, Chat.dom_id(%{id: &1}))
      )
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

  # Runs of steps are stacks (`Chat.Stack`), unless every step is drawn.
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
end
