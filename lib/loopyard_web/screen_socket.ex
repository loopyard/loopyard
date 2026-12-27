defmodule LoopyardWeb.ScreenSocket do
  @moduledoc """
  A machine's screen over the address the viewer already uses
  (`/screen/secure/websocket` over https, `/screen/websocket` over http):
  the entry every viewer speaks. The Screen page's (`LoopyardWeb.ScreenLive`,
  noVNC in the browser and the app) is the first; a native app could bridge
  it to a viewer of its own. It is the same origin as the pages, so it
  works through the relay with nothing new there.

  A plain WebSocket, not a channel: one socket is one screen.

    * **In**: `?machine=ID&_csrf_token=TOKEN`, with the page's session
      cookie. Signed in by that cookie and its CSRF token, as the live
      socket is (Phoenix checks the token against the session; a wrong or
      missing one is no session); only a device signed in now connects, and
      anything else is refused before the upgrade (403).
    * **Then** the screen is opened with `Loopyard.Screens.open/2`, which
      asks the gate (an owner, the switch on, the machine offering it, the
      count). The server sends one text frame: `{"opened":"NAME"}`, or
      `{"refused":"what to say"}` and closes.
    * **Binary frames** both ways are the screen sharing protocol's bytes
      (RFB), raw. Bytes the viewer sends before `opened` are kept and sent
      after. A text frame from the viewer is dropped unread: nothing but
      the protocol's bytes reaches the machine, and nothing the viewer
      sends becomes a term here (the machine's own login, typed into the
      viewer, travels only inside those bytes).
    * **The end**: the server sends `{"ended":"what to say"}` and closes
      (the gate closed, the device signed out, the machine closed it, the
      link dropped). The viewer closing the socket ends the screen.
  """
  @behaviour Phoenix.Socket.Transport
  use Loopyard.StateVersion, version: 1, keys: [:machine, :viewer, :screen, :early], handler: true

  alias Loopyard.{Machines, People, Screens}

  @impl true
  def child_spec(_opts), do: :ignore

  @impl true
  def drainer_spec(_opts), do: :ignore

  @impl true
  def connect(%{params: params, connect_info: info}) do
    with %{"machine" => machine} when is_binary(machine) and byte_size(machine) in 1..128 <-
           params,
         {person, device} <- People.authenticate(get_in(info, [:session, "device"])) do
      {:ok, %{machine: machine, viewer: {:person, person.id, device.id}, screen: nil, early: []}}
    else
      _ -> :error
    end
  end

  def connect(_), do: :error

  @impl true
  def init(state) do
    send(self(), :open)
    {:ok, state}
  end

  @impl true
  def handle_in({bytes, opcode: :binary}, %{screen: id} = state) when is_binary(id) do
    Screens.input(id, bytes)
    {:ok, state}
  end

  def handle_in({bytes, opcode: :binary}, %{screen: nil} = state),
    do: {:ok, %{state | early: [bytes | state.early]}}

  def handle_in(_text, state), do: {:ok, state}

  @impl true
  def handle_info(:open, state) do
    case Screens.open(state.machine, state.viewer) do
      {:ok, id} ->
        for bytes <- Enum.reverse(state.early), do: Screens.input(id, bytes)

        {:push, {:text, Jason.encode!(%{"opened" => name(state)})},
         %{state | screen: id, early: []}}

      {:error, reason} ->
        send(self(), :stop)
        {:push, {:text, Jason.encode!(%{"refused" => Screens.words(reason, name(state))})}, state}
    end
  end

  def handle_info({:screen, id, {:data, bytes}}, %{screen: id} = state) do
    # Handed to the socket as it is pushed: the next comes once this one
    # is written, so a slow viewer holds the machine back, not memory.
    Screens.taken(id, byte_size(bytes))
    {:push, {:binary, bytes}, state}
  end

  def handle_info({:screen, id, {:ended, reason}}, %{screen: id} = state) do
    send(self(), :stop)

    {:push, {:text, Jason.encode!(%{"ended" => Screens.words(reason, name(state))})},
     %{state | screen: nil}}
  end

  def handle_info(:stop, state), do: {:stop, :normal, state}
  def handle_info(_other, state), do: {:ok, state}

  @impl true
  def terminate(_reason, %{screen: id}) when is_binary(id), do: Screens.close(id)
  def terminate(_reason, _state), do: :ok

  defp name(state) do
    case Machines.get(state.machine) do
      %{name: name} -> name
      _ -> "This machine"
    end
  end
end
