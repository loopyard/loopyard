defmodule Loopyard.Markdown do
  @moduledoc """
  Markdown to safe HTML, on the server, for what Claude writes.

  Raw HTML inside the Markdown is shown as the text it is, never passed
  through (`escape`), and links to anything but ordinary addresses are emptied
  (`unsafe` off). That is the security boundary for what an agent writes.
  """

  @opts [
    extension: [strikethrough: true, table: true, autolink: true, tasklist: true],
    render: [hardbreaks: true, unsafe: false, escape: true]
  ]

  @doc "Render Markdown. Never raises; on a parser error the text is shown escaped."
  @spec to_html(binary() | nil) :: Phoenix.HTML.safe()
  def to_html(text) when is_binary(text) and text != "" do
    case MDEx.to_html(text, @opts) do
      {:ok, html} ->
        Phoenix.HTML.raw(
          String.replace(html, "<a href=", ~s(<a target="_blank" rel="noopener noreferrer" href=))
        )

      _ ->
        Phoenix.HTML.html_escape(text)
    end
  rescue
    _ -> Phoenix.HTML.html_escape(text)
  end

  def to_html(_), do: Phoenix.HTML.raw("")
end
