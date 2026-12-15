defmodule LoopyardWeb.AskingLive do
  @moduledoc """
  The devices asking to be let in right now, and nothing else: where the
  column's "is asking to connect" leads from any page. Each is shown as it
  is on Add a device (`LoopyardWeb.Asking.cards/1`): what it is, where it
  asks from, and its code to check against the screen in your hand, with
  Allow and Not mine.

  It is Add a device's last step by itself. That page is for starting a
  device off and says first how the device gets here, which is no use to
  someone whose device is already waiting, and when this Loopyard listens
  only on its own computer it says that instead of who is asking.
  """
  use LoopyardWeb, :live_view

  alias Loopyard.Pairing
  alias LoopyardWeb.Asking

  @impl true
  def mount(_params, _session, socket) do
    socket = assign(socket, page_title: "Asking to connect", asking: [], wrong: nil, let_in: nil)

    socket =
      if connected?(socket) do
        Loopyard.subscribe(Asking.topic())
        Loopyard.subscribe(Asking.topic(socket.assigns.person.id))

        Enum.reduce(Pairing.from_app(socket.assigns.person.id), socket, fn {digits, info, pid},
                                                                           socket ->
          listed(socket, digits, info, pid)
        end)
      else
        socket
      end

    {:ok, socket}
  end

  defp listed(socket, digits, info, pid) do
    if pid, do: Process.monitor(pid)
    assign(socket, asking: Asking.add(socket.assigns.asking, Asking.entry(info, digits, pid)))
  end

  @impl true
  def handle_event("allow", params, socket) do
    case Asking.pick(socket.assigns.asking, params, :allow) do
      nil ->
        {:noreply, assign(socket, wrong: Asking.wrong())}

      %{digits: digits} = entry ->
        rest = Enum.reject(socket.assigns.asking, &(&1.digits == digits))

        case Pairing.allow(digits, socket.assigns.person) do
          :ok ->
            {:noreply, assign(socket, asking: rest, wrong: nil, let_in: entry.name)}

          :error ->
            {:noreply,
             socket
             |> assign(asking: rest)
             |> put_flash(:error, "That device is no longer waiting. Have it ask again.")}
        end
    end
  end

  def handle_event("deny", params, socket) do
    case Asking.pick(socket.assigns.asking, params, :deny) do
      nil ->
        {:noreply, socket}

      %{digits: digits} ->
        Pairing.refuse(digits)

        {:noreply,
         assign(socket,
           asking: Enum.reject(socket.assigns.asking, &(&1.digits == digits)),
           wrong: nil
         )}
    end
  end

  @impl true
  def handle_info({:asking, digits, info, pid}, socket),
    do: {:noreply, socket |> assign(let_in: nil) |> listed(digits, info, pid)}

  def handle_info({:asking_ready, digits, mark}, socket),
    do: {:noreply, assign(socket, asking: Asking.ready(socket.assigns.asking, digits, mark))}

  def handle_info({:DOWN, _ref, :process, pid, _reason}, socket),
    do: {:noreply, assign(socket, asking: Asking.gone(socket.assigns.asking, pid))}

  def handle_info(_other, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <.shell
      panes={assigns[:panes] == true}
      active={:devices}
      socket={@socket}
      me={assigns[:person]}
      flash={@flash}
      title="Asking to connect"
      back={~p"/devices"}
      back_label="Devices"
      centered
    >
      <div id="asking-page" class="mx-auto max-w-md">
        <Flow.head :if={@asking != []} title="Asking to connect">
          <p>
            Allow a device only if it is yours and its screen shows the same code. Allowing signs it in as {@person.name}.
          </p>
        </Flow.head>
        <Asking.cards entries={@asking} wrong={@wrong} />

        <Flow.head :if={@asking == [] and @let_in} id="asking-done" title={"#{@let_in} is signed in"}>
          <p>It signs itself in from now on. You can remove it under Devices at any time.</p>
        </Flow.head>
        <Flow.head :if={@asking == [] and !@let_in} id="asking-none" title="No device is asking">
          <p>
            A device shows up here while its screen shows a code. If yours was waiting, its code ran out or it left that screen: press Connect on it again.
          </p>
        </Flow.head>
        <.link
          :if={@asking == []}
          navigate={~p"/devices"}
          data-shell="push"
          class={[button_class(:plain), "mt-major"]}
        >
          Devices
        </.link>
      </div>
    </.shell>
    """
  end
end
