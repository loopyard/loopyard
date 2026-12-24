defmodule LoopyardRunner.CLI do
  @moduledoc """
  `loopyard runner start`: what a runner is told on its command line.

      loopyard runner start --url https://mothership:4040 --key sha256//… --link mothership:4042 --relay studio.loopyard.link:443 --path ~/Projects --name studio

  A runner on another machine is known by its own key
  (`LoopyardRunner.MachineKey`), made the first time it asks to join
  (`--join`, the one-time code in the line the Add a machine page gives);
  it keeps no token. It is let in only once an owner allows it on the
  server (`LoopyardRunner.Join`): until then it waits, and a runner
  started again while it waits goes on waiting. It reaches the server one of two ways, and prefers the first:

    * `--link`, the server's machine link (Tether over TLS,
      `Loopyard.RunnerLink`), where the server listens on its network;
    * `--relay`, the server's address at the relay, when it has remote
      access on. The machine link is carried there sealed, so it is the same
      link with the same keys; it is what remote access is paid for. The
      address is kept (`LoopyardRunner.RelayAt`) and the server keeps it
      current, so later starts need not say it.

  `--path` is required, once or more: the folders agents may be started in
  (`--path /` for the whole machine). It limits where an agent starts, not
  what Claude Code does once started; it is not a sandbox
  (`LoopyardRunner.Roots`).

  The server is known by its key (`--key`, the pin in the command), not
  by its address: any address that reaches it works, a LAN address,
  Tailscale, a VPN or the relay alike. The first start keeps the key, and
  every connection after checks it before anything is said.

  The runner on the server's own machine is started by the server itself
  with `--socket` and `--token-file`: a socket file, and that machine's join
  token, proven without being sent. A token is never an argument (arguments
  show in the process list).
  """

  require Logger

  @flags [
    url: :string,
    key: :string,
    link: :string,
    relay: :string,
    join: :string,
    path: :keep,
    name: :string,
    home: :string,
    token_file: :string,
    socket: :string,
    # `--no-shell`, `--no-screen`, `--no-awake` (OptionParser reads
    # `--no-x` as x: false).
    shell: :boolean,
    screen: :boolean,
    awake: :boolean
  ]

  @usage """
  Usage: loopyard runner start --url URL --key KEY [--link HOST:PORT] [--relay HOST:PORT] --path DIR [--path DIR ...] [--join CODE] [--name NAME] [--home DIR]
         loopyard runner install (the same flags): keep it running on this Mac, from now and at every login

    --url URL          where the Loopyard server is, as this machine reaches it
    --key KEY          the server's key, as the command gives it
                       (sha256//…). Needed the first time; kept after that.
    --link HOST:PORT   where the server's machine link listens on its network.
                       The command gives it.
    --relay HOST:PORT  the server's address at the relay, tried when the
                       machine link cannot be reached. The command gives it
                       when the server has remote access on; it is kept, and
                       the server keeps it current.
    --path DIR         a folder agents may be started in, and every folder inside
                       it. Give it once for each such folder; --path / allows the
                       whole machine. Claude Code started there can still reach
                       other folders, asking first as it always does.
    --join CODE        the one-time code from the command on the server's
                       Add a machine page: the runner asks to join with it,
                       showing the server this machine's own key, and waits
                       for an owner there to allow it. Needed the first
                       time only.
    --name NAME        what the server calls this machine (default: its host name)
    --home DIR         where the runner keeps its files (default: ~/.loopyard-runner)
    --socket FILE      a server on this machine: reach it through this socket
                       file, proving --token-file's token. Loopyard passes both
                       to the runner it starts itself.
    --token-file FILE  the token for --socket
    --no-shell         never give anyone a shell on this machine through the
                       server (its Terminal). Kept with the other flags; only
                       starting the runner again without it changes that.
    --no-screen        the same for sharing this machine's screen
    --no-awake         let this machine sleep as its system says, rather than
                       keeping it awake while the runner runs (the default)
  """

  def usage, do: @usage

  @doc "Read the flags. Nothing is started and nothing is asked."
  def parse(args) do
    case OptionParser.parse(args, strict: @flags) do
      {_opts, _, [{flag, _} | _]} -> {:error, "Unknown or incomplete flag: #{flag}"}
      {_opts, [word | _], _} -> {:error, "Did not expect \"#{word}\"."}
      {opts, [], []} -> check(opts)
    end
  end

  defp check(opts) do
    case opts[:url] && URI.parse(opts[:url]) do
      nil ->
        {:error, "Say where the server is: --url https://ADDRESS:4040"}

      %URI{scheme: "https", host: host} when host not in [nil, ""] ->
        key(opts)

      %URI{scheme: "http", host: host} when host not in [nil, ""] ->
        if loopback?(host),
          do: key(opts),
          else:
            {:error,
             "A server on another machine is reached over https, so that what passes " <>
               "between them is encrypted: --url https://#{host}#{port_of(opts[:url])}"}

      _ ->
        {:error, "--url must look like https://ADDRESS:4040"}
    end
  end

  defp key(opts) do
    case opts[:key] do
      nil ->
        link(opts)

      text ->
        case Loopyard.Pin.parse(text) do
          {:ok, pin} ->
            link(Keyword.put(opts, :key, pin))

          :error ->
            {:error, "--key takes the server's key as the Machines page shows it: sha256//…"}
        end
    end
  end

  # Where the machine link and the relay are, as `{host, port}` in place of
  # the text.
  defp link(opts) do
    with {:ok, opts} <- way(opts, :link, "--link takes the address of the server's machine link"),
         {:ok, opts} <- way(opts, :relay, "--relay takes the server's address at the relay") do
      if opts[:join] && !opts[:link] && !opts[:relay],
        do:
          {:error,
           "--join needs --link or --relay, where the server is reached: " <>
             "take the whole command from the server's Add a machine page."},
        else: paths(opts)
    end
  end

  defp way(opts, flag, otherwise) do
    case opts[flag] do
      nil ->
        {:ok, opts}

      text ->
        case address(text) do
          {:ok, address} -> {:ok, Keyword.put(opts, flag, address)}
          :error -> {:error, otherwise <> ": --#{flag} HOST:PORT"}
        end
    end
  end

  @doc "`HOST:PORT` (an IPv6 host in brackets) as `{:ok, {host, port}}`, or `:error`."
  def address(text) when is_binary(text) do
    with [_, host, port] <- Regex.run(~r/\A\[?([^\[\]\s]+?)\]?:(\d{1,5})\z/, text),
         {port, ""} when port in 1..65_535 <- Integer.parse(port) do
      {:ok, {host, port}}
    else
      _ -> :error
    end
  end

  defp port_of(url) do
    case URI.parse(url) do
      %URI{port: port} when port not in [nil, 80] -> ":#{port}"
      _ -> ""
    end
  end

  @doc "Whether `host` is this machine's own loopback, where nothing crosses a network."
  def loopback?(host), do: host in ["localhost", "127.0.0.1", "::1", "[::1]"]

  # The folders, made real, in place of what was typed: `opts[:path]` is then
  # the list of them.
  defp paths(opts) do
    case Keyword.get_values(opts, :path) do
      [] ->
        {:error,
         "Say which folders agents may work in on this machine: --path ~/Projects, " <>
           "or --path / for the whole machine. Give --path again for each other folder."}

      given ->
        with {:ok, roots} <- LoopyardRunner.Roots.parse(given),
             do: {:ok, opts |> Keyword.delete(:path) |> Keyword.put(:path, roots)}
    end
  end

  @doc """
  Become a runner for the mothership named in `args`. Returns `:ok` once the
  link is being kept, `{:error, text}` with something to tell the person,
  or `{:gone, text}` when an owner turned this machine away or its request
  ran out: there is nothing to run as, now or later.

  With `--join` it asks to join and waits, saying what it is waiting for
  and what to do, until an owner allows it. Started again while a request
  waits (as launchd does), it goes on waiting for it.

  `exe`, given, is the program, so turning start at login on from the
  machine's page can write the agent `runner install` would
  (`LoopyardRunner.Login`).

  `removed`, given, is called with the server's name if an owner removes
  this machine while it runs (`LoopyardRunner.Link`): the program's to
  stop, with `removed/1`'s words.

  Its log is in its own words: a dial the server refuses for good is said
  once by the link, so Tether's line for it is kept out (`quiet_dials/0`).
  """
  def start(args, how \\ []) do
    with {:ok, opts, pin, credential} <- prepare(args, say: &IO.puts/1) do
      Application.put_env(:loopyard_runner, :roots, opts[:path])
      Application.put_env(:loopyard_runner, :refused, refused(opts))
      quiet_dials()

      LoopyardRunner.attach(
        [
          url: opts[:url],
          pin: pin,
          socket: opts[:socket],
          link: opts[:link],
          links: LoopyardRunner.LinkAt.kept(),
          relay: opts[:relay] || LoopyardRunner.RelayAt.kept(),
          machine: name(opts),
          server: LoopyardRunner.Join.server(),
          gone: how[:removed],
          login: login(opts, pin, how[:exe])
        ] ++ credential
      )
    end
  end

  # What turning start at login on writes when there is no agent yet: this
  # start, as `runner install` would keep it. None for the runner on the
  # server's own machine, which the server starts, or from a checkout.
  defp login(opts, pin, exe) do
    if is_binary(exe) and !opts[:socket],
      do:
        LoopyardRunner.Login.spec(
          exe,
          install_flags(opts, pin),
          Path.join(LoopyardRunner.state_dir(), "runner.log")
        )
  end

  @doc """
  The flags `runner install` keeps in the launchd agent: what this start
  was told, its home written in, and not the one-time code (spent once it
  joined).
  """
  def install_flags(opts, pin) do
    ["--url", opts[:url], "--name", name(opts), "--home", LoopyardRunner.state_dir()] ++
      if(pin, do: ["--key", pin], else: []) ++
      link_flag(opts[:link]) ++
      Enum.flat_map(opts[:path], &["--path", &1]) ++
      Enum.map(refused(opts), &("--no-" <> &1))
  end

  @doc """
  The services this start refuses (`--no-shell`, `--no-screen`,
  `--no-awake`), by name
  (`LoopyardRunner.Abilities`): the machine's own say, which nothing the
  server sends changes.
  """
  def refused(opts) do
    # Only a service with a flag of its own: "screen-viewer" has none.
    flags = Map.new(Keyword.keys(opts), &{Atom.to_string(&1), &1})

    for name <- LoopyardRunner.Abilities.names(),
        flag = flags[name],
        opts[flag] == false,
        do: name
  end

  defp link_flag({host, port}),
    do: [
      "--link",
      if(String.contains?(host, ":"), do: "[#{host}]:#{port}", else: "#{host}:#{port}")
    ]

  defp link_flag(nil), do: []

  @doc """
  Keep Tether's own line for a dial that failed out of the log: the link
  says each such refusal once in plain words (`LoopyardRunner.Link`), and
  Tether's would say it again in its own, for every fresh dial. Anything
  else Tether says stays. For the runner program only.
  """
  def quiet_dials do
    :logger.add_primary_filter(:loopyard_runner_dials, {&__MODULE__.dial_line/2, nil})
    :ok
  end

  @doc false
  def dial_line(%{meta: %{mfa: {Tether.Peer, _, _}}, msg: {:string, text}}, _extra) do
    if text |> IO.chardata_to_string() |> String.contains?(": could not connect: "),
      do: :stop,
      else: :ignore
  end

  def dial_line(_event, _extra), do: :ignore

  @doc "What this machine is called: `--name`, or its host name."
  def name(opts) do
    {:ok, host} = :inet.gethostname()
    opts[:name] || to_string(host)
  end

  @doc """
  Read the flags and get this machine ready to be a runner without becoming
  one: its folder, the server's key and relay address kept, and what it
  proves itself with in hand. `runner install` stops here and hands the rest
  to launchd.

  Through a socket file (`--socket`) that is the server's machine's join
  token (`--token-file`). Anywhere else it is this machine's own key
  (`LoopyardRunner.MachineKey`), made as it asks to join (`--join`). The
  credential comes back as the options `LoopyardRunner.Link` takes:
  `[token: token]` or `[key: identity]`.

  `opts`: `say`, where what a person should read goes (the terminal);
  `wait: false` to ask and return without waiting for the answer (`runner
  install`, which leaves the waiting to the runner launchd starts and then
  follows it with `follow/2`).
  """
  def prepare(args, opts \\ []) do
    with {:ok, flags} <- parse(args),
         :ok <- home(flags[:home]),
         {:ok, pin} <- pin(flags[:key]),
         :ok <- keep_relay(flags),
         {:ok, credential} <- credential(flags, pin, opts) do
      {:ok, flags, pin, credential}
    end
  end

  # A relay address given with a code is this join's; otherwise it seeds
  # the kept one, which after that is the server's to keep current.
  # A join forgets the machine link's addresses another server said: the
  # one it joins says its own as it attaches.
  defp keep_relay(opts) do
    if opts[:join] != nil, do: LoopyardRunner.LinkAt.keep([])

    with {_host, _port} = relay <- opts[:relay],
         true <- opts[:join] != nil or LoopyardRunner.RelayAt.kept() == nil,
         do: LoopyardRunner.RelayAt.keep(LoopyardRunner.RelayAt.text(relay)),
         else: (_ -> :ok)
  end

  defp credential(opts, pin, how) do
    elsewhere? = opts[:link] || opts[:relay] || LoopyardRunner.RelayAt.kept()
    say = Keyword.get(how, :say, fn _ -> :ok end)

    cond do
      opts[:socket] ->
        token(opts[:token_file])

      !elsewhere? ->
        {:error,
         "Say how to reach the server: take the whole command from its Add a machine page " <>
           "(it gives --link, and --relay when the server has remote access on)."}

      is_nil(pin) ->
        {:error,
         "The server is held to its key: give --key sha256//… " <>
           "as the command from the server's Add a machine page does."}

      opts[:join] ->
        key = LoopyardRunner.MachineKey.ensure()
        facts = LoopyardRunner.OS.hardware()

        case LoopyardRunner.Join.ask(
               opts[:url],
               pin,
               opts[:join],
               name(opts),
               key.certificate,
               facts
             ) do
          {:allowed, called, server} ->
            LoopyardRunner.Join.forget()
            LoopyardRunner.Join.keep_server(server)
            say.(already(called, server, key))
            {:ok, [key: key]}

          {:asking, server, expires_at} ->
            asking = %{
              "url" => opts[:url],
              "code" => opts[:join],
              "server" => server,
              "expires_at" => expires_at,
              "name" => name(opts)
            }

            LoopyardRunner.Join.keep(asking)
            say.(asking_words(server, name(opts), key))

            if Keyword.get(how, :wait, true),
              do: waited(asking, pin, key, say, &waiting_here/0),
              else: {:ok, [key: key]}

          {:error, text} ->
            {:error, text}
        end

      true ->
        case LoopyardRunner.MachineKey.read() do
          {:ok, key} ->
            case LoopyardRunner.Join.kept() do
              nil ->
                {:ok, [key: key]}

              # Started again while its request waits (launchd, after a
              # restart): it goes on waiting, into its log.
              asking ->
                Logger.info(
                  "runner: waiting for an owner of #{asking["server"]} to allow this machine " <>
                    "(its key ends …#{Loopyard.Pin.tail(LoopyardRunner.MachineKey.pin(key))})"
                )

                waited(asking, pin, key, &Logger.info("runner: " <> &1), fn -> "" end)
            end

          # Nothing to run as: never joined, or removed and its key
          # forgotten. Gone rather than failed, so one kept going at login
          # takes itself off instead of being started again and again.
          :error ->
            {:gone,
             "This Mac is not a machine of any Loopyard: it has no key " <>
               "(#{LoopyardRunner.MachineKey.file()}). To add it to one, run the command " <>
               "from that Loopyard's Add a machine page."}
        end
    end
  end

  # Waiting for the answer, then what it means here.
  defp waited(asking, pin, key, say, after_allowed) do
    case LoopyardRunner.Join.wait(asking, pin, LoopyardRunner.MachineKey.pin(key), say) do
      {:allowed, called, server} ->
        LoopyardRunner.Join.forget()
        LoopyardRunner.Join.keep_server(server)
        say.(allowed_words(called, server) <> after_allowed.())
        {:ok, [key: key]}

      {:refused, server} ->
        gave_up(refused_words(server))

      {:expired, server} ->
        gave_up(expired_words(server))
    end
  end

  # Nothing to run as: the request and the key it asked with are
  # forgotten, and the words say what else is left.
  defp gave_up(words) do
    LoopyardRunner.Join.give_up()
    {:gone, words}
  end

  @doc """
  For `runner install`, after it handed the runner to launchd: follow the
  request that runner waits on, saying what happens, and return
  `{:allowed, text}` or `{:gone, text}`. The runner under launchd hears the
  same answer and acts on it itself.
  """
  def follow(pin, say \\ &IO.puts/1) do
    with asking when is_map(asking) <- LoopyardRunner.Join.kept(),
         {:ok, key} <- LoopyardRunner.MachineKey.read() do
      case LoopyardRunner.Join.wait(asking, pin, LoopyardRunner.MachineKey.pin(key), say) do
        {:allowed, called, server} ->
          LoopyardRunner.Join.forget()
          LoopyardRunner.Join.keep_server(server)
          {:allowed, allowed_words(called, server)}

        {:refused, server} ->
          gave_up(refused_words(server))

        {:expired, server} ->
          gave_up(expired_words(server))
      end
    else
      # Answered already: the runner launchd started heard it first.
      _ ->
        if LoopyardRunner.MachineKey.exists?(),
          do: {:allowed, "Allowed."},
          else: {:gone, "This Mac was not let in." <> remove_words()}
    end
  end

  @doc """
  What a machine asking to join says: what it is waiting for, the end of
  its key to compare, and what to do. Words for a person who has never
  seen this before.
  """
  def asking_words(server, name, key) do
    """
    Asking to join #{server} as "#{name}".
    Allow it on #{server}, on a device where you are signed in: it shows there now.

        This Mac's key ends  #{Loopyard.Pin.tail(LoopyardRunner.MachineKey.pin(key))}

    This waits up to an hour, and carries on by itself once allowed.
    """
  end

  @doc "What a machine says once it is allowed in."
  def allowed_words(called, server) do
    """

    Allowed. #{called} is now a machine of #{server}.
    Next: press Start an agent on #{called}, where you allowed it.\
    """
  end

  defp waiting_here do
    "
It runs in this terminal until you stop it with Control-C.
Start at login is off: turn it on from this Mac's page to keep it going.
"
  end

  defp already(called, server, key) do
    "This Mac is already #{called} on #{server}, by its key (it ends …" <>
      Loopyard.Pin.tail(LoopyardRunner.MachineKey.pin(key)) <> "). Nothing to allow."
  end

  @doc """
  An owner removed this machine: its request and key are forgotten (no
  server holds a place for it), and the words say so, with what else is
  left to remove.
  """
  def removed(server) do
    LoopyardRunner.Join.give_up()

    "#{server} removed this Mac. Nothing of Loopyard runs here now, and it does not ask " <>
      "again." <> remove_words()
  end

  @doc "What a machine an owner turned away says."
  def refused_words(server) do
    "\nNot allowed. Nothing was added to #{server}, nothing of Loopyard runs here now, " <>
      "and it will not ask again." <> remove_words()
  end

  @doc "What a machine says when nobody answered within the hour."
  def expired_words(server) do
    "\nNobody allowed this Mac within the hour, so its request ran out. Nothing of " <>
      "Loopyard runs here now. To ask again, open #{server}'s Add a machine page for a new " <>
      "command and run it here." <> remove_words()
  end

  defp remove_words do
    case LoopyardRunner.Join.leftovers() do
      nil -> ""
      command -> "\nTo remove what was installed:\n    " <> command
    end
  end

  @doc """
  What a runner that would not start says for `text`, its refusal: with
  the usage only when the flags themselves were wrong. A refusal past them
  (a key that did not match, a code that did not work) is its one line.
  """
  def failed(args, text) do
    case parse(args) do
      {:error, _} -> text <> "\n\n" <> usage()
      {:ok, _} -> text
    end
  end

  @doc """
  The key to hold the server to: the one given, or the one kept from the
  first start. A key given that differs from the kept one is refused rather
  than taken: a server's key changing is either the owner starting over (then
  remove the kept file) or someone else answering at that address.
  `nil` for loopback, and for an https server whose certificate a public
  authority signed (one behind a proxy), checked the ordinary way.
  """
  def pin(given) do
    kept_file = Path.join(LoopyardRunner.state_dir(), "server-key")

    kept =
      case File.read(kept_file) do
        {:ok, text} -> with {:ok, pin} <- Loopyard.Pin.parse(text), do: pin, else: (_ -> nil)
        _ -> nil
      end

    cond do
      given && kept && given != kept ->
        {:error,
         "This runner joined a server whose key was #{kept}, and was now given #{given}. " <>
           "If the server was set up again, remove #{kept_file} and start this again; " <>
           "otherwise something else is answering at that address."}

      given ->
        File.mkdir_p!(Path.dirname(kept_file))
        File.chmod(Path.dirname(kept_file), 0o700)
        File.write!(kept_file, given)
        {:ok, given}

      kept ->
        {:ok, kept}

      true ->
        {:ok, nil}
    end
  end

  defp home(nil), do: :ok
  defp home(dir), do: Application.put_env(:loopyard_runner, :state_dir, Path.expand(dir))

  defp token(file) when is_binary(file) do
    case File.read(file) do
      {:ok, text} ->
        case String.trim(text) do
          "" -> {:error, "#{file} is empty."}
          token -> {:ok, [token: token]}
        end

      {:error, reason} ->
        {:error, "Cannot read #{file}: #{:file.format_error(reason)}"}
    end
  end

  defp token(nil), do: {:error, "--socket needs --token-file, the token it proves."}
end
