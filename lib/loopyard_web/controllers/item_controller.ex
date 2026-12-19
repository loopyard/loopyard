defmodule LoopyardWeb.ItemController do
  @moduledoc """
  The plain text of one message or command, fetched when a reader copies it
  or expands a long message in chat.
  """
  use LoopyardWeb, :controller

  alias Loopyard.Agents
  alias LoopyardWeb.Chat

  def raw(conn, %{"id" => id, "item" => key}) do
    with true <- Loopyard.id?(id),
         %{archived: false} <- Agents.get(id),
         true <- key =~ ~r/\A[A-Za-z0-9_-]{1,128}\z/,
         %{} = item <- Chat.find_item(id, key) do
      conn
      |> put_resp_content_type("text/plain")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> send_resp(200, Chat.raw(item))
    else
      _ -> send_resp(conn, 404, "Not found")
    end
  end
end
