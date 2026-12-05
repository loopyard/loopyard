defmodule LoopyardRunner.CLI do
  @moduledoc """
  `loopyard runner start`: what a runner is told on its command line.

      loopyard runner start --url http://mothership:4040 --path ~/Projects --name studio

  `--path` is required, once or more: the folders agents may be started in
  (`--path /` for the whole machine). It limits where an agent starts, not
  what Claude Code does once started; it is not a sandbox
  (`LoopyardRunner.Roots`).

  The join token is a secret, so it is never an argument (arguments show in
  the process list and stay in shell history). The first start asks for it
  without showing it and keeps it in the runner's own folder; later starts
  need nothing. A program that starts runners passes `--token-file`.
  """

  @flags [url: :string, path: :keep, name: :string, home: :string, token_file: :string]

  @usage """
  Usage: loopyard runner start --url URL --path DIR [--path DIR ...] [--name NAME] [--home DIR] [--token-file FILE]

    --url URL          where the Loopyard server is, as this machine reaches it
    --path DIR         a folder agents may be started in, and every folder inside
                       it. Give it once for each such folder; --path / allows the
                       whole machine. Claude Code started there can still reach
                       other folders, asking first as it always does.
    --name NAME        what the server calls this machine (default: its host name)
    --home DIR         where the runner keeps its files (default: ~/.loopyard-runner)
    --token-file FILE  read the join token from FILE instead of asking for it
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
        {:error, "Say where the server is: --url http://ADDRESS:4040"}

      %URI{scheme: scheme, host: host}
      when scheme in ["http", "https"] and host not in [nil, ""] ->
        paths(opts)

      _ ->
        {:error, "--url must look like http://ADDRESS:4040"}
    end
  end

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
    with {:ok, opts} <- parse(args),
         :ok <- home(opts[:home]),
         {:ok, token} <- token(opts[:token_file]) do
      {:ok, host} = :inet.gethostname()
      Application.put_env(:loopyard_runner, :roots, opts[:path])

      LoopyardRunner.attach(
        url: opts[:url],
        token: token,
        machine: opts[:name] || to_string(host)
      )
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
