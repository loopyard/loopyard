defmodule LoopyardWeb.PortController do
  @moduledoc """
  A forwarded port opened in a browser of the person's own, from somewhere
  that cannot draw the link itself: the app's own view of a port, whose
  "Open in browser" asks here with the app's session and hands the answer's
  `Location` to the system's browser. That address carries a ticket good
  once, for a few minutes (`Loopyard.Ports.Grants`); `to` is the page on
  the port to land on.
  """
  use LoopyardWeb, :controller

  alias Loopyard.Ports

  def browser(conn, %{"listen" => listen} = params) do
    with {listen, ""} <- Integer.parse(listen),
         %{} <- Ports.get(listen),
         host = if(String.contains?(conn.host, ":"), do: "[#{conn.host}]", else: conn.host),
         at when is_binary(at) <-
           Ports.browser_link(host, listen, conn.assigns.person.id, nil, params["to"] || "/") do
      conn
      |> put_resp_header("cache-control", "no-store")
      |> put_resp_header("referrer-policy", "no-referrer")
      |> redirect(external: at)
    else
      _ -> send_resp(conn, 404, "Not found")
    end
  end
end
