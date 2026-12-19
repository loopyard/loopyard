defmodule LoopyardRunner.CLI do
  @moduledoc """
  `loopyard runner start`: what a runner is told on its command line.

      loopyard runner start --url https://mothership:4040 --key sha256//… --link mothership:4042 --relay studio.loopyard.link:443 --path ~/Projects --name studio

  A runner on another machine is known by its own key
  (`LoopyardRunner.MachineKey`), made the first time it joins (`--join`,
  the one-time code in the line the Add a machine page gives); it keeps no
  token. It reaches the server one of two ways, and prefers the first:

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

  The server is known by its key (`--key`, the pin in the join line), not
  by its address: any address that reaches it works, a LAN address,
  Tailscale, a VPN or the relay alike. The first start keeps the key, and
  every connection after checks it before anything is said.

  The runner on the server's own machine is started by the server itself
  with `--socket` and `--token-file`: a socket file, and that machine's join
  token, proven without being sent. A token is never an argument (arguments
  show in the process list).
  """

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
    socket: :string
  ]

  @usage """
  Usage: loopyard runner start --url URL --key KEY [--link HOST:PORT] [--relay HOST:PORT] --path DIR [--path DIR ...] [--join CODE] [--name NAME] [--home DIR]
         loopyard runner install (the same flags): keep it running on this Mac, from now and at every login

    --url URL          where the Loopyard server is, as this machine reaches it
    --key KEY          the server's key, as the join line gives it
                       (sha256//…). Needed the first time; kept after that.
    --link HOST:PORT   where the server's machine link listens on its network.
                       The join line gives it.
    --relay HOST:PORT  the server's address at the relay, tried when the
                       machine link cannot be reached. The join line gives it
                       when the server has remote access on; it is kept, and
                       the server keeps it current.
    --path DIR         a folder agents may be started in, and every folder inside
                       it. Give it once for each such folder; --path / allows the
                       whole machine. Claude Code started there can still reach
                       other folders, asking first as it always does.
    --join CODE        the one-time code from the join line on the server's
                       Add a machine page: the runner joins with it, showing
                       the server this machine's own key. Needed the first
                       time only.
    --name NAME        what the server calls this machine (default: its host name)
    --home DIR         where the runner keeps its files (default: ~/.loopyard-runner)
    --socket FILE      a server on this machine: reach it through this socket
                       file, proving --token-file's token. Loopyard passes both
                       to the runner it starts itself.
    --token-file FILE  the token for --socket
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
             "take the whole line from the server's Add a machine page."},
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
  link is being kept, or `{:error, text}` with something to tell the person.
  """
  def start(args) do
    with {:ok, opts, pin, credential} <- prepare(args) do
      Application.put_env(:loopyard_runner, :roots, opts[:path])

      LoopyardRunner.attach(
        [
          url: opts[:url],
          pin: pin,
          socket: opts[:socket],
          link: opts[:link],
          relay: opts[:relay] || LoopyardRunner.RelayAt.kept(),
          machine: name(opts)
        ] ++ credential
      )
    end
  end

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
  (`LoopyardRunner.MachineKey`), made and shown to the server when it joins
  (`--join`). The credential comes back as the options `LoopyardRunner.Link`
  takes: `[token: token]` or `[key: identity]`.
  """
  def prepare(args) do
    with {:ok, opts} <- parse(args),
         :ok <- home(opts[:home]),
         {:ok, pin} <- pin(opts[:key]),
         :ok <- keep_relay(opts),
         {:ok, credential} <- credential(opts, pin) do
      {:ok, opts, pin, credential}
    end
  end

  # A relay address given with a code is this join's; otherwise it seeds
  # the kept one, which after that is the server's to keep current.
  defp keep_relay(opts) do
    with {_host, _port} = relay <- opts[:relay],
         true <- opts[:join] != nil or LoopyardRunner.RelayAt.kept() == nil,
         do: LoopyardRunner.RelayAt.keep(LoopyardRunner.RelayAt.text(relay)),
         else: (_ -> :ok)
  end

  defp credential(opts, pin) do
    elsewhere? = opts[:link] || opts[:relay] || LoopyardRunner.RelayAt.kept()

    cond do
      opts[:socket] ->
        token(opts[:token_file])

      !elsewhere? ->
        {:error,
         "Say how to reach the server: take the whole line from its Add a machine page " <>
           "(it gives --link, and --relay when the server has remote access on)."}

      is_nil(pin) ->
        {:error,
         "The server is held to its key: give --key sha256//… " <>
           "as the line from the server's Add a machine page does."}

      opts[:join] ->
        key = LoopyardRunner.MachineKey.ensure()

        with {:ok, called} <-
               LoopyardRunner.Join.join(opts[:url], pin, opts[:join], name(opts), key.certificate) do
          IO.puts(joined(called, key))
          {:ok, [key: key]}
        end

      true ->
        case LoopyardRunner.MachineKey.read() do
          {:ok, key} ->
            {:ok, [key: key]}

          :error ->
            {:error,
             "This machine has not joined that server yet (#{LoopyardRunner.MachineKey.file()} " <>
               "is missing). Run the line from the server's Add a machine page."}
        end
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
  What a machine that joined says, for whoever ran the line to match
  against the server's page for it: the end of its key, as the page shows it.
  """
  def joined(called, key) do
    "Joined as #{called}. This machine's key ends …" <>
      Loopyard.Pin.tail(LoopyardRunner.MachineKey.pin(key)) <>
      ", as the server's page for it shows."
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
