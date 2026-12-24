defmodule LoopyardKernel do
  @moduledoc """
  Loopyard's kernel: what a machine keeps of Loopyard and never takes from
  the server. Generic Keel (`keel/`) does the work: one link to the server
  that says which bundle to run, the bundles on disk, loading one into
  this VM and going back from a bad one. This module is Loopyard's choices
  for it:

    * **Who.** The machine's key (`LoopyardKernel.MachineKey`), shown in
      the TLS handshake, and the server's pin (`Loopyard.Pin`), held inside
      the handshake so a wrong server never sees the machine's
      certificate. The server looks the key up among its machines.
    * **Where.** The runner's own folder (`~/.loopyard-runner`, or
      `--home`), so a machine that joined before the kernel keeps its key,
      its pin and its relay; Keel's store is `kernel/` in it.
    * **What it is told.** The same command line as the runner:
      `loopyard runner start --url … --key … --link … --relay … --path …`,
      as typed once and kept by the login service. The kernel reads only
      where the server is and its key, and hands the whole line to the
      runner it runs (`LoopyardRunner.UnderKernel`).
    * **The ways.** The kernel link, one port above the machine link
      (`beside/1`), at every address the runner has kept of the server
      (`links` in its folder, the one that last worked first; read again
      before each dial) and then the one on the command line; and the
      relay by ALPN name `loopyard.kernel`. So a server that moved to
      another address is found by the kernel as by the runner. The
      runner the server starts on its own machine (`--socket`) dials
      nothing: it runs the bundle shipped in the program, which is the
      server's own.
    * **Not known.** A key the server turns away in its key check (the
      machine removed while this Mac was away, a home restored from
      before) is said once in the runner's words (`not_known/2`), and
      asked again every five minutes, the bundle running meanwhile
      (`Keel.Node`'s `unknown_ms:`); a server that does not answer is
      dialed again within seconds, as always.
    * **The first bundle.** The packed program carries its own build's
      runner as a bundle (`seed/0`), so a fresh machine runs at once, with
      the kernel link blocked or not.

  ## Its folder

      machine.pem   this machine's key (`LoopyardKernel.MachineKey`)
      server-key    the server's pin, as the runner keeps it
      relay         the server's address at the relay, kept current
      links         the server's machine link addresses, kept by the runner
      kernel/       Keel's store: bundles, downloads, state.json
  """

  @protocol "loopyard.kernel"
  # So a command the kernel's VM starts (`runner acp`) runs its bundle.
  @running_env "LOOPYARD_KERNEL_RUNS"
  @exact [:keel, :loopyard_kernel, :tether]

  # The direct ways' names, in the order dialed: at most this many.
  @direct [:direct, :direct_2, :direct_3, :direct_4, :direct_5, :direct_6, :direct_7, :direct_8]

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

  @doc "The environment variable naming the bundle a kernel runs."
  def running_env, do: @running_env

  @doc "What this kernel carries (`Keel.carried/2`), worked out once."
  def carried do
    case :persistent_term.get({__MODULE__, :carried}, nil) do
      nil ->
        carried = Keel.carried(:loopyard_kernel, @exact)
        :persistent_term.put({__MODULE__, :carried}, carried)
        carried

      carried ->
        carried
    end
  end

  @doc "The apps a kernel's build names by their modules."
  def exact, do: @exact

  @doc "What this kernel says it is (`Keel.about/1`)."
  def about, do: Keel.about(carried())

  @doc "The folder a kernel started with `args` works out of."
  def home(args \\ []) do
    {opts, _, _} = OptionParser.parse(args, switches: @flags)

    cond do
      opts[:home] -> Path.expand(opts[:home])
      dir = Application.get_env(:loopyard_kernel, :home) -> dir
      true -> Path.join(System.user_home() || System.tmp_dir!(), ".loopyard-runner")
    end
  end

  @doc "Keel's store in `home`."
  def store(home), do: Path.join(home, "kernel")

  @doc """
  The bundle shipped in this program (`priv/runner.bundle`, cut by `mix
  package` from the same release), or nil from a checkout.
  """
  def seed do
    with dir when is_list(dir) <- :code.priv_dir(:loopyard_kernel),
         file = Path.join(List.to_string(dir), "runner.bundle"),
         true <- File.regular?(file) do
      file
    else
      _ -> nil
    end
  end

  @doc """
  What a kernel started with `args` reads of them and of its folder:
  `%{home:, pin:, link:, relay:, local:, server:}`. Addresses are `{host,
  port}`; `local` is whether it is the runner the server starts on its
  own machine (`--socket`). Nothing is checked here that the runner does
  not check again: what it cannot read, it leaves out.
  """
  def settings(args) do
    {opts, _, _} = OptionParser.parse(args, switches: @flags)
    home = home(args)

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

  @doc "The options `Keel.Node` is started with for `args`."
  def node_options(args) do
    set = settings(args)

    [
      store: store(set.home),
      protocol: @protocol,
      carried: carried(),
      seed: seed(),
      # The server's own runner dials nothing for code: the bundle in the
      # program is the server's, newer than any it ran before, so it runs
      # first (a runner that only outlived an update would run the old one).
      seed_first: set.local,
      running_env: @running_env,
      log: "kernel",
      peer: set.server,
      # The server no longer knows this machine's key: said as the runner
      # says it (`LoopyardRunner.Link`), and asked again as seldom.
      not_known: &not_known(set, &1),
      ways: fn node -> ways(set, node) end,
      # The runner reads its key, its pin and the rest itself, as when it
      # is started by hand: the entry is given the command line and
      # nothing it must keep.
      context: fn _hash -> %{args: args, home: set.home} end
    ]
  end

  @doc """
  What the kernel says, once, when the server turns its key away as one it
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
  makes the key and asks; the kernel only ever reads the key, so one
  turned away leaves none behind). Asked again before every dial, so the
  kernel links as soon as an owner allows the machine. Started with
  `--join`, the runner makes the key a moment before it asks, and writes
  that it is asking only once the server has answered: the kernel waits
  for the server's name, which the runner keeps once allowed.
  """
  def ways(%{local: true}, _node), do: []
  def ways(%{pin: nil}, _node), do: []

  def ways(set, node) do
    with false <- File.exists?(Path.join(set.home, "asking.json")),
         true <-
           not Map.get(set, :joining, false) or File.exists?(Path.join(set.home, "server-name")),
         {:ok, key} <- LoopyardKernel.MachineKey.read(set.home) do
      direct =
        for {address, name} <- Enum.zip(links(set), @direct),
            do: {name, dial(set, key, beside(address), node, [])}

      relayed =
        if set.relay,
          do: [relayed: dial(set, key, set.relay, node, alpn_advertised_protocols: [@protocol])],
          else: []

      direct ++ relayed
    else
      _ -> []
    end
  end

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

    Enum.uniq(kept ++ List.wrap(set.link)) |> Enum.take(length(@direct))
  end

  # TLS 1.3, this machine's key shown, the server held to its pin inside
  # the handshake. The key goes into `socket:`: Keel says a failure to
  # dial by its kind alone, never with these options.
  defp dial(set, key, {host, port}, node, extra) do
    [
      transport: :tls,
      host: host,
      port: port,
      anyone: true,
      socket:
        [certs_keys: LoopyardKernel.MachineKey.certs_keys(key)] ++
          Loopyard.Pin.held_to(set.pin, fn -> Keel.Node.not_the_mothership(node) end) ++ extra,
      backoff_ms: {500, 5_000}
    ]
  end
end
