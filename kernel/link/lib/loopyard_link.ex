defmodule LoopyardLink do
  @moduledoc """
  Loopyard's link layer: how a machine reaches the server its software
  comes from. Generic `Keel.Link` does the work; this module is Loopyard's
  choices for it:

    * **Who.** The machine's key (`LoopyardLink.MachineKey`), shown in the
      TLS handshake, and the server's pin (`Loopyard.Pin`), held inside the
      handshake so a wrong server never sees the machine's certificate. The
      server looks the key up among its machines.
    * **What it is told.** The same command line as the runner, as typed
      once and kept by the login service. The link reads only where the
      server is and its key.
    * **The ways.** The kernel link, one port above the machine link
      (`beside/1`), at every address the runner has kept of the server
      (`links` in its folder, the one that last worked first; read again
      before each dial) and then the one on the command line; and, only
      while none of those answers, the relay by ALPN name
      `loopyard.kernel`. Each address has its share of the time
      (`within/1`), as the runner gives it (`LoopyardRunner.LinkAt`). The
      runner the server starts on its own machine (`--socket`) dials
      nothing: it runs what is shipped in the program, the server's own.
    * **Not known.** A key the server turns away in its key check is said
      once in the runner's words (`not_known/2`), and asked again every
      five minutes, the stack running meanwhile; a server that does not
      answer is dialed again within seconds, as always.

  ## What it reads

      machine.pem   this machine's key (`LoopyardLink.MachineKey`)
      server-key    the server's pin, as the runner keeps it
      relay         the server's address at the relay, kept current
      links         the server's machine link addresses, kept by the runner
  """

  @protocol "loopyard.kernel"
  # At most this many addresses of the server are ways.
  @most 8
  # All of them together before the relay, and the least each is given.
  @direct_ms 15_000
  @least_ms 5_000

  @flags [
    url: :string,
    key: :string,
    link: :string,
    relay: :string,
    home: :string,
    socket: :string,
    name: :string,
    join: :string
  ]

  @doc "The Tether protocol, and the relay's ALPN name, of the kernel link."
  def protocol, do: @protocol

  @doc "The boot layer entered this layer: the link starts. `:ok`."
  def enter(%{args: args, home: home}) do
    case Supervisor.start_child(LoopyardLink.Supervisor, {Keel.Link, options(args, home)}) do
      {:ok, _} -> :ok
      _ -> {:error, "the link did not start"}
    end
  end

  @doc """
  What the link reads of `args` and of the folder `home`: `%{home:, pin:,
  link:, relay:, local:, joining:, server:}`. Addresses are `{host,
  port}`; `local` is whether it is the runner the server starts on its own
  machine (`--socket`). What it cannot read, it leaves out.
  """
  def settings(args, home) do
    {opts, _, _} = OptionParser.parse(args, switches: @flags)

    %{
      home: home,
      pin: pin(opts[:key]) || pin(read(home, "server-key")),
      link: address(opts[:link]),
      relay: address(opts[:relay]) || address(read(home, "relay")),
      local: opts[:socket] != nil,
      joining: opts[:join] != nil,
      server: server(opts[:url])
    }
  end

  defp pin(nil), do: nil

  defp pin(text) do
    case Loopyard.Pin.parse(text) do
      {:ok, pin} -> pin
      _ -> nil
    end
  end

  defp server(url) do
    case url && URI.parse(url) do
      %URI{host: host} when is_binary(host) and host != "" -> host
      _ -> "the server"
    end
  end

  defp read(home, name) do
    path = Path.join(home, name)

    with {:ok, %File.Stat{type: :regular, size: size}} when size < 4_096 <- File.lstat(path),
         {:ok, text} <- File.read(path),
         do: String.trim(text),
         else: (_ -> nil)
  end

  @doc "`\"host:port\"` (or `\"[v6]:port\"`) as `{host, port}`, or nil."
  def address(text) when is_binary(text) do
    with [_, host, port] <- Regex.run(~r/^\[?([^\[\]\s]+?)\]?:(\d{1,5})$/, String.trim(text)),
         {port, ""} when port in 1..65_535 <- Integer.parse(port),
         do: {host, port},
         else: (_ -> nil)
  end

  def address(_), do: nil

  @doc """
  The kernel link of a server whose machine link is at `{host, port}`: one
  port above it (`Loopyard.KernelLink.port/1`).
  """
  def beside({host, port}), do: {host, port + 1}

  @doc "The options `Keel.Link` is started with for `args`."
  def options(args, home) do
    set = settings(args, home)

    [
      protocol: @protocol,
      log: "kernel",
      peer: set.server,
      not_known: &not_known(set, &1),
      ways: fn link -> ways(set, link) end
    ]
  end

  @doc """
  What the link says, once, when the server turns its key away as one it
  does not know (removed while this Mac was away, or a server set up again
  or restored from before), asking again every `ms`: the runner's words.
  """
  def not_known(set, ms) do
    server =
      read(set.home, "server-name") ||
        if set.server == "the server", do: "The Loopyard", else: "The Loopyard at #{set.server}"

    "#{server} does not know this Mac's key, so it is not let in: it was removed there, " <>
      "or that Loopyard was set up again. Asking again every #{minutes(ms)}. To join it " <>
      "again, run the command from its Add a machine page on this Mac."
  end

  defp minutes(ms) when ms < 120_000, do: "minute"
  defp minutes(ms), do: "#{div(ms, 60_000)} minutes"

  @doc """
  The ways to the server, direct first: none for the runner on the
  server's own machine, without a pin to hold the server to, or before
  this machine is one: no key yet, or still asking to join (the runner
  makes the key and asks; the link only ever reads it, so one turned away
  leaves none behind). Asked again before every dial, so it links as soon
  as an owner allows the machine. Started with `--join`, the runner makes
  the key a moment before it asks, and writes that it is asking only once
  the server has answered: the link waits for the server's name, which the
  runner keeps once allowed.

  A way is named by its address, so it keeps its name when the order of
  the kept addresses changes.
  """
  def ways(%{local: true}, _link), do: []
  def ways(%{pin: nil}, _link), do: []

  def ways(set, link) do
    with false <- File.exists?(Path.join(set.home, "asking.json")),
         true <-
           not Map.get(set, :joining, false) or File.exists?(Path.join(set.home, "server-name")),
         {:ok, key} <- LoopyardLink.MachineKey.read(set.home) do
      links = links(set)
      within = within(length(links))

      direct =
        for {host, port} = address <- links do
          name = if host =~ ":", do: "[#{host}]:#{port}", else: "#{host}:#{port}"
          {name, dial(set, key, beside(address), {link, name}, []), within_ms: within}
        end

      relayed =
        if set.relay do
          alpn = [alpn_advertised_protocols: [@protocol]]
          [{"the relay", dial(set, key, set.relay, {link, "the relay"}, alpn), fallback: true}]
        end

      direct ++ List.wrap(relayed)
    else
      _ -> []
    end
  end

  @doc "How long each of `n` direct addresses is given before the next, in milliseconds."
  def within(n), do: max(div(@direct_ms, max(n, 1)), @least_ms)

  # The machine link addresses to dial beside: what the runner keeps of the
  # server's (`links`, one `host:port` a line, the one that last worked
  # first), then the command line's. Each is only where to dial: what
  # answers is held to the server's pin before anything is said.
  @doc false
  def links(set) do
    kept =
      for line <- String.split(read(set.home, "links") || "", "\n", trim: true),
          address = address(line),
          do: address

    Enum.uniq(kept ++ List.wrap(set.link)) |> Enum.take(@most)
  end

  # TLS 1.3, this machine's key shown, the server held to its pin inside
  # the handshake. The key goes into `socket:`: Keel says a failure to
  # dial by its kind alone, never with these options.
  defp dial(set, key, {host, port}, {link, name}, extra) do
    [
      transport: :tls,
      host: host,
      port: port,
      anyone: true,
      socket:
        [certs_keys: LoopyardLink.MachineKey.certs_keys(key)] ++
          Loopyard.Pin.held_to(set.pin, fn -> Keel.Link.not_the_mothership(link, name) end) ++
          extra,
      backoff_ms: {500, 5_000}
    ]
  end
end
