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
  Whether this app has its own screen of the servers it knows, which a
  page can ask it to show (`loopyard://route?show=servers`, from build
  135). An earlier build would do nothing with the link, so it is not
  shown one.
  """
  def servers?(conn_or_socket), do: (Hyperkit.Shell.build(conn_or_socket) || 0) >= 135

  @doc """
  Whether this app chooses the way it connects (by itself, only directly,
  only through the relay) on its own connection screen, from build 136. A
  page offers the choice only to an earlier build, which has it nowhere
  else: how a device connects is the device's, and remote access is only
  whether the relay is there to use.
  """
  def chooses_way?(conn_or_socket), do: (Hyperkit.Shell.build(conn_or_socket) || 0) >= 136

  @doc """
  The app's own screens a page of this request can ask for, or nil in a
  browser: `connection` (how it reaches this server, of a server it holds
  by key, so over https) and `servers` (`servers?/1`). Asked at mount.
  """
  def screens(%Phoenix.LiveView.Socket{} = socket) do
    if app?(socket) do
      %{
        connection:
          match?(%URI{scheme: "https"}, Phoenix.LiveView.get_connect_info(socket, :uri)),
        servers: servers?(socket)
      }
    end
  end

  @doc """
  This page is finished (what it was about is gone, its work is done). It
  never says where to go: that is right in a tab and wrong in a window or
  a sheet. In the app whatever holds the page closes (its window, its
  sheet, the screen pushed for it), and a page with nothing over it goes to
  `to`; a browser goes to `to`. The page's frame carries the way out
  (`UI.Frame.done/1`, in every `focus` and `window`), and the page keeps
  whether it is drawn for the app as `@app`, from its mount (the only
  place a live page can ask).
  """
  def done(%{assigns: %{app: app}} = socket, to \\ "/") when is_boolean(app) do
    if app,
      do: Phoenix.LiveView.push_event(socket, "dismiss", %{}),
      else: Phoenix.LiveView.push_navigate(socket, to: to)
  end

  @doc "Who sent a probe report (`Hyperkit.Probe.Plug`): the person's id, behind the front door."
  def who(%Plug.Conn{assigns: %{person: %{id: id}}}), do: id
  def who(_conn), do: nil
end
