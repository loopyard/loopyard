defmodule LoopyardWeb.Guide do
  @moduledoc """
  The one page this server shows over plain http: what comes before its
  certificate warning.

  Another device reaches this server over TLS with the server's own
  certificate, which no browser knows, so the browser warns before the
  server can say anything. The QR code on Add a device therefore opens this
  page first, on its own port with no TLS: it says the device has arrived,
  draws the three warnings and the button to press on each, and links on
  to the encrypted address. Nothing goes to loopyard.ai, so it works on a
  network with no way out.

  It serves this page and the stylesheet, nothing else: no session, no
  cookie, no part of the app. The code in its address is an asking link
  (`Loopyard.Links` kind "ask"), which lets nobody in by itself, so it
  crossing the network in the clear gives nobody anything. Any other kind
  of link is not shown here. Opening it tells the page that made the code
  (`LoopyardWeb.AddDeviceLive`), so that page can tick off the step.
  """
  use Plug.Router

  alias Loopyard.{Links, People}

  plug Plug.Static, at: "/", from: :loopyard, gzip: false, only: ~w(assets)
  plug :match
  plug :dispatch

  @doc "The port the guide listens on, or nil when it is not listening."
  def port, do: Application.get_env(:loopyard, :guide_port)

  @doc "The listener, for a supervisor: plain http on `ip`, `port`."
  def child_spec({ip, port}) do
    Supervisor.child_spec({Bandit, plug: __MODULE__, ip: ip, port: port}, id: __MODULE__)
  end

  get "/add/:code" do
    case Links.peek(code) do
      {:ok, %{"kind" => "ask"}} ->
        {name, _kind} = People.describe(conn |> get_req_header("user-agent") |> List.first())
        Loopyard.broadcast(LoopyardWeb.JoinController.topic(code), {:link, :guided, name})

        https = Application.get_env(:loopyard, :port)
        host = conn.host |> bracket()

        html =
          LoopyardWeb.GuideHTML.page(%{
            url: "https://#{host}:#{https}/join/#{code}",
            host: host,
            name: LoopyardWeb.Flow.name()
          })

        conn
        |> put_resp_content_type("text/html")
        |> put_resp_header("cache-control", "no-store")
        |> put_resp_header("referrer-policy", "no-referrer")
        |> put_resp_header("x-frame-options", "DENY")
        |> send_resp(200, html)

      _ ->
        conn
        |> put_resp_content_type("text/html")
        |> send_resp(410, LoopyardWeb.GuideHTML.gone(%{}))
    end
  end

  match _ do
    send_resp(conn, 404, "Not found")
  end

  defp bracket(host), do: if(String.contains?(host, ":"), do: "[#{host}]", else: host)
end
