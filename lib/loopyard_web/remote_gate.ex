defmodule LoopyardWeb.RemoteGate do
  @moduledoc """
  Whether this Loopyard may be used through the relay. Loopyard Pro pays
  for that, for everyone on a server: while this one has none, a signed-in
  person who comes in through the relay (`LoopyardWeb.Remote.relayed?/1`)
  is taken to the page that sells it (`/remote/subscription`) and can use
  nothing else that way. On this computer or its own network nothing is
  ever gated, and the owner is not special.

  The rule is `Loopyard.Remote.Shop.covered?/0`, which machines through
  the relay are held to as well.

  Through the relay, uncovered, these still work, or nobody could ever be
  let in or subscribe: everything outside the front door (`/welcome`,
  `/join/…`, `/watch/…`, static files), and behind it `/remote/subscription`
  (its page and hook), `/signout`, `/hello` (naming yourself after joining),
  `/devices/new` (allowing your own next device), `/app/arrived/…` and the
  app's `/probe`. The forwarded ports' door asks the same
  (`Loopyard.Ports.Door`).
  """
  import Plug.Conn
  import Phoenix.LiveView, only: [redirect: 2]

  alias Loopyard.Remote.Shop

  @to "/remote/subscription"

  # Paths (and pages) may be reached through the relay uncovered.
  @open ["/remote/subscription", "/signout", "/hello", "/devices/new", "/people/devices/new"]
  @open_views [LoopyardWeb.RemoteSubscriptionLive, LoopyardWeb.AddDeviceLive]

  @doc "Where an uncovered person is taken."
  def to, do: @to

  # --- the plug, after the front door (`gate`) ---

  def init(opts), do: opts

  def call(%Plug.Conn{assigns: %{person: _}} = conn, _opts) do
    if open?(conn.request_path) or not LoopyardWeb.Remote.relayed?(conn) or Shop.covered?() do
      conn
    else
      conn |> Phoenix.Controller.redirect(to: @to) |> halt()
    end
  end

  def call(conn, _opts), do: conn

  defp open?(path),
    do:
      path in @open or String.starts_with?(path, ["/app/arrived/", "/probe"]) or
        path == "/remote/subscription/"

  # --- every page as it mounts, live navigation too (after `Me`) ---

  def on_mount(:default, _params, _session, socket) do
    person = socket.assigns[:person]

    if socket.view in @open_views or person == nil or
         not LoopyardWeb.Remote.relayed?(socket) or Shop.covered?(),
       do: {:cont, socket},
       else: {:halt, redirect(socket, to: @to)}
  end
end
