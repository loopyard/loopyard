defmodule LoopyardWeb.Trace do
  @moduledoc """
  A line in the log for every request, when the server is started with
  `LOOPYARD_TRACE=1`: who asked, for what, over which HTTP, and what they
  got. Off otherwise. For finding out what a browser really did, such as a
  phone that shows nothing after its certificate warning.
  """
  @behaviour Plug
  require Logger

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    if System.get_env("LOOPYARD_TRACE") in [nil, "", "0"] do
      conn
    else
      started = System.monotonic_time(:millisecond)
      agent = conn |> Plug.Conn.get_req_header("user-agent") |> List.first() |> brief()
      mode = conn |> Plug.Conn.get_req_header("sec-fetch-mode") |> List.first()
      dest = conn |> Plug.Conn.get_req_header("sec-fetch-dest") |> List.first()

      Plug.Conn.register_before_send(conn, fn conn ->
        Logger.info(
          "trace #{:inet.ntoa(conn.remote_ip)} #{conn.scheme} #{Plug.Conn.get_http_protocol(conn)} " <>
            "#{conn.method} #{quiet(conn.request_path)} -> #{conn.status} " <>
            "#{System.monotonic_time(:millisecond) - started}ms dest=#{dest} mode=#{mode} #{agent}"
        )

        conn
      end)
    end
  end

  defp brief(nil), do: "-"

  defp brief(agent) do
    cond do
      agent =~ "iPhone" -> "iPhone"
      agent =~ "iPad" -> "iPad"
      agent =~ "Macintosh" -> "Mac"
      true -> String.slice(agent, 0, 24)
    end
  end

  # A path that carries what lets someone in or lets them watch is not
  # written out.
  defp quiet("/join/" <> _), do: "/join/…"
  defp quiet("/watch/" <> _), do: "/watch/…"
  defp quiet(path), do: path
end
