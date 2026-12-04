defmodule LoopyardWeb.HelloController do
  @moduledoc """
  Who is at this browser. Not an account and not a password: a name, asked for
  once and kept in the browser's session, so that the people sharing a
  Loopyard can see who is here and who typed what. Getting in at all is the
  front door's business (`loopyard server password`), not this.
  """
  use LoopyardWeb, :controller

  def ask(conn, _params),
    do: render(conn, :ask, name: get_session(conn, "name") || "", page_title: "Your name")

  def name(conn, %{"name" => name}) do
    case name |> String.trim() |> String.slice(0, 40) do
      "" ->
        redirect(conn, to: ~p"/hello")

      name ->
        conn
        |> put_session("name", name)
        |> delete_session("back")
        |> redirect(to: get_session(conn, "back") || ~p"/")
    end
  end
end
