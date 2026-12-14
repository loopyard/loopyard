defmodule Loopyard.Markdown do
  @moduledoc """
  Markdown to safe HTML, on the server, for what Claude writes.

  Raw HTML inside the Markdown is shown as the text it is, never passed
  through (`escape`), and links to anything but ordinary addresses are emptied
  (`unsafe` off). That is the security boundary for what an agent writes.
  A code block that names its language is in colour (`Loopyard.Code`).
  """

  @opts [
    extension: [strikethrough: true, table: true, autolink: true, tasklist: true],
    render: [hardbreaks: true, unsafe: false, escape: true]
  ]

  @local ~S"(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?\])"

  @doc """
  Render Markdown. Never raises; on a parser error the text is shown escaped.

  `there` is where the agent's `localhost` is for whoever reads this:
  `{host, ports}`, the host the page was reached at and the agent's
  registered ports (`Loopyard.Ports`). A link Claude wrote to
  `localhost:PORT` means the agent's machine, not the reader's, so it is
  pointed at that host: at Loopyard's own port for a registered one (whether
  Claude wrote the agent's port or Loopyard's), at the same port otherwise.
  The words of the link change with it. Only links change; a command in a
  code block stays as Claude wrote it. With no `there` nothing changes.
  """
  @spec to_html(binary() | nil, {binary(), [map()]} | nil) :: Phoenix.HTML.safe()
  def to_html(text, there \\ nil)

  def to_html(text, there) when is_binary(text) and text != "" do
    case MDEx.to_html(text, @opts) do
      {:ok, html} ->
        html
        |> Loopyard.Code.blocks()
        |> reach(there)
        |> String.replace("<a href=", ~s(<a target="_blank" rel="noopener noreferrer" href=))
        |> Phoenix.HTML.raw()

      _ ->
        Phoenix.HTML.html_escape(text)
    end
  rescue
    _ -> Phoenix.HTML.html_escape(text)
  end

  def to_html(_, _), do: Phoenix.HTML.raw("")

  defp reach(html, {host, ports}) when is_binary(host) do
    # This machine's own addresses on its networks count as here too: the
    # addresses a forwarded port was given (`port_ready`) are on them, and
    # one read from another network, or over the relay, cannot reach them.
    here =
      Enum.join([@local | Enum.map(Loopyard.CLI.reachable(), &Regex.escape/1)], "|")

    # The address in the link and, when the link's words are the address
    # itself, the same address at the start of the words.
    Regex.replace(
      ~r/(<a href=")(https?:\/\/(?:#{here}):(\d{2,5}))(?=[\/"?#])([^"]*">)(\2(?=[\/<?#]))?/,
      html,
      fn all, open, _was, port, rest, words ->
        case Loopyard.Ports.reach(host, listen(ports, String.to_integer(port))) do
          nil -> all
          now -> open <> now <> rest <> if(words == "", do: "", else: now)
        end
      end
    )
  end

  defp reach(html, _there), do: html

  defp listen(ports, port) do
    cond do
      Enum.any?(ports, &(&1.listen == port)) -> port
      mine = Enum.find(ports, &(&1.port == port)) -> mine.listen
      true -> port
    end
  end
end
