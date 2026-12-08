defmodule LoopyardWeb.Shell do
  @moduledoc """
  What the server knows of the native app: its web views name themselves in
  the user agent (`LoopyardShell/<build>`, read by `Hyperkit.Shell`). Used
  only to draw less where the app shows less; a page is the same page either
  way.
  """

  @doc "Whether this page is being drawn for the app: asked of a live socket, or of the request."
  def app?(conn_or_socket), do: Hyperkit.Shell.app?(conn_or_socket)

  @doc """
  Whether the app asking draws, in a wide window's toolbar alone, what a
  page marks for it (`data-shell-toolbar="only"`). Builds up to 24 drew it
  on a phone's bar too, so they are not given it.
  """
  def wide_items?(socket), do: (Hyperkit.Shell.build(socket) || 0) > 24

  @doc "Who sent a probe report (`Hyperkit.Probe.Plug`): the name this browser gave."
  def who(conn), do: Plug.Conn.get_session(conn, "name")
end
