defmodule LoopyardWeb.Local do
  @moduledoc """
  A path on this server, from something a request said (`to`, `at`, `from`,
  a Referer): the only places a sign-in or a way back may lead.
  """

  @doc "The path itself, or nil when it is not one of this server's."
  def path("/" <> _ = path) do
    # No `//host`, no backslash a browser would read as a slash, and nothing
    # a header cannot carry (a tab or a line end stops a redirect half made).
    if String.starts_with?(path, "//") or path =~ ~r/[\x00-\x1f\x7f\\]/, do: nil, else: path
  end

  def path(_), do: nil
end
