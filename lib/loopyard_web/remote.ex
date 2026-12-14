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
  Really came in by the relay's door, whatever it names as its host: for
  counting where requests come from, where saying "relay" must not be a
  way to be counted apart. Call on a socket only during mount.
  """
  def by_relay?(%Plug.Conn{} = conn), do: Relayed.marked?(conn.req_headers)

  def by_relay?(%Phoenix.LiveView.Socket{} = socket),
    do: Relayed.marked?(Phoenix.LiveView.get_connect_info(socket, :x_headers))

  @doc """
  Whether a request is from this computer itself: to a loopback name,
  from a loopback address, and not through the relay (which reaches the
  server from this computer too). Not the Host header alone: anyone can
  write `Host: localhost`. Call on a socket only during mount.
  """
  def here?(%Plug.Conn{} = conn),
    do:
      Loopyard.Connect.loopback?("http://#{conn.host}") and loopback_ip?(conn.remote_ip) and
        not relayed?(conn)

  def here?(%Phoenix.LiveView.Socket{} = socket) do
    host =
      case Phoenix.LiveView.get_connect_info(socket, :uri) do
        %URI{host: host} -> host
        _ -> nil
      end

    peer =
      case Phoenix.LiveView.get_connect_info(socket, :peer_data) do
        %{address: address} -> address
        _ -> nil
      end

    Loopyard.Connect.loopback?("http://#{host}") and loopback_ip?(peer) and not relayed?(socket)
  end

  defp loopback_ip?({127, _, _, _}), do: true
  defp loopback_ip?({0, 0, 0, 0, 0, 0, 0, 1}), do: true
  defp loopback_ip?({0, 0, 0, 0, 0, 0xFFFF, 0x7F00, _}), do: true
  defp loopback_ip?(_), do: false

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
