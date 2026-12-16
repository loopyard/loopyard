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
  address to another but the pass. A pass is for the one copy of the app
  it was given to, on the one device it keeps it on, and signs in only
  the device that copy was allowed as: it never makes a device.

  Only the app: a browser is never given a pass, and one it sends is not
  looked at, so a browser through the relay is still never signed in.
  The cookie's value is this server's key and the pass, so the app files
  it without asking anything. Beside it goes where else this server is
  reached (`places/1`), which says the same key.

  Over https the cookies are named `__Host-…`: a browser engine takes such
  a cookie only from the very host it is for, so another server under the
  relay's domain cannot put one of its own in front of ours.

  `plans/staying-connected.md` is the whole account.
  """
  import Plug.Conn

  alias Loopyard.{People, SignInLog}

  @install "_loopyard_install"
  @year 365 * 24 * 60 * 60

  def init(opts), do: opts

  def call(conn, _opts) do
    if LoopyardWeb.Shell.app?(conn) do
      conn = fetch_cookies(conn)
      token = token(conn.cookies[name(conn, "pass")])
      install = conn.cookies[@install]

      # How the app was told to reach this server (its own to keep; the
      # pages only show it): said by an app that knows of the choice.
      conn =
        case conn.cookies["_loopyard_route"] do
          mode when mode in ["auto", "direct", "relay"] -> put_session(conn, "route", mode)
          _ -> delete_session(conn, "route")
        end

      case People.authenticate(get_session(conn, "device")) do
        {_person, device} ->
          People.installed(device, install)
          device = People.device(device.id)

          if match?(%{install: ^install}, device) and People.install?(install) do
            # Its pass is always the same one (`People.pass_for/1`): given
            # again only when what it showed is not that, so an app that
            # kept another, or none, ends up with it.
            if token != nil and Plug.Crypto.secure_compare(token, People.pass_for(device)) do
              places(conn)
            else
              SignInLog.note("pass-given",
                device: device.id,
                install: install,
                at: at(conn),
                app: build(conn),
                had: if(token, do: "another", else: "none")
              )

              conn |> give(device) |> places()
            end
          else
            # A pass is for a copy of the app that says which it is, kept
            # on the device as the copy it is: one device, one copy, so
            # removing the device takes exactly its pass back.
            SignInLog.note("pass-withheld",
              device: device && device.id,
              install: install,
              why: if(People.install?(install), do: "other-copy", else: "no-install"),
              at: at(conn),
              app: build(conn)
            )

            conn
          end

        nil when conn.method == "GET" and token != nil ->
          case People.enter(token, install) do
            {:ok, secret} ->
              SignInLog.note("pass-let-in",
                install: install,
                at: at(conn),
                app: build(conn),
                path: conn.request_path
              )

              # A session of its own, with nothing in it from before.
              conn
              |> configure_session(renew: true)
              |> clear_session()
              |> put_session("device", secret)

            # A pass that opens nothing is left where it is: only signing
            # out takes it (`drop/1`), so nothing a request carries (an
            # address it was not given at, another copy's cookie) can sign
            # the app out for good. Said in the log, with why.
            :error ->
              SignInLog.note("pass-refused",
                install: install,
                at: at(conn),
                app: build(conn),
                why: refusal(token, install),
                path: conn.request_path
              )

              conn
          end

        nil when conn.method == "GET" ->
          # An app that was allowed here arriving with no pass has lost it
          # on the device: said in the log, and on the page it is shown,
          # since nothing else here would show it.
          lost? = People.allowed_install?(install)

          if lost?,
            do:
              SignInLog.note("pass-missing",
                install: install,
                at: at(conn),
                app: build(conn),
                path: conn.request_path
              )

          put_session(conn, "lost_pass", lost?)

        nil ->
          conn
      end
    else
      if Enum.any?(Map.keys(fetch_cookies(conn).cookies), &String.contains?(&1, "loopyard_pass")),
        do:
          SignInLog.note("pass-not-from-app",
            at: at(conn),
            app: build(conn),
            path: conn.request_path
          )

      conn
    end
  end

  # Why a pass let nobody in. Names no secret.
  defp refusal(token, install) do
    cond do
      not People.install?(install) -> "no-install"
      People.pass_of(token, install) == nil -> "unknown-pass"
      true -> "device-removed"
    end
  end

  # The app's build, as it says it: so the log answers "which build was
  # that device on" when something went wrong on it.
  defp build(conn), do: Hyperkit.Shell.build(conn)

  # The address a request came to, and whether by the relay.
  defp at(conn) do
    "#{conn.scheme}://#{conn.host}:#{conn.port}" <>
      if LoopyardWeb.Remote.relayed?(conn), do: "(relay)", else: ""
  end

  @doc """
  The device whose pass a request's cookies (by name) carry, while that
  device is still here, or nil: for what reads a request without being a
  plug (`Loopyard.Ports.Door`).
  """
  def holder(%{} = cookies) do
    install = cookies[@install]

    Enum.find_value(cookies, fn {name, value} ->
      if String.starts_with?(name, "__Host-loopyard_pass") or
           String.starts_with?(name, "_loopyard_pass"),
         do: People.device_of_pass(token(value), install)
    end)
  end

  @doc "Whether a request's cookies carry a pass that is still good (`holder/1`)."
  def held?(%{} = cookies), do: holder(cookies) != nil

  @doc "Take the pass from the device being signed out, so it does not sign itself in again."
  def drop(conn) do
    SignInLog.note("pass-taken", at: at(conn), app: build(conn))
    delete_resp_cookie(conn, name(conn, "pass"), path: "/", secure: conn.scheme == :https)
  end

  defp give(conn, device) do
    put(conn, name(conn, "pass"), key() <> "." <> People.pass_for(device))
  end

  # What this computer is called and every address it is reached at, for
  # the app to choose between by itself: straight to it on its own network
  # (`d=`), through the relay from anywhere else (`r=`), under this
  # server's key (`k=`), which is the only key the app files them under.
  # Said again whenever it changes (remote access turned on, another
  # network). Not a secret, and each address is only ever used if what
  # answers there presents this key.
  defp places(conn) do
    relay = Loopyard.Remote.origin()

    value =
      Loopyard.Connect.addresses()
      |> Enum.map(fn {origin, _kind} -> if(origin == relay, do: "r=", else: "d=") <> origin end)
      |> Enum.filter(&String.contains?(&1, "=https://"))
      |> then(&(["k=" <> key(), "n=" <> URI.encode_www_form(LoopyardWeb.Flow.name())] ++ &1))
      |> Enum.join("|")

    if value == conn.cookies[name(conn, "at")], do: conn, else: put(conn, name(conn, "at"), value)
  end

  defp put(conn, name, value) do
    put_resp_cookie(conn, name, value,
      path: "/",
      http_only: true,
      secure: conn.scheme == :https,
      same_site: "Lax",
      max_age: @year
    )
  end

  defp key, do: Base.url_encode64(Loopyard.ServerKey.pin(), padding: false)

  defp token(value) when is_binary(value) do
    case String.split(value, ".", parts: 2) do
      [_key, token] -> token
      _ -> nil
    end
  end

  defp token(_), do: nil

  # Named by the port as the session's cookie is, and for its reason: a
  # browser sends a cookie to every port of a host.
  defp name(conn, what) do
    port =
      case Application.get_env(:loopyard, :port, 4040) do
        4040 -> ""
        port -> "_#{port}"
      end

    if(conn.scheme == :https, do: "__Host-loopyard_", else: "_loopyard_") <> what <> port
  end
end
