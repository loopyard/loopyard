defmodule Loopyard.CLI do
  @moduledoc """
  The `loopyard` command: what was typed, read into what to do.

      loopyard server start --port 4040 --bind 100.64.0.7 --path ~/Projects
      loopyard server stop
      loopyard server link
      loopyard server install
      loopyard runner start --url https://100.64.0.7:4040 --key sha256//… --link 100.64.0.7:4042 --path ~/Projects

  Everything a person chooses is a flag. Nothing secret is: a runner joins
  with a code that works once and is known by a key it made itself.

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
    loopyard open [--home DIR]
    loopyard server stop [--agents] [--home DIR]
    loopyard server link [--home DIR] [--port N]
    loopyard shell MACHINE [--home DIR]
    loopyard server install [--port 4040] [--bind ADDRESS | --lan] [--path DIR ...] [--home DIR]
    loopyard server uninstall [--port 4040] [--home DIR]
    loopyard runner start --url URL --key KEY [--link HOST:PORT] [--relay HOST:PORT] --path DIR [--path DIR ...] [--join CODE] [--name NAME] [--home DIR]
    loopyard version
    loopyard help

  loopyard, or loopyard server start
    Run Loopyard on this machine and keep a runner going beside it.
      --port N        the port to listen on (default 4040)
      --bind ADDRESS  an address of this machine that other devices can reach:
                      its Tailscale or Wi-Fi address, or 0.0.0.0 for all of
                      them. Without it only this machine can open Loopyard.
      --lan           listen on every address of this machine: the same as
                      --bind 0.0.0.0. Either way nobody gets in without being
                      signed in.
      --relay HOST:PORT, --relay-name NAME
                      be reached from anywhere as NAME through the relay at
                      HOST:PORT, which carries what passes without being able
                      to read it. This machine dials out; nothing is opened on
                      a router. --relay-key KEY holds the
                      relay to its key when its certificate is its own.
      --path DIR      a folder agents on this machine may be started in, and
                      every folder inside it. Give it once for each folder;
                      --path / allows the whole machine (default: your home
                      folder). A runner already going keeps the folders it was
                      started with until it starts again (server stop --agents).
      --ports FROM-TO where Loopyard gives each dev server an agent registers
                      a port of its own (default 4100-4199), on the address
                      it listens on. Only people signed in to Loopyard, and
                      browsers they open one in from it, get in.
      --url URL       the address people open Loopyard at, when something in
                      front of it (a proxy that speaks https for it) gives it
                      a different one than it listens on, such as
                      https://loopyard.example.com. Pages opened at any other
                      address then load but stay disconnected.
      --home DIR      where accounts, machines and conversations are kept
                      (default ~/.loopyard2)

  open
    Open the Loopyard running on this machine in your browser, signed in as
    the owner. No password: being at this machine is the proof. This is the
    way back in if you are signed out everywhere or see a page you cannot
    get past.

  server stop
    Stop the server that is running out of --home. Agents keep working and are
    there when it starts again.
      --agents        stop this machine's agents as well

  server link
    What open does, printed instead of opened, with a link for a phone or
    another computer: for a machine you reach over ssh. On a new Loopyard
    the link sets the first person up; later it signs a new device in as
    the owner. It works once.

  shell MACHINE
    A login shell on MACHINE (its name or its id), in this terminal, through
    the Loopyard running on this Mac: the shell of its Terminal page. Being
    at this Mac as the user Loopyard runs as is the proof. The machine's
    Terminal must be on, and it must not have been set up with --no-shell.
    It ends with the shell, and its exit status is the shell's.

  server install
    Keep Loopyard running on this Mac: started now, at every login, and again
    if it ends, with no terminal to keep open. Takes the flags of server
    start. After that, server stop starts it afresh (use it after putting a
    new loopyard file in place); server uninstall ends it.

  server uninstall
    Stop Loopyard and no longer start it at login. Agents keep working.
    --port says which server, when it is not the one in --home.

  runner start
    Let a Loopyard server on another machine run agents on this one. The
    line from its Add a machine page gives every flag.
      --url URL       where that server is, as this machine reaches it
      --key KEY       the server's key (sha256//…), kept after the first start
      --link H:P      its machine link, on its network
      --relay H:P     its address at the relay, when it has remote access on;
                      tried when the machine link cannot be reached
      --join CODE     the one-time code the first start joins with
      --path DIR      a folder agents may be started in, and every folder
                      inside it. Required: give it once for each folder, or
                      --path / for the whole machine. Claude Code started there
                      can still reach other folders, asking first as it always
                      does; this is where agents start, not a sandbox.
      --name NAME     what the server calls this machine (default: host name)
      --home DIR      where the runner keeps its files (default ~/.loopyard-runner)
      --no-shell      never give a shell on this machine through the server
                      (its Terminal), whatever the server says. Kept with
                      the other flags; running the command again without it
                      is the only way to change it.
      --no-screen     the same for sharing this machine's screen
      --no-awake      let this machine sleep as its system says, rather than
                      keeping it awake while the runner runs (the default)
  """

  @server_flags [
    port: :integer,
    bind: :string,
    home: :string,
    lan: :boolean,
    path: :keep,
    ports: :string,
    url: :string,
    relay: :string,
    relay_name: :string,
    relay_key: :string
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

  @doc """
  What starts the server on `port` at login, for `server install` and for
  Start at login turned on from its machine's page alike, so the two write
  the same agent: the packed program `exe` (the path it was started by,
  which is where an update puts the next build), `server start` with the
  flags this start was given, its port and home written in so nothing
  depends on a default, and its log in its home.
  """
  def login_spec(exe, opts, port) do
    flags =
      ["--port", to_string(port)] ++
        (opts
         |> Keyword.drop([:port, :home])
         |> Enum.flat_map(fn
           {_name, false} -> []
           {name, true} -> ["--#{flag(name)}"]
           {name, value} -> ["--#{flag(name)}", to_string(value)]
         end)) ++ ["--home", Loopyard.home()]

    LoopyardRunner.Login.spec(exe, flags, server_log())
  end

  defp flag(name), do: name |> to_string() |> String.replace("_", "-")

  @doc "Where a server kept by launchd writes what it says: `server.log` in its home."
  def server_log, do: Loopyard.path("server.log")

  @doc "The packed program this is running from, or nil when run from a checkout."
  def exe, do: System.get_env("LOOPYARD_EXE")

  @doc """
  The port the server in this home last started on (it writes it), or the
  default: what `server link` uses without `--port`.
  """
  def running_port do
    with {:ok, text} <- File.read(Loopyard.path("port")),
         {port, _} when port in 1..65_535 <- Integer.parse(String.trim(text)) do
      port
    else
      _ -> 4040
    end
  end

  @doc """
  The https addresses other devices reach the server in this home at, as it
  wrote them when it started, or nil when it has not said (then every
  address of this machine is tried).
  """
  def running_origins do
    case File.read(Loopyard.path("origins")) do
      {:ok, text} ->
        text
        |> String.split("\n", trim: true)
        |> Enum.filter(&String.starts_with?(&1, "https://"))

      _ ->
        nil
    end
  end

  @doc """
  A command for this server (`command("open")`, `command("server stop")`), as
  it is to be typed on its machine: this very program, and this server's
  home when it is not the usual one, so it can be copied and run as it is.
  `loopyard` when that name on the PATH is this program. `home?: false`
  for a command that is about no server (`help`).
  """
  def command(words, opts \\ []) do
    program =
      case exe() do
        nil ->
          "loopyard"

        exe ->
          if same_file?(System.find_executable("loopyard"), exe), do: "loopyard", else: typed(exe)
      end

    home = Loopyard.home()

    flags =
      if Keyword.get(opts, :home?, true) and home != Path.expand("~/.loopyard2"),
        do: " --home " <> typed(home),
        else: ""

    program <> " " <> words <> flags
  end

  defp same_file?(nil, _), do: false

  defp same_file?(a, b) do
    with {:ok, %{inode: inode, major_device: device}} <- File.stat(a),
         {:ok, %{inode: ^inode, major_device: ^device}} <- File.stat(b),
         do: true,
         else: (_ -> false)
  end

  # A path as it is typed in a shell: under the home folder with `~`, and
  # quoted when it has anything a shell would split or read.
  defp typed(path) do
    home = System.user_home!()

    {start, rest} =
      if String.starts_with?(path, home <> "/"),
        do: {"~/", String.replace_prefix(path, home <> "/", "")},
        else: {"", path}

    if rest =~ ~r{\A[A-Za-z0-9._/+-]+\z},
      do: start <> rest,
      else:
        if(start == "",
          do: "'#{String.replace(rest, "'", "'\\''")}'",
          else: "~/'#{String.replace(rest, "'", "'\\''")}'"
        )
  end

  @doc "Read the words into what to do."
  def parse(nil), do: {:server, []}
  # `loopyard` alone is the server; its flags can follow at once.
  def parse([]), do: {:server, []}
  def parse([word | _]) when word in ["help", "--help", "-h"], do: :help
  def parse([word | _]) when word in ["version", "--version", "-v"], do: :version
  def parse(["server", "start" | flags]), do: flags(:server, flags, @server_flags)
  def parse(["-" <> _ | _] = flags), do: flags(:server, flags, @server_flags)
  def parse(["open" | flags]), do: flags(:open, flags, home: :string, port: :integer)
  def parse(["server", "stop" | flags]), do: flags(:stop, flags, home: :string, agents: :boolean)
  def parse(["server", "link" | flags]), do: flags(:link, flags, home: :string, port: :integer)

  def parse(["shell", "-" <> _ | _]), do: {:error, "Say which machine: loopyard shell MACHINE"}

  def parse(["shell", machine | flags]) do
    with {:shell, opts} <- flags(:shell, flags, home: :string), do: {:shell, machine, opts}
  end

  def parse(["shell"]), do: {:error, "Say which machine: loopyard shell MACHINE"}
  # Run by a deploy (`bin/live`), not a person: see `Loopyard.Deploy`.
  def parse(["server", "take" | flags]), do: flags(:take, flags, home: :string)
  def parse(["server", "format" | flags]), do: flags(:format, flags, home: :string)

  def parse(["server", "undo" | flags]),
    do: flags(:undo, flags, home: :string, to: :integer)

  def parse(["server", "install" | flags]), do: flags(:install, flags, @server_flags)

  def parse(["server", "uninstall" | flags]),
    do: flags(:uninstall, flags, home: :string, port: :integer)

  def parse(["runner", "start" | rest]), do: {:runner, rest}
  def parse(["runner", "install" | rest]), do: {:runner_install, rest}
  def parse(["runner", "uninstall"]), do: :runner_uninstall
  # Started by Claude Code, not a person: the Loopyard tools on stdio.
  def parse(["runner", "mcp" | rest]), do: {:mcp, rest}
  # Started by the runner, not a person: an ACP agent spoken to as Claude is.
  def parse(["runner", "acp" | rest]), do: {:acp, rest}
  # A coding agent onto this machine: by hand, or started by the mothership.
  def parse(["install" | rest]), do: {:install_agent, rest}
  def parse(["runner", "install-agent" | rest]), do: {:install_agent, rest}

  def parse(["server" | _]),
    do: {:error, "Say what to do with the server: start, stop, link, install or uninstall."}

  def parse(["runner" | _]),
    do: {:error, "Say what to do with the runner: start, install or uninstall."}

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

      opts[:relay] && relay(opts) == :error ->
        {:error,
         "--relay takes the relay's address and port (relay.example.com:4444). " <>
           "--relay-name NAME asks for a name there (letters, digits and -); without it the relay gives one."}

      opts[:relay_key] && Loopyard.Pin.parse(opts[:relay_key]) == :error ->
        {:error, "--relay-key takes the relay's key as it prints it: sha256//…"}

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

  @doc """
  What `--relay HOST:PORT [--relay-name NAME] [--relay-key KEY]` ask for, as
  `Loopyard.Remote` wants it, or `:error`. With no name the relay gives
  this server one, and the same one each time (`name: ""`).
  """
  def relay(opts) do
    with text when is_binary(text) <- opts[:relay],
         [host, port] <- String.split(text, ":"),
         {port, ""} when port in 1..65_535 <- Integer.parse(port),
         true <- host != "",
         name = opts[:relay_name] || "",
         true <- name == "" or Relay.Protocol.label?(name) do
      {:ok, [relay: {host, port}, name: name, relay_key: opts[:relay_key]]}
    else
      _ -> :error
    end
  end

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

  @doc "Where to open Loopyard, one address per line."
  def addresses(ip, port) do
    hosts =
      cond do
        not exposed?(ip) -> ["localhost"]
        ip in [{0, 0, 0, 0}, {0, 0, 0, 0, 0, 0, 0, 0}] -> ["localhost" | reachable()]
        true -> [ip |> :inet.ntoa() |> to_string()]
      end

    # Plain http only where it stays on this machine; every other address
    # speaks TLS (`Loopyard.Application.listeners/2`).
    Enum.map(hosts, fn
      "localhost" = host -> "http://#{host}:#{port}"
      host -> "https://#{host}:#{port}"
    end)
  end

  @doc "This machine's own addresses on the networks it is joined to."
  def reachable do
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
