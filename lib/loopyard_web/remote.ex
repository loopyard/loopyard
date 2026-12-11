defmodule LoopyardWeb.Remote do
  @moduledoc """
  Whether a request came through the relay from something other than the
  Loopyard app. The relay passes the session along sealed, but only the app
  checks that the key at the other end is this server's. A browser cannot,
  so the pages that let a device in refuse it there.
  """

  @doc "At the relay's address, and not the app."
  def browser?(%Plug.Conn{host: host} = conn),
    do: Loopyard.Remote.relayed?(host) and not LoopyardWeb.Shell.app?(conn)

  def browser?(%Phoenix.LiveView.Socket{} = socket) do
    case Phoenix.LiveView.get_connect_info(socket, :uri) do
      %URI{host: host} -> Loopyard.Remote.relayed?(host) and not LoopyardWeb.Shell.app?(socket)
      _ -> false
    end
  end
end
