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
end
