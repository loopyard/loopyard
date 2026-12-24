defmodule LoopyardWeb.TerminalSocket do
  @moduledoc """
  The socket a Terminal page's bytes go over (`/terminal`, `/terminal/secure`
  over https), beside the page's live socket and not inside it: binary
  frames each way, never LiveView events. It is signed in by the page's
  own session cookie (with its CSRF token, as the live socket is), so it
  reaches the server wherever the page did, through the relay as well,
  with nothing new there. Only a device signed in now connects; its id is
  the device's (`Loopyard.People.socket_id/1`), so signing that device
  out closes it, and the terminal with it.

  Whether the person may open a terminal is asked as each one opens
  (`LoopyardWeb.TerminalChannel`, `Loopyard.Terminals.open/3`), not here.
  """
  use Phoenix.Socket
  use Loopyard.StateVersion, version: 1, keys: [:person_id, :device_id], handler: true

  channel "terminal:*", LoopyardWeb.TerminalChannel

  @impl true
  def connect(_params, socket, connect_info) do
    case Loopyard.People.authenticate(get_in(connect_info, [:session, "device"])) do
      {person, device} -> {:ok, assign(socket, person_id: person.id, device_id: device.id)}
      nil -> :error
    end
  end

  @impl true
  def id(socket), do: Loopyard.People.socket_id(socket.assigns.device_id)
end

defmodule LoopyardWeb.TerminalChannel do
  @moduledoc """
  One terminal, for the Terminal page (`LoopyardWeb.TerminalLive`): the
  channel process is its viewer (`Loopyard.Terminals`).

  Joined with `rows` and `cols`, it opens a new shell on the machine its
  topic names, and says `opened`, or `refused` with what to say. Joined
  with `resume` (the socket dropped and came back), it takes that
  terminal back if it is still there, within 30 s, for the same device.
  If it is not (this server restarted), `had`, `rows` and `cols` beside
  it ask the machine for the same shell from that byte
  (`Terminals.take_up/5`); `fresh` says the page was loaded anew and has
  nothing drawn, so it is only ever taken up from the machine.

  In: `i`, the bytes typed (binary); `r`, `{rows, cols}`; `a`, `{n}`, the
  bytes the page has drawn. Out: `o`, bytes (binary; over long-poll `ob`,
  `{b}`, the same bytes as base64); `x`, `{status}`,
  the shell exited; `e`, `{text}`, it ended otherwise.
  """
  use Phoenix.Channel

  use Loopyard.StateVersion,
    version: 1,
    keys: [:person_id, :device_id, :machine, :viewer, :terminal],
    handler: true

  alias Loopyard.{Machines, Terminals}

  # What a page loaded anew is shown again of what its shell wrote.
  @again_bytes 1_048_576

  @impl true
  def join("terminal:" <> machine, params, socket) do
    viewer = {:person, socket.assigns.person_id, socket.assigns.device_id}
    socket = assign(socket, machine: machine, viewer: viewer, terminal: nil)

    case params do
      %{"resume" => id} when is_binary(id) ->
        # A page loaded anew has nothing drawn: it wants the shell's last
        # screens again, which only taking it up from the machine gives.
        fresh? = params["fresh"] == true

        case !fresh? && Terminals.attach(id, viewer) do
          {:ok, _size} ->
            {:ok, %{"resumed" => true}, assign(socket, terminal: id)}

          _ ->
            case take_up(machine, id, viewer, params) do
              {:ok, from} ->
                {:ok, %{"resumed" => true, "from" => from}, assign(socket, terminal: id)}

              _ when fresh? ->
                {:ok, %{"resumed" => false}, socket}

              _ ->
                {:ok, %{"resumed" => false}, ended(socket, :away)}
            end
        end

      %{"rows" => rows, "cols" => cols} when is_integer(rows) and is_integer(cols) ->
        send(self(), {:open, %{rows: rows, cols: cols}})
        {:ok, socket}

      _ ->
        {:error, %{"reason" => "That is not how a terminal opens."}}
    end
  end

  # The server restarted under the page: the same shell from the machine,
  # from the bytes the page had. A page loaded anew is given the last of
  # what the shell wrote again, which the keeper still has (its last
  # 4 MiB): enough to draw the screen it had.
  defp take_up(machine, id, viewer, %{"rows" => rows, "cols" => cols, "had" => had} = params)
       when is_integer(rows) and is_integer(cols) and is_integer(had) do
    from = if params["fresh"] == true, do: had - @again_bytes, else: had
    from = max(from, 0)

    with :ok <- Terminals.take_up(machine, id, viewer, %{rows: rows, cols: cols}, from),
         do: {:ok, from}
  end

  defp take_up(_machine, _id, _viewer, _params), do: {:error, :failed}

  # Said once the join is answered, so the page is listening.
  defp ended(socket, reason) do
    send(self(), {:say_ended, reason})
    socket
  end

  @impl true
  def handle_info({:open, size}, socket) do
    case Terminals.open(socket.assigns.machine, socket.assigns.viewer, size) do
      {:ok, id} ->
        push(socket, "opened", %{"id" => id})
        {:noreply, assign(socket, terminal: id)}

      {:error, reason} ->
        push(socket, "refused", %{"text" => Terminals.words(reason, name(socket))})
        {:noreply, socket}
    end
  end

  def handle_info({:say_ended, reason}, socket) do
    push(socket, "e", %{"text" => Terminals.words(reason, name(socket))})
    {:noreply, socket}
  end

  # Long-poll carries no binary frame to the page (Phoenix puts each
  # message into a JSON list there), and a page falls back to it by
  # itself when the server is away for a few seconds, as in a restart: so
  # there the bytes go as base64 in a message of their own.
  def handle_info({:terminal, id, {:out, bytes}}, %{assigns: %{terminal: id}} = socket) do
    if socket.transport == :longpoll,
      do: push(socket, "ob", %{"b" => Base.encode64(bytes)}),
      else: push(socket, "o", {:binary, bytes})

    {:noreply, socket}
  end

  def handle_info({:terminal, id, {:exited, status}}, %{assigns: %{terminal: id}} = socket) do
    push(socket, "x", %{"status" => status})
    {:noreply, assign(socket, terminal: nil)}
  end

  def handle_info({:terminal, id, {:ended, reason}}, %{assigns: %{terminal: id}} = socket) do
    push(socket, "e", %{"text" => Terminals.words(reason, name(socket))})
    {:noreply, assign(socket, terminal: nil)}
  end

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def handle_in("i", {:binary, bytes}, %{assigns: %{terminal: id}} = socket) when is_binary(id) do
    Terminals.input(id, bytes)
    {:noreply, socket}
  end

  def handle_in("r", %{"rows" => rows, "cols" => cols}, %{assigns: %{terminal: id}} = socket)
      when is_binary(id) and is_integer(rows) and is_integer(cols) do
    Terminals.resize(id, rows, cols)
    {:noreply, socket}
  end

  def handle_in("a", %{"n" => n}, %{assigns: %{terminal: id}} = socket)
      when is_binary(id) and is_integer(n) and n > 0 do
    Terminals.taken(id, n)
    {:noreply, socket}
  end

  def handle_in(_event, _payload, socket), do: {:noreply, socket}

  # A page that leaves on purpose ends its terminal at once; one whose
  # socket only dropped leaves it 30 s to come back (`Terminals`).
  @impl true
  def terminate({:shutdown, :left}, %{assigns: %{terminal: id}}) when is_binary(id),
    do: Terminals.close(id)

  def terminate(_reason, _socket), do: :ok

  defp name(socket) do
    case Machines.get(socket.assigns.machine) do
      %{name: name} -> name
      _ -> "This machine"
    end
  end
end
