defmodule Loopyard.Connect do
  @moduledoc """
  How a phone or another device is pointed at this server: one link that
  says where it is and which key proves it.

      loopyard://connect?url=https%3A%2F%2F10.0.1.77%3A4040&key=sha256%2F%2F…&name=Studio

  It may also name a page of this server to start at (`page`), which the
  app takes only when it is at the same address.

  The Loopyard app opens it (from the Camera, a scanned QR code, or a tap),
  asks the person to confirm, and from then on talks to that address only if
  the server there holds that key (`Loopyard.Pin`). The address may be a LAN
  address, a Tailscale address or a VPN's: the key is what is checked.

  Nothing in the link is secret. It grants nothing on its own: the server's
  own front door still applies. What it does is make sure the app is
  talking to this server and nothing in between.
  """

  alias Loopyard.{CLI, ServerKey}

  @scheme "loopyard"

  @doc """
  The connect link for `origin` (an https address of this server). With
  `path`, the app starts at that page of this server once it has
  connected: the next step for whoever opened the link, such as the page
  that asks for this device to be allowed. An app too old to know of it
  opens the server's front door, which does the same more slowly.
  """
  def link(origin, name \\ nil, path \\ nil) do
    query =
      [url: origin, key: ServerKey.pin(), name: name, page: path && origin <> path]
      |> Enum.reject(fn {_, v} -> v in [nil, ""] end)
      |> URI.encode_query(:rfc3986)

    "#{@scheme}://connect?" <> query
  end

  @guide "https://loopyard.ai/open?to="

  @doc """
  A link to this server (`url`, on an address whose certificate is the
  server's own) by way of a page that says what is about to happen.

  A browser warns about the server's certificate before the server can say
  a word, so the explanation has to come from a page with a certificate
  browsers trust: `loopyard.ai/open`. The link is given to that page as a
  plain parameter, which the site reads on its server to draw one button;
  it takes only addresses that cannot be on the public internet, keeps the
  parameter out of its log, and does not store the answer. It does receive
  the link, which works once and only from a network that reaches this
  server. The link itself still works without the page.
  """
  def guide(url), do: Application.get_env(:loopyard, :guide, @guide) <> URI.encode_www_form(url)

  @doc "Whether `origin` is this machine's own loopback, where a browser needs no guide."
  def loopback?(origin) do
    case URI.parse(origin) do
      %URI{host: host} when host in ["localhost", "127.0.0.1", "::1", "[::1]"] -> true
      _ -> false
    end
  end

  @doc """
  Every address another device could reach this server at, best first, each
  with a word for the kind of network: `[{origin, kind}]`. Empty when the
  server listens on this machine only.
  """
  def addresses do
    # Through the relay first: it is the one that works from any network.
    remote =
      case Loopyard.Remote.origin() do
        nil -> []
        origin -> [{origin, "Anywhere"}]
      end

    remote ++ local_addresses()
  end

  @doc """
  The same for a browser: this machine's own network only. The relay
  carries the app, which checks this server's key; a browser cannot.
  """
  def browser_addresses, do: local_addresses()

  @doc """
  Where another device finds this server, from a page opened at `here`
  (an origin): `%{browser: origin | nil, app: origin | nil}`. Not chosen on
  a page: a choice of addresses is a question nobody can answer.

  A browser: the address the page was opened at if another device reaches
  it too, else the first of this computer's own (Wi-Fi before Tailscale).
  The app: through the relay when remote access is on, since that works on
  every network, and where a browser goes otherwise, if that is https.
  `relayed?` says the page itself came through the relay, which is no
  address for a browser.
  """
  def reach(here, relayed? \\ false) do
    network = Enum.map(browser_addresses(), &elem(&1, 0))

    browser =
      cond do
        here in network -> here
        network != [] -> hd(network)
        not loopback?(here) and not relayed? -> here
        true -> nil
      end

    secure = if browser && String.starts_with?(browser, "https://"), do: browser
    %{browser: browser, app: Loopyard.Remote.origin() || secure}
  end

  @doc """
  Where a link made on a page opened at `here` (an origin) points, for
  someone else's browser, which may be on any network: this server's
  Loopyard Link while browsers are carried there (`Loopyard.Remote.browsers?/0`,
  a certificate any browser trusts), else the address a browser on this
  network uses (`reach/2`), else `here`.
  """
  def share(here) do
    with host when is_binary(host) <- Loopyard.Remote.host(),
         true <- Loopyard.Remote.browsers?() do
      "https://" <> host
    else
      _ ->
        relayed? = Loopyard.Remote.relayed?(URI.parse(here).host || "")
        reach(here, relayed?).browser || here
    end
  end

  defp local_addresses do
    endpoint = Application.get_env(:loopyard, LoopyardWeb.Endpoint, [])
    https = endpoint[:https]

    if https do
      https[:ip]
      |> CLI.addresses(https[:port])
      |> Enum.filter(&String.starts_with?(&1, "https://"))
      |> Enum.map(fn origin -> {origin, kind(URI.parse(origin).host)} end)
      |> Enum.sort_by(fn {_, kind} ->
        Enum.find_index(["Wi-Fi or LAN", "Tailscale", "VPN or other"], &(&1 == kind))
      end)
    else
      []
    end
  end

  @doc "What kind of network an address is on, in words."
  def kind(host) do
    case host |> String.to_charlist() |> :inet.parse_address() do
      {:ok, {100, b, _, _}} when b in 64..127 -> "Tailscale"
      {:ok, {10, _, _, _}} -> "Wi-Fi or LAN"
      {:ok, {172, b, _, _}} when b in 16..31 -> "Wi-Fi or LAN"
      {:ok, {192, 168, _, _}} -> "Wi-Fi or LAN"
      _ -> if String.ends_with?(host, ".ts.net"), do: "Tailscale", else: "VPN or other"
    end
  end

  @doc "The link as an SVG QR code, to put on a page."
  def svg(link) do
    link
    |> EQRCode.encode(:m)
    |> EQRCode.svg(width: 264, background_color: "#ffffff", color: "#111111", viewbox: true)
  end

  @doc """
  The link as a QR code made of text, for a terminal: two rows of the code
  in each line of half blocks, with the quiet border a camera needs.
  """
  def terminal(link) do
    %EQRCode.Matrix{matrix: matrix} = EQRCode.encode(link, :l)
    rows = matrix |> Tuple.to_list() |> Enum.map(&Tuple.to_list/1)
    size = length(rows)
    blank = List.duplicate(0, size)
    border = 2
    rows = List.duplicate(blank, border) ++ rows ++ List.duplicate(blank, border + 1)

    rows
    |> Enum.chunk_every(2, 2, [blank])
    |> Enum.map_join("\n", fn [top, bottom] ->
      pad = String.duplicate(" ", border)

      line =
        Enum.zip_with(top, bottom, fn
          t, b when t in [1, true] and b in [1, true] -> " "
          t, _ when t in [1, true] -> "▄"
          _, b when b in [1, true] -> "▀"
          _, _ -> "█"
        end)
        |> Enum.join()

      # Light modules are drawn, dark ones left as the terminal's own colour,
      # so the code reads on a dark terminal (the common case) as a camera
      # expects: dark squares on light.
      "█" <> pad_block(pad) <> line <> pad_block(pad) <> "█"
    end)
  end

  defp pad_block(pad), do: String.replace(pad, " ", "█")
end
