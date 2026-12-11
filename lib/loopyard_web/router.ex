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

  # The owner's pages, behind the password once one is set.
  pipeline :owner do
    plug :gate
    plug :named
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

    get "/:token/artifacts/:sha", ArtifactController, :watch
  end

  # What another machine fetches to join: a script and the program. No
  # secrets in either, so no password; see `InstallController`.
  scope "/", LoopyardWeb do
    get "/install.sh", InstallController, :script
    get "/download/:file", InstallController, :download
  end

  scope "/", LoopyardWeb do
    pipe_through [:page, :owner]

    get "/hello", HelloController, :ask
    post "/hello", HelloController, :name

    live_session :app, on_mount: LoopyardWeb.Me do
      live "/", AgentsLive, :index
      live "/agents", RailPageLive, :index
      live "/agents/new", AgentsLive, :new
      live "/agents/:id", AgentLive, :show
      live "/agents/:id/chat", AgentLive, :chat
      # The right column alone: the app's wide window shows it as the
      # split's inspector beside the agent (`data-shell-pane`).
      live "/agents/:id/side", AgentLive, :side
      live "/agents/:id/process", ProcessLive, :show
      live "/agents/:id/files", FilesLive, :show
      live "/agents/:id/items/:item", ItemLive, :show
      live "/agents/:id/turns/:item", AgentLive, :turn
      live "/agents/:id/pictures/:sha", AgentLive, :picture
      live "/agents/:id/attach", AttachLive, :show
      live "/agents/:id/model", ModelLive, :show
      live "/agents/:id/account", AgentAccountLive, :show
      live "/agents/:id/tasks/:task", TaskLive, :show
      live "/settings", SettingsLive, :index
      live "/fleet", FleetLive, :index
      live "/accounts", AccountsLive, :index
      live "/accounts/new", AccountsLive, :new
      live "/accounts/:id", AccountLive, :show
      live "/machines", MachinesLive, :index
      live "/machines/new", MachinesLive, :new
      live "/machines/:id", MachinesLive, :show
      live "/ports", PortsLive, :index
      live "/ports/:listen", PortLive, :show
    end

    get "/agents/:id/artifacts/:sha", ArtifactController, :show
    get "/agents/:id/items/:item/raw", ItemController, :raw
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

  # The one front door: once a password is set (`loopyard server password`),
  # every page asks for it. The user name is not looked at.
  # Past the door, a browser says once what to call its person.
  defp named(conn, _opts) do
    name = get_session(conn, "name")

    cond do
      # Written again on each page so the cookie's year starts over, and so
      # one from before it had a life gets one.
      name && conn.request_path != "/hello" ->
        put_session(conn, "name", name)

      conn.request_path == "/hello" ->
        conn

      conn.method == "GET" ->
        conn
        |> put_session("back", conn.request_path)
        |> Phoenix.Controller.redirect(to: "/hello")
        |> halt()

      true ->
        conn |> Phoenix.Controller.redirect(to: "/hello") |> halt()
    end
  end

  defp gate(conn, _opts) do
    if Loopyard.Password.set?() do
      with {_user, password} <- Plug.BasicAuth.parse_basic_auth(conn),
           true <- Loopyard.Password.check(password) do
        conn
      else
        _ -> conn |> Plug.BasicAuth.request_basic_auth(realm: "Loopyard") |> halt()
      end
    else
      conn
    end
  end
end
