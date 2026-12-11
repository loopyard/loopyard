defmodule LoopyardWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :loopyard

  @session_options [
    store: :cookie,
    key: "_loopyard2",
    signing_salt: "loopyard2-session",
    same_site: "Lax",
    # Kept for a year, not until the browser closes: a phone ends a browser's
    # session whenever it likes, and would ask for the name again each time.
    max_age: 365 * 24 * 60 * 60
  ]

  @doc "How the session cookie is kept, for what else has to read it (`Loopyard.Ports.Door`)."
  def session_options, do: @session_options

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [:user_agent, :peer_data, :uri, session: @session_options]],
    # For a browser that will not open a WebSocket to a certificate nobody
    # signed (Safari on a phone, on a home network): the page falls back to
    # this by itself (`longPollFallbackMs` in app.js).
    longpoll: [connect_info: [:user_agent, :peer_data, :uri, session: @session_options]]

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
  plug Plug.Session, @session_options
  plug LoopyardWeb.Router
end
