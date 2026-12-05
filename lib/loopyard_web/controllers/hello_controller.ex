defmodule LoopyardWeb.HelloController do
  @moduledoc """
  Who is at this browser. Not an account and not a password: a name, asked for
  once and kept in the browser's session, so that the people sharing a
  Loopyard can see who is here and who typed what. Getting in at all is the
  front door's business (`loopyard server password`), not this.
  """
  use LoopyardWeb, :controller

  alias LoopyardWeb.Presence

  def ask(conn, _params) do
    name = get_session(conn, "name") || ""
    # Who is here already: a person joining from a second device picks their
    # own name instead of typing it a second way and becoming a second person.
    here = for {other, _} <- Presence.people(), not Presence.same?(other, name), do: other
    render(conn, :ask, name: name, here: here, page_title: "Your name")
  end

  def name(conn, %{"name" => name}) do
    case name |> String.split() |> Enum.join(" ") |> String.slice(0, 40) do
      "" ->
        redirect(conn, to: ~p"/hello")

      name ->
        # Typed as someone here is called, it is that person, spelled their way.
        name =
          Enum.find_value(Presence.people(), name, fn {other, _} ->
            Presence.same?(other, name) && other
          end)

        conn
        |> put_session("name", name)
        |> delete_session("back")
        |> redirect(to: get_session(conn, "back") || ~p"/")
    end
  end
end
