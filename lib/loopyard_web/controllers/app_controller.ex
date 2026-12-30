defmodule LoopyardWeb.AppController do
  @moduledoc """
  The way to "Open in the app" (`LoopyardWeb.AppLive`) from wherever the
  person is: the page they pressed it on is taken from the browser, so the
  app opens there and the link does not have to be built on every page.
  """
  use LoopyardWeb, :controller

  def here(conn, _params) do
    at =
      with [referer] <- get_req_header(conn, "referer"),
           %URI{host: host, path: "/" <> _ = path, query: query} <- URI.parse(referer),
           true <- host == conn.host do
        if query, do: path <> "?" <> query, else: path
      else
        _ -> nil
      end

    redirect(conn, to: if(at, do: ~p"/app?#{[at: at]}", else: ~p"/app"))
  end

  @doc """
  The app, signed in, at the page "Open in the app" sent it to: the open
  page that launched it is told (by its mark, which lets nobody in), and
  the app goes on to where the person was. An app that is not signed in
  never gets here: the front door sends it to ask, and it comes back once
  allowed.
  """
  def arrived(conn, %{"mark" => mark} = params) do
    if mark =~ ~r/\A[\w-]{8,32}\z/,
      do:
        Loopyard.broadcast(
          LoopyardWeb.AppLive.topic(mark),
          {:app, :arrived, conn.assigns.device.name}
        )

    redirect(conn, to: LoopyardWeb.Local.path(params["to"]) || ~p"/")
  end

  @doc "An agent's settings are the column beside it, at its Machine view."
  def agent_settings(conn, %{"id" => id}),
    do: redirect(conn, to: ~p"/agents/#{id}/details?view=machine")
end
