defmodule LoopyardWeb.HelloController do
  @moduledoc """
  Changing what you are called. The name belongs to the person
  (`Loopyard.People`), not to a browser: it is asked for once, when the
  person is first let in (`JoinController`), and changing it here changes it
  on every device of theirs.
  """
  use LoopyardWeb, :controller

  def ask(conn, params), do: page(conn, params, nil)

  def name(conn, %{"name" => name} = params) do
    was = conn.assigns.person.name

    case Loopyard.People.rename(conn.assigns.person.id, name) do
      {:ok, _person} ->
        # Pages this person has open show the old name: each loads again.
        LoopyardWeb.Me.renamed(was)
        from = local(params["from"])
        said = if from, do: [saved: 1, from: from], else: [saved: 1]
        redirect(conn, to: ~p"/hello?#{said}")

      {:error, text} ->
        page(conn, params, text)
    end
  end

  defp page(conn, params, error) do
    render(conn, :ask,
      name: params["name"] || conn.assigns.person.name,
      error: error,
      # A person here always has a name already (it is asked for as they
      # are let in): this page only ever changes it.
      changing: true,
      # Said in the address, not kept in the session: the pages loading
      # again at the same moment each write the session back as they read it.
      saved: error == nil and params["saved"] == "1",
      from: from(conn),
      page_title: "Your name"
    )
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
