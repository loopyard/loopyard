defmodule LoopyardWeb.Router do
  use LoopyardWeb, :router

  # What a page may load. Nothing from anywhere else: an image address in
  # something an agent wrote is never fetched, so a page cannot be made to
  # report to a stranger.
  @csp "default-src 'self'; img-src 'self' data: blob:; style-src 'self' 'unsafe-inline'; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'"

  # Every page: a session, the layout, what a page may load.
  pipeline :page do
    plug :accepts, ["html"]
    plug :fetch_session
    # The app's pass: a session where it has none, a pass where it has a session.
    plug LoopyardWeb.Pass
    plug :waiting_ticket
    plug :fetch_live_flash
    plug :put_root_layout, html: {LoopyardWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers, %{"content-security-policy" => @csp}
  end

  # What the native app's probe sends: a session and the owner's door, but
  # no forgery check, since `sendBeacon` cannot send a token
  # (`Hyperkit.Probe.Plug`).
  pipeline :report do
    plug :accepts, ["json"]
    plug :fetch_session
  end

  # Everyone's pages, behind the front door (`gate/2`).
  pipeline :owner do
    plug :gate
    # Through the relay, a person whose remote access is not paid for
    # reaches only the page that sells it.
    plug LoopyardWeb.RemoteGate
  end

  # What a program posts to with a one-time code and no browser: a runner
  # joining.
  pipeline :plain do
    plug :accepts, ["json", "text"]
  end

  # Following one agent with a watch link: the token in the address is the
  # key, and these pages have nothing on them that writes. They are their own
  # live session, so there is no way from one of them into the owner's pages
  # without a fresh request that meets the gate.
  scope "/watch", LoopyardWeb do
    pipe_through :page

    live_session :watch, on_mount: LoopyardWeb.Fresh do
      live "/:token", WatchLive, :show
      live "/:token/tasks/:task", TaskLive, :watch
    end

    get "/:token/artifacts/:sha", ArtifactController, :watch, log: false
  end

  # What another machine fetches to join: the script for its code, and
  # the program. No secrets in either, so no password; see
  # `InstallController`. The code is not written to the log.
  scope "/", LoopyardWeb do
    get "/machines/join/:code", InstallController, :script, log: false
    get "/download/:file", InstallController, :download
  end

  # A runner asking to join with the code in its line, showing its
  # machine's key, and then asking what became of that.
  scope "/", LoopyardWeb do
    pipe_through :plain
    post "/machines/join/:code", InstallController, :join, log: false
    post "/machines/join/:code/wait", InstallController, :wait, log: false
  end

  # Getting in: a link that works once, or a code to be allowed by. Outside
  # the door, since these are the ways through it.
  scope "/", LoopyardWeb do
    pipe_through :page

    # A link's code lets someone in: these are not written to the log.
    get "/join/:code", JoinController, :show, log: false
    get "/join/:code/you", JoinController, :you, log: false
    post "/join/:code", JoinController, :redeem, log: false

    live_session :welcome,
      on_mount: LoopyardWeb.Fresh,
      session: {LoopyardWeb.WelcomeLive, :page_session, []} do
      live "/welcome", WelcomeLive, :index
    end

    get "/welcome/trouble", TroubleController, :show
  end

  scope "/", LoopyardWeb do
    pipe_through [:page, :owner]

    get "/hello", HelloController, :ask
    post "/hello", HelloController, :name
    post "/signout", JoinController, :signout
    # The app saying where alerts to this device go (`Notices`, app.js).
    post "/alerts/device", AlertsController, :device
    # Where connecting the app used to be its own page.
    # "Open in the app", from whatever page it was pressed on.
    get "/app/here", AppController, :here
    get "/app/arrived/:mark", AppController, :arrived
    # Where an agent's settings were a page of their own (until Dec 2026).
    get "/agents/:id/settings", AppController, :agent_settings

    live_session :app,
      on_mount: [LoopyardWeb.Me, LoopyardWeb.RemoteGate, LoopyardWeb.DemoAccounts] do
      live "/", AgentsLive, :index
      live "/home", AgentsLive, :home
      live "/agents", RailPageLive, :index
      live "/agents/new", NewAgentLive, :new
      live "/agents/:id", AgentLive, :show
      live "/agents/:id/chat", AgentLive, :chat
      # The right column alone: the app's wide window shows it as the
      # split's inspector beside the agent (`data-shell-pane`).
      live "/agents/:id/side", AgentLive, :side
      # The same column on a phone, where the app opens it as a sheet.
      live "/agents/:id/details", AgentLive, :details
      live "/agents/:id/process", ProcessLive, :show
      live "/agents/:id/files", FilesLive, :show
      live "/agents/:id/items/:item", ItemLive, :show
      live "/agents/:id/turns/:item", TurnLive, :show
      live "/agents/:id/pictures/:sha", AgentLive, :picture
      # The conversation, with one of its pictures in the message box: what
      # is written there is about it.
      live "/agents/:id/pictures/:sha/reply", AgentLive, :show
      live "/agents/:id/attach", AttachLive, :show
      live "/agents/:id/model", ModelLive, :show
      live "/agents/:id/account", AgentAccountLive, :show
      # Continuing it on another machine: set up here, watched on its page.
      live "/agents/:id/move", AgentMoveLive, :show
      live "/agents/:id/tasks/:task", TaskLive, :show
      live "/agents/:id/sub-agents", SubAgentsLive, :show
      live "/settings", SettingsLive, :index
      live "/permissions", PermissionsLive, :index
      live "/alerts", AlertsLive, :index
      live "/remote", RemoteLive, :index
      # What a subscription to remote access gets, and buying one.
      live "/remote/subscription", RemoteSubscriptionLive, :show
      # Being tried out, and linked from nowhere: browsers through the relay.
      live "/remote/browser", RemoteLive, :browser
      live "/app", AppLive, :index
      live "/activity", FleetLive, :index
      live "/inference", AccountsLive, :index
      live "/accounts", AccountsLive, :index
      live "/accounts/new", AccountsLive, :new
      live "/accounts/new/claude", ClaudeAccountLive, :claude
      live "/accounts/new/codex", CodexAccountLive, :new
      live "/accounts/new/gemini", GoogleAccountLive, :new
      live "/accounts/new/gemini/key", GeminiAccountLive, :new
      live "/accounts/:id", AccountLive, :show
      live "/accounts/:id/agents", FleetLive, :account
      live "/accounts/:id/settings", AccountLive, :settings
      live "/accounts/:id/codex", CodexAccountLive, :renew
      live "/accounts/:id/gemini", GoogleAccountLive, :renew
      live "/accounts/:id/gemini/key", GeminiAccountLive, :renew
      # Several agents moved from one machine to another.
      live "/moves", MovesLive, :index
      live "/machines", MachinesLive, :index
      live "/machines/new", MachinesLive, :new
      live "/machines/asking", MachinesLive, :asking
      live "/software", MachinesLive, :software
      # Where it was.
      live "/machines/software", MachinesLive, :moved
      live "/machines/:id", MachinesLive, :show
      live "/machines/:id/cpu", MachinesLive, :cpu
      live "/machines/:id/memory", MachinesLive, :memory
      live "/machines/:id/disk", MachinesLive, :disk
      live "/machines/:id/agents", FleetLive, :machine
      live "/machines/:id/ports", PortsLive, :machine
      live "/machines/:id/software", MachinesLive, :installed
      live "/machines/:id/connection", MachinesLive, :connection
      live "/machines/:id/settings", MachinesLive, :settings
      live "/machines/:id/terminal", TerminalLive, :show
      live "/machines/:id/screen", ScreenLive, :show
      live "/ports", PortsLive, :index
      live "/ports/:listen", PortLive, :show
      live "/ports/:listen/sharing", PortLive, :sharing
      live "/ports/:listen/details", PortLive, :details
      live "/people", PeopleLive, :index
      live "/people/new", PeopleLive, :new
      live "/devices", DevicesLive, :index
      live "/devices/new", AddDeviceLive, :new
      live "/devices/asking", AskingLive, :index
      live "/devices/:id", DeviceLive, :show
      live "/people/devices/new", AddDeviceLive, :new
      live "/people/:id", PersonLive, :show
    end

    get "/agents/:id/attached/:ref", ArtifactController, :attached
    get "/agents/:id/arriving/:key", ArrivingController, :show, log: false
    put "/agents/:id/arriving/:key", ArrivingController, :update, log: false
    get "/agents/:id/artifacts/:sha", ArtifactController, :show
    get "/agents/:id/items/:item/raw", ItemController, :raw
    # The port at `listen` in a browser of the person's own: a redirect to
    # it with a ticket, for the app's own view of a port to hand on.
    get "/ports/:listen/browser", PortController, :browser
  end

  scope "/" do
    pipe_through [:report, :owner]

    forward "/probe", Hyperkit.Probe.Plug,
      store: Loopyard.Probes,
      who: &LoopyardWeb.Shell.who/1
  end

  # A sound to work to (packages/aural), behind the same door as the pages.
  scope "/" do
    pipe_through [:page, :owner]
    forward "/aural", Aural.Plug
  end

  # A device not signed in carries a ticket in its own session: what makes
  # its Connect the same request again when its page comes back after a
  # lock or a network change (`Loopyard.Pairing.resume/3`). Random, and
  # worth nothing to anyone else: it is never shown, and it lets nobody in.
  defp waiting_ticket(conn, _opts) do
    if get_session(conn, "device") || get_session(conn, "waiting"),
      do: conn,
      else:
        put_session(
          conn,
          "waiting",
          Base.url_encode64(:crypto.strong_rand_bytes(18), padding: false)
        )
  end

  # The one front door. A request gets in when its session holds a device's
  # secret (`Loopyard.People`): no password, and nothing for being on the
  # same network or the same machine.
  defp gate(conn, _opts) do
    # A browser at the relay's address is let in only while browser access
    # is on: one signed in there before it was turned off is not carried on.
    signed =
      if LoopyardWeb.Remote.browser?(conn),
        do: nil,
        else: Loopyard.People.authenticate(get_session(conn, "device"))

    case signed do
      {person, device} ->
        Loopyard.People.seen(device, LoopyardWeb.Remote.from(conn))

        conn
        |> assign(:person, person)
        |> assign(:device, device)
        |> put_session(:live_socket_id, Loopyard.People.socket_id(device.id))

      # The public demo lets a stranger in as an owner of their own, with
      # nobody to press Allow (`Loopyard.Demo`): only when it is started so.
      nil when conn.method == "GET" ->
        case demo_visitor(conn) do
          secret when is_binary(secret) ->
            # The same page again, now with a session: the app's pass and
            # the page's own session are made as for anyone signed in.
            conn
            |> configure_session(renew: true)
            |> clear_session()
            |> put_session("device", secret)
            |> Phoenix.Controller.redirect(to: Phoenix.Controller.current_path(conn))
            |> halt()

          nil ->
            shut_out(conn)
        end

      nil ->
        conn |> send_resp(401, "Sign in first.\n") |> halt()
    end
  end

  defp demo_visitor(conn) do
    if not LoopyardWeb.Remote.browser?(conn) do
      ua = conn |> get_req_header("user-agent") |> List.first()
      Loopyard.Demo.let_in(ua, LoopyardWeb.Remote.from(conn))
    end
  end

  defp shut_out(conn) do
    # A session that names a device which is no longer one: it was
    # signed in here and has been signed out. Said so, where a device
    # that was never signed in is only shown the way in.
    to =
      if get_session(conn, "device") && not LoopyardWeb.Remote.browser?(conn),
        do: "/welcome?signed_out=1",
        else: "/welcome"

    # A fresh session, but the same device asking: its waiting ticket
    # and its forgery token go on, so a page it already has open (a
    # Connect waiting in another tab) still works once it is allowed.
    kept = Map.take(get_session(conn), ["waiting", "_csrf_token"])

    conn
    |> configure_session(renew: true)
    |> clear_session()
    |> then(&Enum.reduce(kept, &1, fn {k, v}, conn -> put_session(conn, k, v) end))
    |> put_session("back", Phoenix.Controller.current_path(conn))
    |> Phoenix.Controller.redirect(to: to)
    |> halt()
  end
end
