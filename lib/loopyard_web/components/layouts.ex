defmodule LoopyardWeb.Layouts do
  @moduledoc "The one document every page is rendered into."
  use LoopyardWeb, :html

  embed_templates "layouts/*"

  # The columns either side of the page, as wide as this browser last left
  # them (app.js keeps each in a cookie while it is dragged), so a page
  # opens at its widths with nothing moving after. Out of range or unset,
  # the column keeps the width app.css gives it.
  @columns [{"ly-rail-w", "--rail-w", 200..440}, {"ly-side-w", "--side-w", 260..560}]

  @doc "The widths a browser has dragged its columns to, as CSS variables for `<html>`."
  def columns_style(conn) do
    cookies = Plug.Conn.fetch_cookies(conn).req_cookies

    style =
      for {cookie, var, range} <- @columns,
          {px, ""} <- [Integer.parse(cookies[cookie] || "")],
          px in range,
          do: "#{var}: #{px}px;"

    if style != [], do: Enum.join(style, " ")
  end

  @doc "`columns_style/1` as `<html>`'s attributes: none at all when no width was dragged."
  def columns(conn) do
    case columns_style(conn) do
      nil -> []
      style -> [style: style]
    end
  end
end
