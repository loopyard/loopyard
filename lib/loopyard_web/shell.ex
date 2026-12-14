defmodule LoopyardWeb.Shell do
  @moduledoc """
  What the server knows of the native app: its web views name themselves in
  the user agent (`LoopyardShell/<build>`, read by `Hyperkit.Shell`). Used
  only to draw less where the app shows less; a page is the same page either
  way.
  """

  @doc "Whether this page is being drawn for the app: asked of a live socket, or of the request."
  def app?(conn_or_socket), do: Hyperkit.Shell.app?(conn_or_socket)

  @doc "Who sent a probe report (`Hyperkit.Probe.Plug`): the person's id, behind the front door."
  def who(%Plug.Conn{assigns: %{person: %{id: id}}}), do: id
  def who(_conn), do: nil
end
