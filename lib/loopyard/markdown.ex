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

  `there` is how what is named here is reached by whoever reads this
  (`t:there/0`), each part left out when it does not apply:

    * `host` and `ports`: the host the page was reached at and the agent's
      registered ports (`Loopyard.Ports`). A link Claude wrote to
      `localhost:PORT` means the agent's machine, not the reader's, so it
      is pointed at that host: at Loopyard's own port for a registered one
      (whether Claude wrote the agent's port or Loopyard's), at the same
      port otherwise. The words of the link change with it.
    * `at`: the agent's machine, for an owner. `vnc://` and `ssh://`
      addresses become links, in a line or in inline code: one that names a
      machine here (`Loopyard.Machines.named/2`, or `localhost`, which is
      the agent's) to its Screen or its Terminal, carried over that
      machine's own link, so it works from anywhere; any other as it is
      written, for the reader's system to open. Their words stay.

  Only links change; a command in a code block stays as Claude wrote it.
  With no `there` nothing changes.
  """
  @type there :: %{
          optional(:host) => binary() | nil,
          optional(:ports) => [map()],
          optional(:at) => binary() | nil
        }
  @spec to_html(binary() | nil, there() | nil) :: Phoenix.HTML.safe()
  def to_html(text, there \\ nil)

  def to_html(text, there) when is_binary(text) and text != "" do
    case MDEx.to_html(text, @opts) do
      {:ok, html} ->
        html
        |> Loopyard.Code.blocks()
        |> reach(there)
        |> machines(there)
        |> String.replace("<a href=", ~s(<a target="_blank" rel="noopener noreferrer" href=))
        |> Phoenix.HTML.raw()

      _ ->
        Phoenix.HTML.html_escape(text)
    end
  rescue
    _ -> Phoenix.HTML.html_escape(text)
  end

  def to_html(_, _), do: Phoenix.HTML.raw("")

  defp reach(html, %{host: host} = there) when is_binary(host) do
    ports = there[:ports] || []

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

  # `user@` is allowed and says nothing here; an address with a path (a Git
  # remote, `ssh://git@host/repo`) or a password is none of these.
  @address ~r"\b(vnc|ssh)://(?:[A-Za-z0-9_][\w.\-]*@)?([A-Za-z0-9](?:[\w.\-]*[A-Za-z0-9])?)(?::(\d{1,5}))?/?(?![\w@/\-]|[.:]\w)"

  defp machines(html, %{at: at}) when is_binary(at) do
    if html =~ ~r"(vnc|ssh)://", do: walk(html, at, Loopyard.Machines.list()), else: html
  end

  defp machines(html, _there), do: html

  # Tag by tag, so an address is only ever touched where it is words, or
  # is itself what a link opens. (Every `<` and `>` that is not a tag's is
  # escaped by the renderer, inside attributes too.)
  defp walk(html, at, machines) do
    {out, _in} =
      ~r/<[^>]*>/
      |> Regex.split(html, include_captures: true)
      |> Enum.map_reduce(nil, fn
        "<a href=\"" <> rest = tag, nil -> {anchor(tag, rest, at, machines), "</a>"}
        "<pre" <> _ = tag, nil -> {tag, "</pre>"}
        closing, closing -> {closing, nil}
        "<" <> _ = tag, inside -> {tag, inside}
        words, nil -> {Regex.replace(@address, words, &link(&1, &2, &3, &4, at, machines)), nil}
        words, inside -> {words, inside}
      end)

    IO.iodata_to_binary(out)
  end

  defp anchor(tag, rest, at, machines) do
    [href | _] = String.split(rest, "\"", parts: 2)

    case Regex.run(@address, href) do
      [^href, scheme, host | port] ->
        open(place(scheme, host, List.first(port) || "", at, machines), href) || tag

      _ ->
        tag
    end
  end

  defp link(address, scheme, host, port, at, machines) do
    case open(place(scheme, host, port, at, machines), address) do
      nil -> address
      tag -> tag <> address <> "</a>"
    end
  end

  defp open({:machine, path}, _address), do: ~s(<a href="#{path}" data-shell="window">)
  defp open(:elsewhere, address), do: ~s(<a href="#{address}">)
  defp open(nil, _address), do: nil

  # A port that is not the service's own is something else on that machine,
  # which no page here opens.
  defp place(scheme, host, port, at, machines) do
    here? = host in ["localhost", "127.0.0.1", "0.0.0.0"]
    usual? = port in ["", if(scheme == "vnc", do: "5900", else: "22")]
    named = if here?, do: {:ok, at}, else: Loopyard.Machines.named(host, machines)

    case named do
      {:ok, id} when usual? and scheme == "vnc" -> {:machine, "/machines/#{id}/screen?in=viewer"}
      {:ok, id} when usual? -> {:machine, "/machines/#{id}/terminal"}
      _ when here? -> nil
      _ -> :elsewhere
    end
  end

  defp listen(ports, port) do
    cond do
      Enum.any?(ports, &(&1.listen == port)) -> port
      mine = Enum.find(ports, &(&1.port == port)) -> mine.listen
      true -> port
    end
  end
end
