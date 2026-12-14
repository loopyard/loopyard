defmodule LoopyardWeb.TroubleController do
  @moduledoc """
  "Trouble connecting", from the page a device that is not signed in sees.
  It says what this Loopyard sees of the device (the address it used,
  which way it came, the end of the key that answered, and for the app
  whether it was allowed here before and brought its sign-in), then the
  ways back in: another way to connect, and `loopyard open` on the
  computer Loopyard runs on.

  A plain page: it reads the request, so it shows what actually arrived.
  It names no secret and not what this Loopyard is called.
  """
  use LoopyardWeb, :controller

  alias Loopyard.People

  def show(conn, _params) do
    conn = fetch_cookies(conn)
    app? = LoopyardWeb.Shell.app?(conn)
    install = conn.cookies["_loopyard_install"]

    render(conn, :show,
      page_title: "Trouble connecting",
      host: conn.host <> if(conn.port in [80, 443], do: "", else: ":#{conn.port}"),
      relayed?: LoopyardWeb.Remote.relayed?(conn),
      secure?: conn.scheme == :https,
      key_tail: Loopyard.ServerKey.tail(),
      signed_in?: People.authenticate(get_session(conn, "device")) != nil,
      app?: app?,
      allowed?: app? and People.allowed_install?(install),
      pass?: Enum.any?(Map.keys(conn.cookies), &String.contains?(&1, "loopyard_pass")),
      relay?: Loopyard.Remote.origin() != nil,
      here?: Loopyard.Connect.loopback?("#{conn.scheme}://#{conn.host}")
    )
  end
end
