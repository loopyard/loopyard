defmodule Loopyard.CLI do
  @moduledoc """
  The `loopyard` command: what was typed, read into what to do.

      loopyard server start --port 4040 --bind 100.64.0.7 --path ~/Projects
      loopyard server stop
      loopyard server password
      loopyard server install
      loopyard runner start --url http://100.64.0.7:4040 --path ~/Projects --name studio

  Everything a person chooses is a flag. Secrets are never flags: the password
  and a runner's join token are asked for without being shown.

  The words come from the packed program (`rel/launcher.sh` passes them on and
  names itself in `LOOPYARD_EXE`) or from `mix loopyard`. With neither, as
  under `mix phx.server` or the tests, there is no command and Loopyard serves
  with its defaults.
  """

  @version Mix.Project.config()[:version]

  @usage """
  Loopyard #{@version}: Claude Code agents on your machines and accounts, from one page.

  Usage:
    loopyard [--port 4040] [--bind ADDRESS | --lan] [--url URL] [--path DIR ...] [--ports 4100-4199] [--home DIR]
    loopyard server start [--port 4040] [--bind ADDRESS | --lan] [--url URL] [--path DIR ...] [--ports 4100-4199] [--home DIR]
    loopyard server stop [--agents] [--home DIR]
    loopyard server password [--home DIR]
    loopyard server install [--port 4040] [--bind ADDRESS] [--path DIR ...] [--home DIR]
    loopyard server uninstall
    loopyard runner start --url URL --path DIR [--path DIR ...] [--name NAME] [--home DIR]
    loopyard version
    loopyard help

  loopyard, or loopyard server start
    Run Loopyard on this machine and keep a runner going beside it.
      --port N        the port to listen on (default 4040)
      --bind ADDRESS  an address of this machine that other devices can reach:
                      its Tailscale or Wi-Fi address, or 0.0.0.0 for all of
                      them. Without it only this machine can open Loopyard.
                      With it every page asks for the password.
      --lan           listen on every address of this machine, with no
                      password unless one has been set. Anyone on the network
                      can then use every agent and account here: for a network
                      that is yours alone.
      --path DIR      a folder agents on this machine may be started in, and
                      every folder inside it. Give it once for each folder;
                      --path / allows the whole machine (default: your home
                      folder). A runner already going keeps the folders it was
                      started with until it starts again (server stop --agents).
      --ports FROM-TO where Loopyard gives each dev server an agent registers
                      a port of its own (default 4100-4199), on the address
                      it listens on. They are as open as Loopyard itself.
      --url URL       the address people open Loopyard at, when something in
                      front of it (a proxy that speaks https for it) gives it
                      a different one than it listens on, such as
                      https://loopyard.example.com. Pages opened at any other
                      address then load but stay disconnected.
      --home DIR      where accounts, machines and conversations are kept
                      (default ~/.loopyard2)

  server stop
    Stop the server that is running out of --home. Agents keep working and are
    there when it starts again.
      --agents        stop this machine's agents as well

  server password
    Set or change the password. It is asked for, never passed as a flag.

  server install
    Keep Loopyard running on this Mac: started now, at every login, and again
    if it ends, with no terminal to keep open. Takes the flags of server
    start. After that, server stop starts it afresh (use it after putting a
    new loopyard file in place); server uninstall ends it.

  server uninstall
    Stop Loopyard and no longer start it at login. Agents keep working.

  runner start
    Let a Loopyard server on another machine run agents on this one.
      --url URL       where that server is, as this machine reaches it
      --path DIR      a folder agents may be started in, and every folder
                      inside it. Required: give it once for each folder, or
                      --path / for the whole machine. Claude Code started there
                      can still reach other folders, asking first as it always
                      does; this is where agents start, not a sandbox.
      --name NAME     what the server calls this machine (default: host name)
      --home DIR      where the runner keeps its files (default ~/.loopyard-runner)
  """

  @server_flags [
    port: :integer,
    bind: :string,
    home: :string,
    lan: :boolean,
    path: :keep,
    ports: :string,
    url: :string
  ]

  def usage, do: @usage

  @doc """
  The origin of a `--url`: its scheme, host and port, which is what a browser
  names when a page of it opens the live connection.
  """
  def origin(text) do
    case URI.parse(text) do
      %URI{scheme: scheme, host: host, port: port}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        {:ok,
         "#{scheme}://#{host}" <> if(port == URI.default_port(scheme), do: "", else: ":#{port}")}

      _ ->
        :error
    end
  end

  def version, do: @version

  @doc "The words after `loopyard`, or nil when Loopyard was not started as a command."
  def argv do
    cond do
      args = Application.get_env(:loopyard, :argv) -> args
      exe() -> Enum.map(:init.get_plain_arguments(), &to_string/1)
      true -> nil
    end
  end

  @doc "The packed program this is running from, or nil when run from a checkout."
  def exe, do: System.get_env("LOOPYARD_EXE")

  @doc "Read the words into what to do."
  def parse(nil), do: {:server, []}
  # `loopyard` alone is the server; its flags can follow at once.
  def parse([]), do: {:server, []}
  def parse([word | _]) when word in ["help", "--help", "-h"], do: :help
  def parse([word | _]) when word in ["version", "--version", "-v"], do: :version
  def parse(["server", "start" | flags]), do: flags(:server, flags, @server_flags)
  def parse(["-" <> _ | _] = flags), do: flags(:server, flags, @server_flags)
  def parse(["server", "stop" | flags]), do: flags(:stop, flags, home: :string, agents: :boolean)
  def parse(["server", "password" | flags]), do: flags(:password, flags, home: :string)
  def parse(["server", "install" | flags]), do: flags(:install, flags, @server_flags)
  def parse(["server", "uninstall"]), do: :uninstall
  def parse(["runner", "start" | rest]), do: {:runner, rest}
  # Started by Claude Code, not a person: the Loopyard tools on stdio.
  def parse(["runner", "mcp" | rest]), do: {:mcp, rest}

  def parse(["server" | _]),
    do: {:error, "Say what to do with the server: start, stop, password, install or uninstall."}

  def parse(["runner" | _]), do: {:error, "Say what to do with the runner: start."}
  def parse([word | _]), do: {:error, "There is no \"#{word}\" command."}

  defp flags(command, args, allowed) do
    case OptionParser.parse(args, strict: allowed) do
      {_opts, _, [{flag, _} | _]} -> {:error, "Unknown or incomplete flag: #{flag}"}
      {_opts, [word | _], _} -> {:error, "Did not expect \"#{word}\"."}
      {opts, [], []} -> check(command, opts)
    end
  end

  defp check(command, opts) do
    cond do
      opts[:port] && opts[:port] not in 1..65_535 ->
        {:error, "--port must be from 1 to 65535."}

      opts[:bind] && address(opts[:bind]) == :error ->
        {:error, bad_address(opts[:bind])}

      opts[:ports] && ports(opts[:ports]) == :error ->
        {:error, bad_ports(opts[:ports])}

      opts[:url] && origin(opts[:url]) == :error ->
        {:error,
         "--url takes an address such as https://loopyard.example.com, not #{opts[:url]}."}

      true ->
        paths(command, opts)
    end
  end

  # Each --path made real and absolute in place of what was typed, so an
  # install writes in folders that mean the same from wherever it is started.
  defp paths(command, opts) do
    case Keyword.get_values(opts, :path) do
      [] ->
        {command, opts}

      given ->
        with {:ok, roots} <- LoopyardRunner.Roots.parse(given),
             do: {command, Keyword.delete(opts, :path) ++ Enum.map(roots, &{:path, &1})}
    end
  end

  @doc """
  The folders the runner beside the server may start agents in: those given
  with --path, or the home folder.
  """
  def runner_paths(opts) do
    case Keyword.get_values(opts, :path) do
      [] -> [LoopyardRunner.Roots.real(System.user_home() || "/")]
      paths -> paths
    end
  end

  @doc """
  The range `--ports` names (`4100-4199`): where Loopyard takes a port of its
  own for each dev server an agent registers.
  """
  def ports(text) do
    with [from, to] <- String.split(text, "-"),
         {from, ""} <- Integer.parse(String.trim(from)),
         {to, ""} <- Integer.parse(String.trim(to)),
         true <- from in 1..65_535 and to in from..65_535//1 do
      {:ok, from..to}
    else
      _ -> :error
    end
  end

  defp bad_ports(text),
    do: "--ports takes a range of ports such as 4100-4199, not #{text}."

  @doc "An IP address as the listener wants it."
  def address(text) do
    case text |> String.to_charlist() |> :inet.parse_address() do
      {:ok, ip} -> {:ok, ip}
      {:error, _} -> :error
    end
  end

  defp bad_address(text),
    do: "--bind takes an IP address of this machine, such as 100.64.0.7 or 0.0.0.0, not #{text}."

  @doc "Whether listening on `ip` lets other machines in."
  def exposed?(ip), do: ip not in [{127, 0, 0, 1}, {0, 0, 0, 0, 0, 0, 0, 1}]

  @doc """
  Ask for a new password, twice, without showing it. Used by `server password`
  and by the first `server start --bind` on a machine that has none.
  """
  def new_password do
    with {:ok, first} <- LoopyardRunner.CLI.secret("New password: "),
         :ok <- Loopyard.Password.acceptable(first),
         {:ok, again} <- LoopyardRunner.CLI.secret("Again: ") do
      if first == again, do: {:ok, first}, else: {:error, "Those were not the same."}
    end
  end

  @doc "Where to open Loopyard, one address per line."
  def addresses(ip, port) do
    hosts =
      cond do
        not exposed?(ip) -> ["localhost"]
        ip in [{0, 0, 0, 0}, {0, 0, 0, 0, 0, 0, 0, 0}] -> ["localhost" | reachable()]
        true -> [ip |> :inet.ntoa() |> to_string()]
      end

    Enum.map(hosts, &"http://#{&1}:#{port}")
  end

  # This machine's own addresses on the networks it is joined to.
  defp reachable do
    with {:ok, interfaces} <- :inet.getifaddrs() do
      for {_name, facts} <- interfaces,
          {:addr, {a, _, _, _} = ip} <- facts,
          a != 127,
          do: ip |> :inet.ntoa() |> to_string()
    else
      _ -> []
    end
  end
end
