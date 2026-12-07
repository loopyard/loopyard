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

  socket "/live", Phoenix.LiveView.Socket,
    websocket: [connect_info: [:user_agent, session: @session_options]],
    longpoll: false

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
