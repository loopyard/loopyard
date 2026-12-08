defmodule Loopyard.Application do
  @moduledoc """
  Where the program starts. What it becomes depends on the command it was
  given (`Loopyard.CLI`): the server, a runner for a server elsewhere, or one
  of the short commands that say something and end.
  """
  use Application

  alias Loopyard.{CLI, Password}
  alias LoopyardRunner.Single

  @impl true
  def start(_type, _args) do
    argv = CLI.argv()

    case CLI.parse(argv) do
      {:server, opts} ->
        serve(opts, argv != nil)

      {:runner, args} ->
        # The runner's Loopyard tools are this same file (`runner mcp`).
        if exe = CLI.exe(),
          do: Application.put_env(:loopyard_runner, :program, {exe, ["runner"], %{}})

        case LoopyardRunner.CLI.start(args) do
          :ok -> Supervisor.start_link([], strategy: :one_for_one)
          {:error, text} -> quit(text <> "\n\n" <> LoopyardRunner.CLI.usage())
        end

      {:mcp, args} ->
        # stdout is the MCP stream, so nothing else may be written to it.
        :logger.remove_handler(:default)

        spawn(fn ->
          Process.group_leader(self(), Process.whereis(:user))
          System.halt(if LoopyardRunner.MCP.main(args) == :ok, do: 0, else: 1)
        end)

        Supervisor.start_link([], strategy: :one_for_one)

      {:password, opts} ->
        put_home(opts)

        with {:ok, password} <- CLI.new_password(), :ok <- Password.set(password) do
          say("Password set.")
          System.halt(0)
        else
          {:error, :no_terminal} ->
            quit("There is no terminal to ask on. Run this where you can type.")

          {:error, text} ->
            quit(text)
        end

      {:install, opts} ->
        put_home(opts)
        {:ok, ip} = CLI.address(opts[:bind] || "127.0.0.1")
        # The home is always written in, so the agent does not depend on a default.
        flags =
          opts
          |> Keyword.put(:home, Loopyard.home())
          |> Enum.flat_map(fn
            {name, true} -> ["--#{name}"]
            {name, value} -> ["--#{name}", to_string(value)]
          end)

        with exe when is_binary(exe) <- CLI.exe() || {:error, :checkout},
             :ok <- front_door(ip, fn -> CLI.new_password() end),
             _ = Single.stop(server_socket()),
             :ok <- Loopyard.Login.install(exe, flags) do
          say("""
          Loopyard now runs on this Mac by itself: from now, at every login, and again if it ends.
          Open it at:
          #{Enum.map_join(CLI.addresses(ip, opts[:port] || 4040), "\n", &("  " <> &1))}

          #{folders(CLI.runner_paths(opts), opts)}

          Its log is #{Loopyard.Login.log()}.
          After putting a new loopyard file in place: loopyard server stop (it starts afresh).
          To end this: loopyard server uninstall
          """)

          System.halt(0)
        else
          {:error, :checkout} ->
            quit("Only the packed loopyard program can be installed, not a checkout.")

          {:error, text} when is_binary(text) and text != "" ->
            quit(text)

          _ ->
            quit("Not installed.")
        end

      :uninstall ->
        case Loopyard.Login.uninstall() do
          :ok -> say("Loopyard has stopped and no longer starts at login. Agents keep working.")
          :not_installed -> say("Loopyard was not set to start at login.")
          {:error, text} -> quit(text)
        end

        System.halt(0)

      {:stop, opts} ->
        put_home(opts)
        runner = opts[:agents] && Single.stop(Loopyard.path(["runner", "runner.sock"]))

        case {Single.stop(server_socket()), runner} do
          {:ok, :ok} ->
            say("Loopyard and this machine's agents have stopped.")

          {:ok, _} ->
            if Loopyard.Login.installed?(),
              do:
                say(
                  "Loopyard has stopped and this Mac is starting it afresh. Agents keep working."
                ),
              else: say("Loopyard has stopped. Agents keep working; start it again to see them.")

          {:not_running, :ok} ->
            say("Loopyard was not running. This machine's agents have stopped.")

          {:not_running, _} ->
            quit("Loopyard is not running out of #{Loopyard.home()}.")

          _ ->
            quit("It was asked to stop but has not yet. Look again in a moment.")
        end

        System.halt(0)

      :version ->
        say("loopyard " <> CLI.version())
        System.halt(0)

      :help ->
        say(CLI.usage())
        System.halt(0)

      {:error, text} ->
        quit(text <> "\n\n" <> CLI.usage())
    end
  end

  # A flag wins over what the config files say (the tests pin a port and a
  # throwaway home there); the defaults are for everyone else.
  defp serve(opts, commanded?) do
    put_home(opts)
    port = opts[:port] || Application.get_env(:loopyard, :port) || 4040
    lan? = opts[:lan] == true

    {:ok, ip} =
      CLI.address(
        opts[:bind] || (lan? && "0.0.0.0") || Application.get_env(:loopyard, :bind) || "127.0.0.1"
      )

    ask =
      if commanded? do
        fn ->
          say("--bind lets other devices reach Loopyard, so every page will ask for a password.")
          CLI.new_password()
        end
      else
        fn -> {:error, :nobody_to_ask} end
      end

    with :ok <- short_home(),
         :ok <- only_one(),
         :ok <- Loopyard.Format.upgrade(Loopyard.home()),
         :ok <- free(ip, port),
         :ok <- front_door(ip, ask, lan?) do
      Application.put_env(:loopyard, :port, port)
      Application.put_env(:loopyard, :runner_paths, CLI.runner_paths(opts))

      with text when is_binary(text) <- opts[:ports],
           {:ok, range} <- CLI.ports(text),
           do: Application.put_env(:loopyard, :ports, range)

      Application.put_env(
        :loopyard,
        LoopyardWeb.Endpoint,
        Keyword.merge(Application.get_env(:loopyard, LoopyardWeb.Endpoint, []),
          http: [ip: ip, port: port],
          secret_key_base: secret_key_base(),
          # The live connection is taken only from a page of this server:
          # the address it was reached at, or the one `--url` names when a
          # proxy in front gives it another (the server sees plain http on
          # its own port there, the browser https on the proxy's).
          check_origin: origins(opts[:url]),
          server: true
        )
      )

      children =
        [
          {Single, path: server_socket(), name: Loopyard.Single},
          {Phoenix.PubSub, name: Loopyard.PubSub},
          Loopyard.Store,
          Loopyard.Vitals,
          Loopyard.Machines,
          {Registry, keys: :unique, name: Loopyard.Agents.Registry},
          {DynamicSupervisor, name: Loopyard.Agents.Supervisor, strategy: :one_for_one},
          {Registry, keys: :unique, name: Loopyard.Ports.Registry},
          Loopyard.Ports,
          Loopyard.SignIn,
          LoopyardWeb.Presence,
          LoopyardWeb.Endpoint
        ] ++ local_runner()

      # rest_for_one: the endpoint (and with it every runner's socket) comes up
      # only after the things a runner's first message needs.
      with {:ok, pid} <-
             Supervisor.start_link(children, strategy: :rest_for_one, name: Loopyard.Supervisor) do
        if commanded?, do: announce(ip, port, opts)
        {:ok, pid}
      end
    else
      {:error, text} -> if commanded?, do: quit(text), else: raise(text)
    end
  end

  defp put_home(opts) do
    home =
      Path.expand(opts[:home] || Application.get_env(:loopyard, :home) || "~/.loopyard2")

    Application.put_env(:loopyard, :home, home)
    File.mkdir_p!(home)
    File.chmod(home, 0o700)
  end

  @doc """
  Loopyard holds the accounts' tokens and starts programs on this machine, so
  it does not listen beyond this machine without a password on every page.
  When there is none yet, `ask` is how one is asked for. The owner can say
  the network is theirs alone (`--lan`); it is then said at every
  start that anyone who reaches the address is in.
  """
  def front_door(ip, ask, open? \\ false) do
    cond do
      not CLI.exposed?(ip) ->
        :ok

      open? ->
        :ok

      Password.set?() ->
        :ok

      true ->
        with {:ok, password} <- ask.(), :ok <- Password.set(password) do
          :ok
        else
          {:error, text} when is_binary(text) and text != "" ->
            {:error, text}

          _ ->
            {:error,
             "Loopyard will not listen beyond this machine without a password. " <>
               "Set one first: loopyard server password"}
        end
    end
  end

  defp server_socket, do: Loopyard.path("server.sock")

  # Loopyard and its runner are reached through socket files in the home, and
  # the system caps a socket file's whole path at about a hundred bytes. Said
  # here, in a sentence, instead of a crash report.
  @socket_path_limit 103
  defp short_home do
    longest = Loopyard.path(["runner", "runner.sock"])

    if byte_size(longest) > @socket_path_limit do
      over = byte_size(longest) - @socket_path_limit

      {:error,
       "The folder for Loopyard's records, #{Loopyard.home()}, has a path #{over} characters too long for the socket files kept in it. Choose a shorter one with --home."}
    else
      :ok
    end
  end

  # Two servers on one home would write over each other's records.
  defp only_one do
    if Single.running?(server_socket()),
      do:
        {:error,
         "Loopyard is already running out of #{Loopyard.home()}. Stop it first: loopyard server stop"},
      else: :ok
  end

  # Said here, in a sentence, so that a port in use is not a page of crash
  # report.
  defp origins(nil), do: :conn

  defp origins(url) do
    {:ok, origin} = CLI.origin(url)
    [origin]
  end

  defp free(ip, port) do
    family = if tuple_size(ip) == 8, do: [:inet6], else: []

    case :gen_tcp.listen(port, family ++ [ip: ip, reuseaddr: true]) do
      {:ok, socket} ->
        :gen_tcp.close(socket)

      {:error, :eaddrinuse} ->
        {:error, "Port #{port} is in use. Is Loopyard already running? Choose another: --port"}

      {:error, :eaddrnotavail} ->
        {:error, "#{:inet.ntoa(ip)} is not an address of this machine."}

      {:error, reason} ->
        {:error, "Cannot listen on port #{port}: #{:inet.format_error(reason)}"}
    end
  end

  # The signing secret is made once and kept with the rest of the state.
  defp secret_key_base do
    file = Loopyard.path("secret_key_base")

    case File.read(file) do
      {:ok, secret} when byte_size(secret) >= 64 ->
        String.trim(secret)

      _ ->
        secret = 48 |> :crypto.strong_rand_bytes() |> Base.url_encode64()
        Loopyard.write_private!(file, secret)
        secret
    end
  end

  defp announce(ip, port, opts) do
    asks =
      cond do
        not CLI.exposed?(ip) ->
          ""

        Password.set?() ->
          "\nEvery page asks for the password. Any user name will do.\n"

        true ->
          "\nNo password is set: anyone who can reach this address can use every agent and account here.\n"
      end

    say("""
    Loopyard is running. Open it at:
    #{Enum.map_join(CLI.addresses(ip, port), "\n", &("  " <> &1))}
    #{asks}\

    #{folders(CLI.runner_paths(opts), opts)}

    Everything is kept in #{Loopyard.home()}.
    Ctrl-C here, or "loopyard server stop" from anywhere, stops it.
    Agents keep working and are here when it starts again.
    """)
  end

  # Where agents on this machine may be started, said at start-up. It is where
  # they start, not a sandbox, and the words do not claim more.
  defp folders(paths, opts) do
    listed = Enum.map_join(paths, ", ", &Loopyard.Folders.tilde/1)

    if Keyword.has_key?(opts, :path),
      do: "Agents on this machine may be started in #{listed}.",
      else:
        "Agents on this machine may be started in #{listed}. Choose other folders with --path."
  end

  defp say(text), do: IO.puts(text)

  defp quit(text) do
    IO.puts(:stderr, text)
    System.halt(1)
  end

  defp local_runner do
    if Application.get_env(:loopyard, :local_runner), do: [Loopyard.LocalRunner], else: []
  end

  @impl true
  def config_change(changed, _new, removed) do
    LoopyardWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
