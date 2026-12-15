defmodule LoopyardWeb.TroubleController do
  @moduledoc """
  "Trouble connecting", from the page a device that is not signed in sees.
  It says in one sentence what is so (this device reaches the Loopyard and
  is not signed in at this address), then the ways back in, one thing to
  do each, the likeliest first: the app's other connection, a device
  that is signed in, and `loopyard open` on the computer Loopyard runs on.
  What this Loopyard sees of the device (the address, the way, the key,
  whether the app was allowed and brought its sign-in) is kept, folded
  away under the ways in: it is for working out why, not for getting in.

  A plain page: it reads the request, so it shows what actually arrived.
  It names no secret and not what this Loopyard is called.
  """
  use LoopyardWeb, :controller

  alias Loopyard.People

  def show(conn, _params) do
    conn = fetch_cookies(conn)
    app? = LoopyardWeb.Shell.app?(conn)
    install = conn.cookies["_loopyard_install"]
    {_name, kind} = People.describe(conn |> get_req_header("user-agent") |> List.first())

    render(conn, :show,
      page_title: "Trouble connecting",
      thing: if(kind in ["phone", "tablet", "computer"], do: kind, else: "device"),
      host: conn.host <> if(conn.port in [80, 443], do: "", else: ":#{conn.port}"),
      relayed?: LoopyardWeb.Remote.relayed?(conn),
      secure?: conn.scheme == :https,
      key_tail: Loopyard.ServerKey.tail(),
      signed_in?: People.authenticate(get_session(conn, "device")) != nil,
      app: app?,
      servers?: LoopyardWeb.Shell.servers?(conn),
      allowed?: app? and People.allowed_install?(install),
      pass?: Enum.any?(Map.keys(conn.cookies), &String.contains?(&1, "loopyard_pass")),
      relay?: Loopyard.Remote.origin() != nil,
      here?: LoopyardWeb.Remote.here?(conn)
    )
  end
end
