defmodule LoopyardRunner.CLI do
  @moduledoc """
  `loopyard runner start`: what a runner is told on its command line.

      loopyard runner start --url https://mothership:4040 --key sha256//… --link mothership:4042 --path ~/Projects --name studio

  `--link` is where the server's machine link listens (Tether over TLS,
  `Loopyard.RunnerLink`). A runner linked there is known by its own key
  (`LoopyardRunner.MachineKey`), made the first time it joins (`--join`,
  the one-time code in the line the Add a machine page gives); it keeps no
  token. Without `--link` the runner dials the WebSocket at `--url` with a
  join token instead: that is how a runner reaches a server through the
  relay, until relayed machine links are built (phase 2).

  `--path` is required, once or more: the folders agents may be started in
  (`--path /` for the whole machine). It limits where an agent starts, not
  what Claude Code does once started; it is not a sandbox
  (`LoopyardRunner.Roots`).

  A join token is a secret, so it is never an argument (arguments show in
  the process list and stay in shell history). The first start asks for it
  without showing it and keeps it in the runner's own folder; later starts
  need nothing. A program that starts runners passes `--token-file`.

  The server is known by its key (`--key`, the pin the Machines page shows in
  the join command), not by its address: any address that reaches it works,
  a LAN address, Tailscale or a VPN alike. The first start keeps the key, and
  every connection after checks it, so a runner never sends its token to a
  server that cannot prove it holds that key. Plain `http` is taken only for
  this machine's own loopback, where nothing crosses a network.
  """

  @flags [
    url: :string,
    key: :string,
    link: :string,
    join: :string,
    path: :keep,
    name: :string,
    home: :string,
    token_file: :string,
    socket: :string
  ]

  @usage """
  Usage: loopyard runner start --url URL --key KEY --link HOST:PORT --path DIR [--path DIR ...] [--join CODE] [--name NAME] [--home DIR]
         loopyard runner install (the same flags): keep it running on this Mac, from now and at every login

    --url URL          where the Loopyard server is, as this machine reaches it
    --key KEY          the server's key, as the Machines page shows it
                       (sha256//…). Needed the first time; kept after that.
    --link HOST:PORT   where the server's machine link listens. The join line
                       gives it. Without it the runner dials the WebSocket at
                       --url with a join token (through the relay).
    --path DIR         a folder agents may be started in, and every folder inside
                       it. Give it once for each such folder; --path / allows the
                       whole machine. Claude Code started there can still reach
                       other folders, asking first as it always does.
    --join CODE        the one-time code from the join line on the server's
                       Add a machine page: the runner joins with it, showing
                       the server this machine's own key. Needed the first
                       time only; needs --link.
    --name NAME        what the server calls this machine (default: its host name)
    --home DIR         where the runner keeps its files (default: ~/.loopyard-runner)
    --token-file FILE  read the join token from FILE instead of asking for it
                       (a runner without --link)
    --socket FILE      a server on this machine: reach it through this socket
                       file (Tether, `Loopyard.Wire.Shapes`) instead of
                       --url. Loopyard passes it to the runner it starts itself.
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

  # Where the machine link is, as `{host, port}` in place of the text.
  defp link(opts) do
    case {opts[:link], opts[:join]} do
      {nil, join} when is_binary(join) ->
        {:error,
         "--join needs --link, where the server's machine link listens: " <>
           "take the whole line from the server's Add a machine page."}

      {nil, _} ->
        paths(opts)

      {text, _} ->
        case address(text) do
          {:ok, address} ->
            paths(Keyword.put(opts, :link, address))

          :error ->
            {:error, "--link takes the address of the server's machine link: --link HOST:PORT"}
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
  one: its folder, the server's key kept, and what it proves itself with in
  hand. `runner install` stops here and hands the rest to launchd.

  On the machine link (`--link`) that is this machine's own key
  (`LoopyardRunner.MachineKey`), made and shown to the server when it joins
  (`--join`). Otherwise it is a join token: kept from before, read from
  `--token-file`, or asked for. The credential comes back as the options
  `LoopyardRunner.Link` takes: `[key: identity]` or `[token: token]`.
  """
  def prepare(args) do
    with {:ok, opts} <- parse(args),
         :ok <- home(opts[:home]),
         {:ok, pin} <- pin(opts[:key]),
         {:ok, credential} <- credential(opts, pin) do
      {:ok, opts, pin, credential}
    end
  end

  defp credential(opts, pin) do
    cond do
      opts[:link] && is_nil(pin) ->
        {:error,
         "The machine link is held to the server's key: give --key sha256//… " <>
           "as the line from the server's Add a machine page does."}

      opts[:link] && opts[:join] ->
        key = LoopyardRunner.MachineKey.ensure()

        with :ok <-
               LoopyardRunner.Join.join(opts[:url], pin, opts[:join], name(opts), key.certificate),
             do: {:ok, [key: key]}

      opts[:link] ->
        case LoopyardRunner.MachineKey.read() do
          {:ok, key} ->
            {:ok, [key: key]}

          :error ->
            {:error,
             "This machine has not joined that server yet (#{LoopyardRunner.MachineKey.file()} " <>
               "is missing). Run the line from the server's Add a machine page."}
        end

      true ->
        with {:ok, token} <- token(opts[:token_file]), do: {:ok, [token: token]}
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
      {:ok, text} -> present(text, "#{file} is empty.")
      {:error, reason} -> {:error, "Cannot read #{file}: #{:file.format_error(reason)}"}
    end
  end

  defp token(nil) do
    kept = Path.join(LoopyardRunner.state_dir(), "token")

    case File.read(kept) do
      {:ok, text} ->
        present(text, "#{kept} is empty. Remove it and start again.")

      {:error, _} ->
        with {:ok, token} <- ask_token(),
             {:ok, token} <- present(token, "No token given.") do
          File.mkdir_p!(Path.dirname(kept))
          File.chmod(Path.dirname(kept), 0o700)
          File.write!(kept, token)
          File.chmod!(kept, 0o600)
          {:ok, token}
        end
    end
  end

  defp ask_token do
    with {:error, :no_terminal} <- secret("Join token (from the server's Machines page): ") do
      {:error,
       "There is no terminal to ask for the join token on. " <>
         "Run this where you can type, or pass --token-file."}
    end
  end

  defp present(text, otherwise) do
    case String.trim(text) do
      "" -> {:error, otherwise}
      token -> {:ok, token}
    end
  end

  @doc """
  Ask for a line that must not be shown as it is typed. Without a terminal
  there is nobody to ask: `{:error, :no_terminal}`.
  """
  def secret(prompt) do
    case :shell.start_interactive({:noshell, :raw}) do
      :ok ->
        IO.write(prompt)
        line = read_hidden("")
        :shell.start_interactive({:noshell, :cooked})
        IO.write("\n")
        {:ok, line}

      _ ->
        {:error, :no_terminal}
    end
  end

  defp read_hidden(so_far) do
    case IO.getn("", 1) do
      key when key in ["\r", "\n"] -> so_far
      key when key in ["\d", "\b"] -> read_hidden(String.slice(so_far, 0..-2//1))
      # Ctrl-C and Ctrl-D: give up with nothing.
      key when key in [<<3>>, <<4>>] -> ""
      key when is_binary(key) -> read_hidden(so_far <> key)
      _ -> so_far
    end
  end
end
