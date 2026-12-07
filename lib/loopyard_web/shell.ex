defmodule LoopyardWeb.Shell do
  @moduledoc """
  What the server knows of the native app: its web views name themselves in
  the user agent (`LoopyardShell/<build>`). Used only to draw less where the
  app shows less; a page is the same page either way.
  """

  @doc "Whether this page is being drawn for the app."
  def app?(socket) do
    case Phoenix.LiveView.get_connect_info(socket, :user_agent) do
      agent when is_binary(agent) -> String.contains?(agent, "LoopyardShell/")
      _ -> false
    end
  end
end
