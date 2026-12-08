defmodule LoopyardWeb.ProbeController do
  @moduledoc """
  Where the native app's probe sends how a page performed (`Loopyard.Probes`),
  and where an agent reads the newest report for each page. Behind the
  owner's door like every page; the report comes by `sendBeacon`, which sends
  the page's cookies but no CSRF token, so this route is outside the forgery
  check. A forged report can only add a line to a log.
  """
  use LoopyardWeb, :controller

  def create(conn, params) do
    report = Map.drop(params, ["_format"])
    Loopyard.Probes.put(report, get_session(conn, "name"))
    send_resp(conn, 204, "")
  end

  def index(conn, _params), do: json(conn, Loopyard.Probes.latest())
end
