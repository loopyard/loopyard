defmodule LoopyardWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :loopyard

  @session_options [
    store: :cookie,
    signing_salt: "loopyard2-session",
    same_site: "Lax",
    # Kept for a year, not until the browser closes: a phone ends a browser's
    # session whenever it likes, and would ask for the name again each time.
    max_age: 365 * 24 * 60 * 60
  ]

  @doc "How the session cookie is kept, for what else has to read it (`Loopyard.Ports.Door`)."
  def session_options, do: Keyword.put(@session_options, :key, session_key())

  # The cookie's name carries the port, except on the usual one: a browser
  # sends a cookie to every port of a host, so two Loopyards opened as
  # `localhost` would otherwise each take the other's session for a signed
  # out one of its own.
  defp session_key do
    case Application.get_env(:loopyard, :port, 4040) do
      4040 -> "_loopyard2"
      port -> "_loopyard2_#{port}"
    end
  end

  # `Plug.Session` with the name worked out as the server runs, since the
  # port is not known when this is compiled. Over https the cookie is
  # `Secure`: a browser sends a cookie to every port of a host, so without
  # it the device's secret would also go, readable, to any plain-http
  # address on the same machine (the guide page next door, say).
  defp session(conn, _opts) do
    key = session_key()
    secure? = conn.scheme == :https

    opts =
      case :persistent_term.get({__MODULE__, :session, secure?}, nil) do
        {^key, opts} ->
          opts

        _ ->
          opts = Plug.Session.init(Keyword.put(session_options(), :secure, secure?))
          :persistent_term.put({__MODULE__, :session, secure?}, {key, opts})
          opts
      end

    Plug.Session.call(conn, opts)
  end

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [
      connect_info: [
        :user_agent,
        :peer_data,
        :uri,
        :x_headers,
        session: {__MODULE__, :session_options, []}
      ]
    ],
    # For a browser that will not open a WebSocket to a certificate nobody
    # signed (Safari on a phone, on a home network): the page falls back to
    # this by itself (`longPollFallbackMs` in app.js).
    longpoll: [
      connect_info: [
        :user_agent,
        :peer_data,
        :uri,
        :x_headers,
        session: {__MODULE__, :session_options, []}
      ]
    ]

  # Where runners dial in. The join token rides in a header, and one frame may
  # carry a whole screenshot, so frames are allowed to be large.
  socket "/runner", LoopyardWeb.RunnerSocket,
    websocket: [
      connect_info: [:x_headers],
      timeout: 60_000,
      max_frame_size: 96_000_000,
      compress: false
    ],
    longpoll: false

  # Every answer says it is a Loopyard's. The app asks an address before it
  # opens it, and opens only one that says so (or presents the key the app
  # keeps for it): another site typed by mistake is never shown in the app,
  # with what a page may ask of the device. It names the product, as the
  # session cookie already does, and nothing about this computer.
  plug :loopyard

  defp loopyard(conn, _opts), do: Plug.Conn.put_resp_header(conn, "x-loopyard", "2")

  # Says what was asked for, when asked to (`LOOPYARD_TRACE`).
  plug LoopyardWeb.Trace

  # Before anything is given out: plain http only under a name that can only
  # mean this machine (`LoopyardWeb.Hosts`).
  plug LoopyardWeb.Hosts

  plug Plug.Static, at: "/", from: :loopyard, gzip: false, only: LoopyardWeb.static_paths()
  # The app's icons are the brand's own, served from where they are kept.
  plug Plug.Static, at: "/icons", from: {:brand, "priv/icons"}, gzip: false

  if code_reloading? do
    socket "/phoenix/live_reload/socket", Phoenix.LiveReloader.Socket
    plug Phoenix.LiveReloader
    plug Phoenix.CodeReloader
  end

  plug Plug.RequestId

  plug Plug.Parsers,
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"],
    json_decoder: Jason,
    length: 60_000_000

  plug Plug.MethodOverride
  plug Plug.Head
  plug :session
  plug LoopyardWeb.Router
end
