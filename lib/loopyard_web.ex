defmodule LoopyardWeb do
  @moduledoc "The web side of the mothership: the pages, and the socket runners dial."

  def static_paths, do: ~w(assets icons manifest.webmanifest favicon.ico robots.txt)

  def router do
    quote do
      use Phoenix.Router, helpers: false
      import Plug.Conn
      import Phoenix.Controller
      import Phoenix.LiveView.Router
    end
  end

  def controller do
    quote do
      use Phoenix.Controller, formats: [:html]
      import Plug.Conn
      unquote(verified_routes())
    end
  end

  def live_view do
    quote do
      use Phoenix.LiveView
      unquote(html_helpers())
    end
  end

  def html do
    quote do
      use Phoenix.Component
      import Phoenix.Controller, only: [get_csrf_token: 0]
      unquote(html_helpers())
    end
  end

  defp html_helpers do
    quote do
      import Phoenix.HTML
      import LoopyardWeb.UI
      import LoopyardWeb.UI.Frame
      import LoopyardWeb.UI.Look
      import LoopyardWeb.UI.Display
      import LoopyardWeb.UI.Rail
      import LoopyardWeb.UI.Words
      import LoopyardWeb.UI.Panel
      import LoopyardWeb.UI.Graph
      import LoopyardWeb.UI.Listing
      import LoopyardWeb.UI.PortMenu
      alias Phoenix.LiveView.JS
      alias LoopyardWeb.Flow
      unquote(verified_routes())
    end
  end

  def verified_routes do
    quote do
      use Phoenix.VerifiedRoutes,
        endpoint: LoopyardWeb.Endpoint,
        router: LoopyardWeb.Router,
        statics: LoopyardWeb.static_paths()
    end
  end

  defmacro __using__(which) when is_atom(which), do: apply(__MODULE__, which, [])
end
