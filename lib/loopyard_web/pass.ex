defmodule LoopyardWeb.Pass do
  @moduledoc """
  How the Loopyard app stays signed in whatever address it reaches this
  Loopyard at.

  A session's cookie belongs to one address, so the app that signed in at
  home arrives at the relay's address with nothing. What matters is not
  the address: it is that the server presents its key (the app checks
  that before it sends anything), and that the app can then say who it is.
  So a signed-in app is given a pass, a cookie it reads and keeps in the
  keychain by this server's key, and sets again at any other address that
  presents the same key. A pass with no session is signed in on the spot,
  with a new session of that address's own: nothing is carried from one
  address to another but the pass.

  Only the app: a browser is never given a pass, and one it sends is not
  looked at, so a browser through the relay is still never signed in.
  The cookie's value is this server's key and the pass, so the app files
  it without asking anything.
  """
  import Plug.Conn

  alias Loopyard.People

  @install "_loopyard_install"
  @year 365 * 24 * 60 * 60

  def init(opts), do: opts

  def call(conn, _opts) do
    if LoopyardWeb.Shell.app?(conn) do
      conn = fetch_cookies(conn)
      token = token(conn.cookies[name()])
      install = conn.cookies[@install]

      case People.authenticate(get_session(conn, "device")) do
        {person, device} ->
          People.installed(device, install)
          holder = People.pass_of(token)
          conn = if holder && holder.id == person.id, do: conn, else: give(conn, person)
          places(conn)

        nil when conn.method == "GET" and token != nil ->
          from = LoopyardWeb.Remote.from(conn)
          agent = conn |> get_req_header("user-agent") |> List.first()

          case People.enter(token, install, agent, from) do
            {:ok, secret} ->
              conn |> configure_session(renew: true) |> put_session("device", secret)

            # A pass that was taken back: dropped, so the app forgets it.
            :error ->
              delete_resp_cookie(conn, name(), path: "/")
          end

        nil ->
          conn
      end
    else
      conn
    end
  end

  @doc "Take the pass from the device being signed out, so it does not sign itself in again."
  def drop(conn), do: delete_resp_cookie(conn, name(), path: "/")

  defp give(conn, person) do
    value =
      Base.url_encode64(Loopyard.ServerKey.pin(), padding: false) <>
        "." <> People.mint_pass(person)

    put_resp_cookie(conn, name(), value,
      path: "/",
      http_only: true,
      secure: conn.scheme == :https,
      same_site: "Lax",
      max_age: @year
    )
  end

  # Every address this Loopyard is reached at, for the app to choose
  # between by itself: straight to it on its own network (`d=`), through
  # the relay from anywhere else (`r=`). Said again whenever it changes
  # (remote access turned on, another network). Not a secret, and each is
  # only ever used if what answers there presents this server's key.
  defp places(conn) do
    relay = Loopyard.Remote.origin()

    value =
      Loopyard.Connect.addresses()
      |> Enum.map(fn {origin, _kind} -> if(origin == relay, do: "r=", else: "d=") <> origin end)
      |> Enum.filter(&String.contains?(&1, "=https://"))
      # And what this computer is called, for the app's list of servers.
      |> then(&(["n=" <> URI.encode_www_form(LoopyardWeb.Flow.name())] ++ &1))
      |> Enum.join("|")

    if value == (conn.cookies[at()] || "") do
      conn
    else
      put_resp_cookie(conn, at(), value,
        path: "/",
        http_only: true,
        secure: conn.scheme == :https,
        same_site: "Lax",
        max_age: @year
      )
    end
  end

  defp at, do: String.replace_prefix(name(), "_loopyard_pass", "_loopyard_at")

  defp token(value) when is_binary(value) do
    case String.split(value, ".", parts: 2) do
      [_key, token] -> token
      _ -> nil
    end
  end

  defp token(_), do: nil

  # Named by the port as the session's cookie is, and for its reason: a
  # browser sends a cookie to every port of a host.
  defp name do
    case Application.get_env(:loopyard, :port, 4040) do
      4040 -> "_loopyard_pass"
      port -> "_loopyard_pass_#{port}"
    end
  end
end
