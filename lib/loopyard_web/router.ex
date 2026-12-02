defmodule LoopyardWeb.Router do
  use LoopyardWeb, :router

  # What a page may load. Nothing from anywhere else: an image address in
  # something an agent wrote is never fetched, so a page cannot be made to
  # report to a stranger.
  @csp "default-src 'self'; img-src 'self' data: blob:; style-src 'self' 'unsafe-inline'; object-src 'none'; base-uri 'self'; form-action 'self'; frame-ancestors 'none'"

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {LoopyardWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers, %{"content-security-policy" => @csp}
    plug :gate
  end

  scope "/", LoopyardWeb do
    pipe_through :browser

    live_session :app do
      live "/", AgentsLive, :index
      live "/agents/new", AgentsLive, :new
      live "/agents/:id", AgentLive, :show
      live "/agents/:id/tasks/:task", TaskLive, :show
      live "/fleet", FleetLive, :index
      live "/accounts", AccountsLive, :index
      live "/machines", MachinesLive, :index
    end

    get "/agents/:id/artifacts/:sha", ArtifactController, :show
  end

  # The one front door: once a password is set (`loopyard server password`),
  # every page asks for it. The user name is not looked at.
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
