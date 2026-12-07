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

    render(conn, :ask,
      name: name,
      here: here,
      # Someone with a name is changing it, over the page they were on: it is
      # saved where it stands, and the way out goes back there.
      changing: name != "",
      # Said in the address, not kept in the session: the pages loading
      # again at the same moment each write the session back as they read it.
      saved: name != "" and conn.params["saved"] == "1",
      from: from(conn),
      page_title: "Your name"
    )
  end

  def name(conn, %{"name" => name} = params) do
    was = get_session(conn, "name")

    case name |> String.split() |> Enum.join(" ") |> String.slice(0, 40) do
      "" ->
        redirect(conn, to: ~p"/hello")

      name ->
        # Typed as someone here is called, it is that person, spelled their way.
        name =
          Enum.find_value(Presence.people(), name, fn {other, _} ->
            Presence.same?(other, name) && other
          end)

        conn = put_session(conn, "name", name)

        if was do
          # Pages this person has open show the old name: each loads again.
          LoopyardWeb.Me.renamed(was)
          from = local(params["from"])

          said = if from, do: [saved: 1, from: from], else: [saved: 1]
          redirect(conn, to: ~p"/hello?#{said}")
        else
          conn
          |> delete_session("back")
          |> redirect(to: get_session(conn, "back") || ~p"/")
        end
    end
  end

  # Where the person came from, to go back to: said by the page once saved,
  # else the page that linked here. Only ever a path on this server.
  defp from(conn) do
    local(conn.params["from"]) ||
      with [referer] <- get_req_header(conn, "referer"),
           %URI{host: host, path: "/" <> _ = path} <- URI.parse(referer),
           true <- host == conn.host and path != "/hello" do
        path
      else
        _ -> nil
      end
  end

  defp local("/" <> _ = path) do
    if String.starts_with?(path, "//") or String.contains?(path, ["\\", "\n", "\r"]),
      do: nil,
      else: path
  end

  defp local(_), do: nil
end
