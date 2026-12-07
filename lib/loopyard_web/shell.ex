defmodule LoopyardWeb.Shell do
  @moduledoc """
  What the server knows of the native app: its web views name themselves in
  the user agent (`LoopyardShell/<build>`). Used only to draw less where the
  app shows less; a page is the same page either way.
  """

  @doc "Whether this page is being drawn for the app: asked of a live socket, or of the request."
  def app?(%Plug.Conn{} = conn),
    do: conn |> Plug.Conn.get_req_header("user-agent") |> List.first() |> named?()

  def app?(socket), do: socket |> Phoenix.LiveView.get_connect_info(:user_agent) |> named?()

  defp named?(agent) when is_binary(agent), do: String.contains?(agent, "LoopyardShell/")
  defp named?(_), do: false
end
