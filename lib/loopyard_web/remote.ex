defmodule LoopyardWeb.Remote do
  @moduledoc """
  Whether a request came through the relay, and whether from something
  other than the Loopyard app. The relay passes the session along sealed,
  but only the app checks that the key at the other end is this server's.
  A browser cannot, so the pages that let a device in refuse it there.
  """
  alias LoopyardWeb.Relayed

  @doc """
  Came through the relay: by the door it came in (`LoopyardWeb.Relayed`).
  A request that names the relay's address as its host is treated the same
  wherever it came in, which can only refuse it more.
  """
  def relayed?(%Plug.Conn{} = conn),
    do: Relayed.marked?(conn.req_headers) or Loopyard.Remote.relayed?(conn.host)

  def relayed?(%Phoenix.LiveView.Socket{} = socket) do
    host =
      case Phoenix.LiveView.get_connect_info(socket, :uri) do
        %URI{host: host} -> host
        _ -> nil
      end

    Relayed.marked?(Phoenix.LiveView.get_connect_info(socket, :x_headers)) or
      Loopyard.Remote.relayed?(host)
  end

  @doc """
  Where a request came from, for a device's record: its address, or
  `"relay"` when it came through the relay (which hands it over on this
  machine, so its own address would say nothing).
  """
  def from(%Plug.Conn{remote_ip: ip} = conn), do: if(relayed?(conn), do: "relay", else: ip)

  @doc """
  Through the relay, not the app, and not let in: a browser, while browser
  access is off. With it on (`Loopyard.Remote.browsers?/0`) a browser is
  shown a certificate it can check, and is a visitor like any other.
  """
  def browser?(conn_or_socket),
    do:
      relayed?(conn_or_socket) and not LoopyardWeb.Shell.app?(conn_or_socket) and
        not Loopyard.Remote.browsers?()
end
