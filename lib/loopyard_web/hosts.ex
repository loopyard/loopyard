defmodule LoopyardWeb.Hosts do
  @moduledoc """
  The plain-http listener answers only to names that can only mean this
  machine.

  Plain http is loopback only, and on loopback there is no password. A web
  page somewhere else cannot read what `http://localhost:4040` answers: the
  browser keeps sites apart by name. But a page can give its own name this
  machine's loopback address (DNS rebinding), and then the browser takes
  Loopyard's pages for that site's own, and the page could work every agent
  here. So a request that arrived over plain http is answered only when the
  name it asked for is `localhost`, an IP address written out (a name is what
  gets rebound, never a number), this machine's own name, or the address
  `--url` names (a proxy in front, which passes its own name on).

  Requests that arrived over TLS are not looked at: there the certificate
  nobody signed already stops a browser taking Loopyard for another site.

  The live connection needs a signed token from a page, and no page is given
  out under a wrong name, so this holds for it too.
  """
  import Plug.Conn

  def init(opts), do: opts

  def call(%Plug.Conn{scheme: :http} = conn, _opts) do
    if allowed?(conn.host) do
      conn
    else
      conn
      |> put_resp_content_type("text/plain")
      |> send_resp(
        403,
        "Loopyard on this machine is opened at http://localhost:#{conn.port}, " <>
          "not at #{conn.host}.\n"
      )
      |> halt()
    end
  end

  def call(conn, _opts), do: conn

  @doc """
  A request the proxy `--url` names passed on over plain http, when that
  address is https: taken as the https it was where the browser is. Its
  cookies are then the https ones (`__Host-`, `LoopyardWeb.Session`), as
  its page's live socket (`/live/secure`, chosen by the page's own
  `https:`) expects. Plain http is loopback only, so only the proxy on
  this machine (or Fly's, through a forwarder) reaches it this way.
  """
  def proxied(%Plug.Conn{scheme: :http, host: host} = conn, _opts) do
    if is_binary(host) and
         String.downcase(host) in Application.get_env(:loopyard, :https_hosts, []),
       do: %{conn | scheme: :https, port: 443},
       else: conn
  end

  def proxied(conn, _opts), do: conn

  @doc "Whether `host` can only mean this machine (or the proxy `--url` names)."
  def allowed?(host) when is_binary(host) do
    host = host |> String.downcase() |> String.trim_trailing(".")

    host == "localhost" or String.ends_with?(host, ".localhost") or ip?(host) or
      host in own_names() or host in Application.get_env(:loopyard, :hosts, [])
  end

  def allowed?(_), do: false

  defp ip?(host) do
    host = host |> String.trim_leading("[") |> String.trim_trailing("]")
    match?({:ok, _}, host |> String.to_charlist() |> :inet.parse_address())
  end

  defp own_names do
    case :inet.gethostname() do
      {:ok, name} ->
        name = name |> to_string() |> String.downcase()
        short = name |> String.split(".") |> hd()
        Enum.uniq([name, short, short <> ".local"])

      _ ->
        []
    end
  end
end
