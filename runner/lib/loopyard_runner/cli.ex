defmodule LoopyardRunner.CLI do
  @moduledoc """
  `loopyard runner start`: what a runner is told on its command line.

      loopyard runner start --url https://mothership:4040 --key sha256//… --path ~/Projects --name studio

  `--path` is required, once or more: the folders agents may be started in
  (`--path /` for the whole machine). It limits where an agent starts, not
  what Claude Code does once started; it is not a sandbox
  (`LoopyardRunner.Roots`).

  The join token is a secret, so it is never an argument (arguments show in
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
    join: :string,
    path: :keep,
    name: :string,
    home: :string,
    token_file: :string,
    socket: :string
  ]

  @usage """
  Usage: loopyard runner start --url URL --key KEY --path DIR [--path DIR ...] [--join CODE] [--name NAME] [--home DIR] [--token-file FILE]
         loopyard runner install (the same flags): keep it running on this Mac, from now and at every login

    --url URL          where the Loopyard server is, as this machine reaches it
    --key KEY          the server's key, as the Machines page shows it
                       (sha256//…). Needed the first time; kept after that.
    --path DIR         a folder agents may be started in, and every folder inside
                       it. Give it once for each such folder; --path / allows the
                       whole machine. Claude Code started there can still reach
                       other folders, asking first as it always does.
    --join CODE        the one-time code from the join line on the server's
                       Machines page: the runner trades it for its token, so
                       nothing is asked for. Needed the first time only.
    --name NAME        what the server calls this machine (default: its host name)
    --home DIR         where the runner keeps its files (default: ~/.loopyard-runner)
    --token-file FILE  read the join token from FILE instead of asking for it
    --socket FILE      a server on this machine: reach it through this socket
                       file (Hermetic, `Loopyard.Wire.Contract`) instead of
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
        paths(opts)

      text ->
        case Loopyard.Pin.parse(text) do
          {:ok, pin} ->
            paths(Keyword.put(opts, :key, pin))

          :error ->
            {:error, "--key takes the server's key as the Machines page shows it: sha256//…"}
        end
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
    with {:ok, opts, pin, token} <- prepare(args) do
      {:ok, host} = :inet.gethostname()
      Application.put_env(:loopyard_runner, :roots, opts[:path])

      LoopyardRunner.attach(
        url: opts[:url],
        pin: pin,
        token: token,
        socket: opts[:socket],
        machine: opts[:name] || to_string(host)
      )
    end
  end

  @doc """
  Read the flags and get this machine ready to be a runner without becoming
  one: its folder, the server's key kept, and its token in hand (kept from
  before, traded for a join code, or asked for). `runner install` stops here
  and hands the rest to launchd.
  """
  def prepare(args) do
    with {:ok, opts} <- parse(args),
         :ok <- home(opts[:home]),
         {:ok, pin} <- pin(opts[:key]),
         {:ok, token} <- token(opts[:token_file], opts[:url], pin, opts[:join]) do
      {:ok, opts, pin, token}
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

  defp token(file, _url, _pin, _join) when is_binary(file) do
    case File.read(file) do
      {:ok, text} -> present(text, "#{file} is empty.")
      {:error, reason} -> {:error, "Cannot read #{file}: #{:file.format_error(reason)}"}
    end
  end

  defp token(nil, url, pin, join) do
    kept = Path.join(LoopyardRunner.state_dir(), "token")

    case File.read(kept) do
      {:ok, text} ->
        present(text, "#{kept} is empty. Remove it and start again.")

      {:error, _} ->
        asked =
          if is_binary(join),
            do: LoopyardRunner.Join.token(url, pin, join),
            else: ask_token()

        with {:ok, token} <- asked,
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
