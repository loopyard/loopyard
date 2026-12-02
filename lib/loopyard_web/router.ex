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
      live "/accounts", AccountsLive, :index
      live "/machines", MachinesLive, :index
    end

    get "/agents/:id/artifacts/:sha", ArtifactController, :show
  end

  # The one front door. Loopyard listens on loopback unless told otherwise;
  # when LOOPYARD_PASSWORD is set every page asks for it.
  defp gate(conn, _opts) do
    case Application.get_env(:loopyard, :password) do
      password when is_binary(password) and password != "" ->
        Plug.BasicAuth.basic_auth(conn, username: "loopyard", password: password)

      _ ->
        conn
    end
  end
end
