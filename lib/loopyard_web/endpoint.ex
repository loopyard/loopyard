defmodule LoopyardWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :loopyard

  # A page's live socket, at the path for the scheme it was reached over:
  # the session cookie has a name for each (`LoopyardWeb.Session`), and a
  # socket is told its session's name where it is mounted, not per request.
  # `/live/secure` over https, `/live` over http (app.js picks).
  for {path, scheme} <- [{"/live/secure", :https}, {"/live", :http}] do
    info = [
      :user_agent,
      :peer_data,
      :uri,
      :x_headers,
      session: {LoopyardWeb.Session, :options, [scheme]}
    ]

    socket path, Phoenix.LiveView.Socket,
      websocket: [connect_info: info, compress: true],
      # For a browser that will not open a WebSocket to a certificate nobody
      # signed (Safari on a phone, on a home network): the page falls back to
      # this by itself (`longPollFallbackMs` in app.js).
      longpoll: [connect_info: info]
  end

  # A terminal's bytes (`LoopyardWeb.TerminalSocket`): binary frames on a
  # socket of its own, not the page's, signed in by the same session
  # cookie and reached the same way (through the relay too: the same
  # origin), with the same fallback.
  for {path, scheme} <- [{"/terminal/secure", :https}, {"/terminal", :http}] do
    info = [session: {LoopyardWeb.Session, :options, [scheme]}]

    socket path, LoopyardWeb.TerminalSocket,
      websocket: [connect_info: info, compress: true],
      longpoll: [connect_info: info]
  end

  # A machine's screen (`LoopyardWeb.ScreenSocket`): one WebSocket per
  # screen, raw bytes in binary frames, signed in by the same session
  # cookie and CSRF token. No long-poll: its viewer is a native app's
  # bridge, never a page falling back.
  for {path, scheme} <- [{"/screen/secure", :https}, {"/screen", :http}] do
    socket path, LoopyardWeb.ScreenSocket,
      websocket: [connect_info: [session: {LoopyardWeb.Session, :options, [scheme]}]],
      longpoll: false
  end

  # Every answer says it is a Loopyard's. The app asks an address before it
  # opens it, and opens only one that says so (or presents the key the app
  # keeps for it): another site typed by mistake is never shown in the app,
  # with what a page may ask of the device. It names the product, as the
  # session cookie already does, and nothing about this computer.
  plug :loopyard

  defp loopyard(conn, _opts), do: Plug.Conn.put_resp_header(conn, "x-loopyard", "2")

  # Behind an https proxy (`--url https://…`), what it passes on is https.
  defp proxied(conn, opts), do: LoopyardWeb.Hosts.proxied(conn, opts)

  # Says what was asked for, when asked to (`LOOPYARD_TRACE`).
  plug LoopyardWeb.Trace

  # Before anything is given out: plain http only under a name that can only
  # mean this machine (`LoopyardWeb.Hosts`).
  plug :proxied
  plug LoopyardWeb.Hosts

  plug Plug.Static, at: "/", from: :loopyard, gzip: true, only: LoopyardWeb.static_paths()
  # The app's icons are the brand's own, served from where they are kept.
  plug Plug.Static, at: "/icons", from: {:brand, "priv/icons"}, gzip: false

  if code_reloading? do
    socket "/phoenix/live_reload/socket", Phoenix.LiveReloader.Socket
    plug Phoenix.LiveReloader
    plug Phoenix.CodeReloader
  end

  plug Plug.RequestId

  # Read before anyone is asked who they are, so a small limit. Files come
  # over a page's own connection (`allow_upload`), never as a form.
  plug Plug.Parsers,
    parsers: [:urlencoded, :json],
    pass: ["*/*"],
    json_decoder: Jason,
    length: 1_000_000

  plug Plug.MethodOverride
  plug Plug.Head
  plug LoopyardWeb.Session
  plug LoopyardWeb.Router
end
