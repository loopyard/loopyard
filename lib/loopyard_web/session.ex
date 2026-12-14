defmodule LoopyardWeb.Session do
  @moduledoc """
  The session cookie: its name and how it is kept, for everything that
  reads or writes it (the endpoint's pages, its live sockets, and the door
  on forwarded ports).

  There are two, one for each way a page is reached, and a request only
  ever has the one for its own:

  - **Over https** it is `__Host-loopyard2`. A browser takes a cookie with
    that prefix only from this exact host, over https, for every path: no
    other name under the same domain (another Loopyard at the relay, say)
    can set one for this server, and it is never sent in the open.
  - **Over http** (this computer's own address) it is `_loopyard2`: the
    prefix needs https.

  The name carries the port, except on the usual one: a browser sends a
  cookie to every port of a host, so two Loopyards opened as `localhost`
  would otherwise each take the other's session for a signed-out one of
  its own.
  """

  @kept [
    store: :cookie,
    signing_salt: "loopyard2-session",
    same_site: "Lax",
    # Kept for a year, not until the browser closes: a phone ends a browser's
    # session whenever it likes, and would ask for the name again each time.
    max_age: 365 * 24 * 60 * 60
  ]

  @type scheme :: :http | :https

  @doc "The cookie's name for pages reached over `scheme`."
  @spec name(scheme) :: String.t()
  def name(:https), do: "__Host-loopyard2" <> port()
  def name(:http), do: "_loopyard2" <> port()

  @doc "Both names: for telling Loopyard's cookie from a page's own."
  def names, do: [name(:https), name(:http)]

  @doc "`Plug.Session`'s options for pages reached over `scheme`."
  @spec options(scheme) :: keyword
  def options(scheme) when scheme in [:http, :https],
    do: [key: name(scheme), secure: scheme == :https] ++ @kept

  @doc "`Plug.Session`, with the options of the request's own scheme."
  def call(%Plug.Conn{scheme: scheme} = conn, _opts) do
    scheme = if scheme == :https, do: :https, else: :http
    Plug.Session.call(conn, started(scheme))
  end

  def init(opts), do: opts

  # The port is not known when this is compiled, so the options are made
  # as the server runs, once for each name.
  defp started(scheme) do
    name = name(scheme)

    case :persistent_term.get({__MODULE__, scheme}, nil) do
      {^name, opts} ->
        opts

      _ ->
        opts = Plug.Session.init(options(scheme))
        :persistent_term.put({__MODULE__, scheme}, {name, opts})
        opts
    end
  end

  defp port do
    case Application.get_env(:loopyard, :port, 4040) do
      4040 -> ""
      port -> "_#{port}"
    end
  end
end
