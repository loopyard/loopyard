defmodule Loopyard.Application do
  @moduledoc """
  Where the program starts. What it becomes depends on the command it was
  given (`Loopyard.CLI`): the server, a runner for a server elsewhere, or one
  of the short commands that say something and end.
  """
  use Application
  require Logger

  alias Loopyard.{CLI, Links, People}
  alias LoopyardRunner.{Login, Single}

  @impl true
  def start(_type, _args) do
    argv = CLI.argv()

    case CLI.parse(argv) do
      {:server, opts} ->
        serve(opts, argv != nil)

      {:runner, args} ->
        # From a checkout, or a program run without its kernel: the runner
        # in this program. The packed program starts `runner start` as a
        # kernel (`rel/launcher.sh`, `LoopyardKernel`).
        LoopyardRunner.Program.start(args, CLI.exe())
        Supervisor.start_link([], strategy: :one_for_one)

      {:runner_install, args} ->
        with exe when is_binary(exe) <- CLI.exe() || {:error, :checkout},
             {:ok, opts, pin, _credential} <-
               LoopyardRunner.CLI.prepare(args, say: &say/1, wait: false),
             home = LoopyardRunner.state_dir(),
             spec =
               Login.spec(
                 exe,
                 LoopyardRunner.CLI.install_flags(opts, pin),
                 Path.join(home, "runner.log")
               ),
             # A runner started by hand goes first, or the one launchd starts
             # finds it holding its folder, stops, and is started again.
             :ok <-
               Login.install(:runner, spec,
                 stop: fn -> Single.stop(Path.join(home, "runner.sock")) end
               ),
             {:allowed, words} <- LoopyardRunner.CLI.follow(pin, &say/1) do
          say("""
          #{words}
          Start at login is on: it runs in the background now, at every login, and again if it ends.
          Agents may be started in #{Enum.join(opts[:path], ", ")}.
          Its log is #{Path.join(home, "runner.log")}.
          To stop it: #{Path.join(Path.dirname(exe), "loopyard")} runner uninstall
          """)

          System.halt(0)
        else
          {:error, :checkout} ->
            quit("Only the packed loopyard program can be installed, not a checkout.")

          {:error, text} when is_binary(text) ->
            quit(LoopyardRunner.CLI.failed(args, text))

          {:gone, text} ->
            Login.uninstall(:runner)
            quit(text)

          _ ->
            quit("Not installed.")
        end

      :runner_uninstall ->
        result = Login.uninstall(:runner)
        # The processes its keepers held past it end too: nothing of
        # Loopyard is left running (`LoopyardRunner.Keeper`).
        LoopyardRunner.Procs.end_all()

        case result do
          :ok -> say("The runner has stopped, with its agents, and no longer starts at login.")
          :not_installed -> say("No runner was set to start at login.")
          {:error, text} -> quit(text)
        end

        System.halt(0)

      {:mcp, args} ->
        # stdout is the MCP stream, so nothing else may be written to it.
        :logger.remove_handler(:default)

        spawn(fn ->
          Process.group_leader(self(), Process.whereis(:user))
          System.halt(if LoopyardRunner.MCP.main(args) == :ok, do: 0, else: 1)
        end)

        Supervisor.start_link([], strategy: :one_for_one)

      {:install_agent, args} ->
        spawn(fn ->
          Process.group_leader(self(), Process.whereis(:user))
          System.halt(LoopyardRunner.Tools.main(args))
        end)

        Supervisor.start_link([], strategy: :one_for_one)

      {:acp, args} ->
        # stdout is the agent's stream to Loopyard, so nothing else may be written to it.
        :logger.remove_handler(:default)

        spawn(fn ->
          Process.group_leader(self(), Process.whereis(:user))
          System.halt(LoopyardRunner.Acp.main(args))
        end)

        Supervisor.start_link([], strategy: :one_for_one)

      {:link, opts} ->
        put_home(opts)
        # Beside a server that may be running: read from its files.
        say(
          sign_in_link(
            opts[:port] || CLI.running_port(),
            Loopyard.Store.on_disk(Loopyard.Person),
            CLI.running_origins()
          )
        )

        System.halt(0)

      {:open, opts} ->
        put_home(opts)

        # Beside the server, as `server link` is: being able to run this on
        # its machine is the proof.
        if Single.running?(server_socket()) do
          port = opts[:port] || CLI.running_port()
          {code, what} = way_in(Loopyard.Store.on_disk(Loopyard.Person))
          url = "http://localhost:#{port}/join/#{code}"

          say("""
          #{what} Opening Loopyard in your browser:
            #{url}

          No browser came up? Open that link yourself. It works once, within the hour.
          On a phone or another computer instead: #{CLI.command("server link")}
          """)

          browse(url)
          System.halt(0)
        else
          quit(
            """
            Loopyard is not running out of #{Loopyard.home()}.
            Start it, and it prints the way in: loopyard
            """
            |> String.trim_trailing()
          )
        end

      {:shell, machine, opts} ->
        put_home(opts)

        # Beside the server, through its own socket file
        # (`Loopyard.Terminals.Local`), as `server stop` is.
        spawn(fn ->
          {status, text} = Loopyard.Terminals.Command.run(machine)
          if text != "", do: IO.puts(:stderr, text)
          System.halt(status)
        end)

        Supervisor.start_link([], strategy: :one_for_one)

      {:install, opts} ->
        put_home(opts)
        port = opts[:port] || 4040
        {:ok, ip} = CLI.address(opts[:bind] || (opts[:lan] && "0.0.0.0") || "127.0.0.1")

        # Whatever keeps this port's server now goes first (the agent as it
        # was, or loopyard-live's job), then one started by hand, then the
        # agent is loaded: one keeper.
        with exe when is_binary(exe) <- CLI.exe() || {:error, :checkout},
             :ok <-
               Login.install(
                 {:server, port},
                 CLI.login_spec(exe, opts, port),
                 stop: fn -> Single.stop(server_socket()) end
               ) do
          say("""
          Loopyard now runs on this Mac by itself: from now, at every login, and again if it ends.
          Open it at:
          #{Enum.map_join(CLI.addresses(ip, port), "\n", &("  " <> &1))}

          #{folders(CLI.runner_paths(opts), opts)}

          Its log is #{server_log()}.
          After putting a new loopyard file in place: loopyard server stop (it starts afresh).
          To end this: #{CLI.command("server uninstall" <> port_flag(port))}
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

      {:uninstall, opts} ->
        put_home(opts)

        case Login.uninstall({:server, opts[:port] || CLI.running_port()}) do
          :ok -> say("Loopyard has stopped and no longer starts at login. Agents keep working.")
          :not_installed -> say("Loopyard was not set to start at login.")
          {:error, text} -> quit(text)
        end

        System.halt(0)

      {:stop, opts} ->
        put_home(opts)
        # The server first: it starts a runner whenever it sees none, so one
        # stopped before it was replaced on its way down, and ran on alone.
        server = Single.stop(server_socket())
        runner = opts[:agents] && Single.stop(Loopyard.path(["runner", "runner.sock"]))
        # Its agents' processes are held by keepers, which outlive the
        # runner by design: asked to stop the agents too, they are ended.
        if opts[:agents], do: Loopyard.LocalRunner.end_kept()

        case {server, runner} do
          {:ok, :ok} ->
            say("Loopyard and this machine's agents have stopped.")

          {:ok, _} ->
            if Login.installed?({:server, CLI.running_port()}),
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

      # A build asking the server beside it to take it as it runs
      # (`Loopyard.Deploy`), and what a deploy asks of the home's files.
      {:take, opts} ->
        put_home(opts)
        spawn(fn -> System.halt(Loopyard.Deploy.Client.run(&say/1)) end)
        Supervisor.start_link([], strategy: :one_for_one)

      {:format, _opts} ->
        say(to_string(Loopyard.Format.current()))
        System.halt(0)

      {:undo, opts} ->
        put_home(opts)
        undo(opts[:to])

      :version ->
        # The build too, as the server knows builds: a runner checks a new
        # program says the build it was given before it tries it.
        say(
          "loopyard " <>
            CLI.version() <> if(b = LoopyardRunner.Upgrade.own(), do: " (build #{b})", else: "")
        )

        System.halt(0)

      :help ->
        say(CLI.usage())
        System.halt(0)

      {:error, text} ->
        quit(text <> "\n\n" <> CLI.usage())
    end
  end

  # The home taken back to what an older build reads, by the build that
  # brought it on, while no server runs out of it.
  defp undo(to) do
    home = Loopyard.home()

    cond do
      Single.running?(server_socket()) ->
        quit("Loopyard is running out of #{home}. Stop it first.")

      to == nil or Loopyard.Format.of(home) <= to ->
        System.halt(0)

      true ->
        case Loopyard.Format.back(home) do
          {:ok, :undone} ->
            say("The home's migrate step is undone.")

          {:ok, :restored} ->
            say(
              "The home's files are restored from the snapshot; what was there since is kept in #{Loopyard.Snapshot.dir(home)}/after."
            )

          {:ok, :nothing} ->
            say("There is no snapshot to restore.")

          {:error, text} ->
            quit(text)
        end

        System.halt(0)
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

    with :ok <- short_home(),
         :ok <- only_one(),
         # One Loopyard to a port on this machine, whatever its home: held
         # before anything listens, so two starting at once cannot both.
         :ok <- Loopyard.PortLock.hold(port, ip),
         :ok <- Loopyard.Format.upgrade(Loopyard.home()),
         :ok <- free(ip, port),
         :ok <- if(CLI.exposed?(ip), do: free(loopback(ip), port), else: :ok),
         :ok <- Links.sweep() do
      Loopyard.Inference.Listed.open()
      Application.put_env(:loopyard, :port, port)
      # For `loopyard server link`, run beside it without --port.
      Loopyard.write_private!(Loopyard.path("port"), Integer.to_string(port))
      Application.put_env(:loopyard, :runner_paths, CLI.runner_paths(opts))
      # What turning start at login on writes for this server, from its
      # machine's page, when it has no launchd agent yet: this start, as
      # `server install` would write it. None from a checkout.
      Application.put_env(
        :loopyard,
        :login_spec,
        (exe = CLI.exe()) && CLI.login_spec(exe, opts, port)
      )

      # A proxy in front passes its own name on; plain http answers to it
      # too (`LoopyardWeb.Hosts`).
      with url when is_binary(url) <- opts[:url],
           %URI{host: host, scheme: scheme} when is_binary(host) <- URI.parse(url) do
        Application.put_env(:loopyard, :hosts, [String.downcase(host)])
        # What it passes on is https where the browser is (`LoopyardWeb.Hosts.proxied/2`).
        if scheme == "https",
          do: Application.put_env(:loopyard, :https_hosts, [String.downcase(host)])
      end

      with text when is_binary(text) <- opts[:ports],
           {:ok, range} <- CLI.ports(text),
           do: Application.put_env(:loopyard, :ports, range)

      Application.put_env(
        :loopyard,
        LoopyardWeb.Endpoint,
        Application.get_env(:loopyard, LoopyardWeb.Endpoint, [])
        |> Keyword.drop([:http, :https])
        |> Keyword.merge(listeners(ip, port))
        |> Keyword.merge(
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
        children(%{
          single: server_socket(),
          deploy: Loopyard.Deploy.socket(),
          terminals: Loopyard.Terminals.Local.socket(),
          guide: guide(ip, port),
          link: machine_link(ip, port),
          kernels: kernel_link(ip, port),
          remote: remote(opts),
          local?: Application.get_env(:loopyard, :local_runner) == true
        })

      # rest_for_one: the endpoint (and with it every runner's socket) comes up
      # only after the things a runner's first message needs.
      with {:ok, pid} <-
             Supervisor.start_link(children, strategy: :rest_for_one, name: Loopyard.Supervisor) do
        if commanded?, do: announce(ip, port, opts)
        # The parsers code is most often in, ready before the first page
        # with code on it (a test server has no need of them).
        if commanded?, do: Loopyard.Code.warm()
        {:ok, pid}
      end
    else
      {:error, text} -> if commanded?, do: quit(text), else: raise(text)
    end
  end

  @doc """
  The server's parts, in the order they start. Only what it is given
  decides them: `mix package` works them out too, so that a deploy knows
  whether they changed (`Loopyard.Deploy.Manifest`).
  """
  def children(at) do
    # Several agents moved to one machine, one after another; and every
    # machine brought up to date, one at a time. Last: they need everything
    # above, and nothing is started again with them.
    # Telling people who are elsewhere (`Loopyard.Alerts`).
    [
      {Single, path: at.single, name: Loopyard.Single},
      {Phoenix.PubSub, name: Loopyard.PubSub},
      # Takes new code as the server runs. Before the parts it replaces, so
      # none of them ending takes it along.
      {Loopyard.Deploy, path: at.deploy},
      Loopyard.Store,
      Loopyard.Vitals,
      Loopyard.SignInLog,
      Loopyard.Pairing,
      Loopyard.Machines,
      Loopyard.Kernels,
      Loopyard.WireWatch,
      {Registry, keys: :unique, name: Loopyard.Agents.Registry},
      # Each agent holds back its own starts when it keeps ending
      # (`Loopyard.Agents.Server`); the count here is for all of them at
      # once, and one agent must not reach it and end the server.
      {DynamicSupervisor,
       name: Loopyard.Agents.Supervisor,
       strategy: :one_for_one,
       max_restarts: 1_000,
       max_seconds: 5},
      {Registry, keys: :unique, name: Loopyard.Attached.Previews},
      {Registry, keys: :unique, name: Loopyard.Arriving.Writers},
      Loopyard.Ports.Grants,
      Loopyard.Ports,
      # Shells on machines (`Loopyard.Terminals`), and `loopyard shell`'s
      # way in on this Mac.
      {Registry, keys: :unique, name: Loopyard.Terminals.Registry},
      {DynamicSupervisor, name: Loopyard.Terminals.Supervisor, strategy: :one_for_one},
      Loopyard.Terminals,
      {Loopyard.Terminals.Local, path: at.terminals},
      # Machines' screens (`Loopyard.Screens`).
      {Registry, keys: :unique, name: Loopyard.Screens.Registry},
      {DynamicSupervisor, name: Loopyard.Screens.Supervisor, strategy: :one_for_one},
      Loopyard.Screens,
      Loopyard.SignIn,
      Loopyard.CodexSignIn,
      Loopyard.GeminiSignIn,
      Loopyard.Installs,
      # One version of each coding agent for every machine.
      {Task.Supervisor, name: Loopyard.Harnesses.Tasks},
      Loopyard.Harnesses,
      # One sign-in of each account for every machine.
      Loopyard.SignIns,
      {PartitionSupervisor,
       child_spec: Loopyard.ImageDelivery, name: Loopyard.ImageDelivery, partitions: 2},
      LoopyardWeb.Presence,
      LoopyardWeb.Endpoint
    ] ++
      if(at.guide, do: [{LoopyardWeb.Guide, at.guide}], else: []) ++
      if(at.link, do: [{Loopyard.RunnerLink, at.link}], else: []) ++
      if(at.kernels, do: [{Loopyard.KernelLink, at.kernels}], else: []) ++
      [{Loopyard.Remote, at.remote}] ++
      if(Application.get_env(:loopyard, :remote_renewal, true),
        do: [{Loopyard.Remote.Renewal, name: Loopyard.Remote.Renewal}],
        else: []
      ) ++
      if(at.local?, do: [Loopyard.RunnerLink, Loopyard.LocalRunner], else: []) ++
      [Loopyard.Moves.Turns, Loopyard.Moves.Queue, Loopyard.Moves.Sources, Loopyard.Updates] ++
      [{Task.Supervisor, name: Loopyard.Alerts.Tasks}, Loopyard.Alerts]
  end

  @doc "A server with every part, for `children/1` when there is none running."
  def example do
    ip = {0, 0, 0, 0}

    %{
      single: "server.sock",
      deploy: "deploy.sock",
      terminals: "shell.sock",
      guide: {ip, 1},
      link: {:network, ip, 2},
      kernels: {:network, ip, 3},
      remote: [],
      local?: true
    }
  end

  @doc """
  Where the server listens, as the endpoint's `http` and `https` settings.

  Plain HTTP only on loopback, where nothing crosses a network: the app and
  the runner on this machine use it. Reached from anywhere else, the server
  speaks only TLS, with its own key (`Loopyard.ServerKey`), on the same port.
  Both listen on that one port: the loopback listener takes connections to
  127.0.0.1 and the other takes the rest, which macOS and Linux both allow
  when each socket says `reuseport`. A program that does not say it is still
  refused the port.
  """
  def listeners(ip, port) do
    if CLI.exposed?(ip) do
      :ok = Loopyard.ServerKey.ensure!()
      shared = [thousand_island_options: [transport_options: [reuseport: true]]]

      [
        http: [ip: loopback(ip), port: port] ++ shared,
        https:
          [
            ip: ip,
            port: port,
            certfile: Loopyard.ServerKey.certfile(),
            keyfile: Loopyard.ServerKey.keyfile(),
            cipher_suite: :strong,
            # HTTP/1.1 only. Safari on a phone, on its first request after
            # its certificate warning, sends an HTTP/2 header with no value
            # that Bandit 1.12 falls over on (`:binary.match(nil, …)`), and
            # the phone shows a blank page until it is reloaded. Nothing
            # here needs HTTP/2: pages are small and the rest is one socket.
            http_2_options: [enabled: false]
          ] ++ shared
      ]
    else
      [http: [ip: ip, port: port]]
    end
  end

  # The plain-http page before the certificate warning (`LoopyardWeb.Guide`),
  # on the next port up, only when other devices can reach this server. If
  # that port is taken, Add a device falls back to the guide on loopyard.ai.
  defp guide(ip, port) do
    # Held like the main port (`Loopyard.PortLock`), so two servers
    # starting at once never both take it.
    with true <- CLI.exposed?(ip),
         :ok <- free(ip, port + 1),
         :ok <- Loopyard.PortLock.hold(port + 1, ip) do
      Application.put_env(:loopyard, :guide_port, port + 1)
      {ip, port + 1}
    else
      _ ->
        Application.delete_env(:loopyard, :guide_port)
        nil
    end
  end

  # Where runners on other machines link (`Loopyard.RunnerLink`): TLS with
  # this server's key, at the address it listens at, two ports up. Held like
  # the main port. A server whose link port is taken still starts, says so,
  # and its Add a machine page has no line to give.
  defp machine_link(ip, port) do
    link = Loopyard.RunnerLink.network_port(port)

    with :ok <- free(ip, link),
         :ok <- Loopyard.PortLock.hold(link, ip) do
      Application.put_env(:loopyard, :link_port, link)
      Application.put_env(:loopyard, :link_ip, ip)
      {:network, ip, link}
    else
      {:error, text} ->
        Logger.warning("machine link: not listening, so no other machine can join: #{text}")
        Application.delete_env(:loopyard, :link_port)
        Application.delete_env(:loopyard, :link_ip)
        nil
    end
  end

  # Where machines' kernels link (`Loopyard.KernelLink`): beside the machine
  # link, one port up, held the same way. Without it, kernels wait and run
  # what they have; runners are not touched.
  defp kernel_link(ip, port) do
    link = Loopyard.KernelLink.port(port)

    with :ok <- free(ip, link),
         :ok <- Loopyard.PortLock.hold(link, ip) do
      Application.put_env(:loopyard, :kernel_port, link)
      {:network, ip, link}
    else
      {:error, text} ->
        Logger.warning("kernel link: not listening, so no machine's kernel can reach it: #{text}")
        Application.delete_env(:loopyard, :kernel_port)
        nil
    end
  end

  defp loopback(ip) when tuple_size(ip) == 8, do: {0, 0, 0, 0, 0, 0, 0, 1}
  defp loopback(_ip), do: {127, 0, 0, 1}

  defp put_home(opts) do
    home =
      Path.expand(opts[:home] || Application.get_env(:loopyard, :home) || "~/.loopyard2")

    Application.put_env(:loopyard, :home, home)
    File.mkdir_p!(home)
    File.chmod(home, 0o700)
  end

  @doc """
  A link that lets the owner in, made on the server's own machine: being
  able to run this there is the proof. On a Loopyard nobody has set up it
  makes the first person; otherwise it signs a new device in as the first
  owner. Works once, for an hour. Returned as what to say.
  """
  def sign_in_link(port, people \\ People.list(), origins \\ nil),
    do: elem(sign_in(port, people, origins), 0)

  @doc """
  The same, as `{what to say, the link for another device or nil}`.
  `origins` are the https addresses other devices reach this server at
  (by default, every address of this machine on `port`): for those the link
  goes by way of the guide (`Loopyard.Connect.guide/1`), since a browser
  warns about the server's certificate before the server can explain it.
  """
  def sign_in(port, people, origins) do
    origins =
      origins ||
        {0, 0, 0, 0} |> CLI.addresses(port) |> Enum.filter(&String.starts_with?(&1, "https://"))

    {code, what} = way_in(people)

    far = with [origin | _] <- origins, do: Loopyard.Connect.guide("#{origin}/join/#{code}")

    elsewhere =
      if is_binary(far) do
        """

        On a phone or another computer, open this instead. It is a short guide
        that then leads to this server:
          #{far}

        If you are passing this on to someone (an agent that started Loopyard
        for them, say), give them that guide link and tell them three things:
        to open it in Safari or their usual browser, not a browser inside
        another app; that their browser will warn about the certificate,
        because this server made its own, and that going on is expected and the
        connection is still encrypted; and that the link works once.
        """
      else
        ""
      end

    text = """
    #{what} On this machine, open:
      http://localhost:#{port}/join/#{code}
    #{elsewhere}
    The link works once, within the hour.
    """

    {text, if(is_binary(far), do: far)}
  end

  # The owner's one-time way in, as `{code, what it does}`.
  defp way_in(people) do
    case Enum.find(people, &People.owner?/1) do
      nil ->
        {Links.mint("owner", 60 * 60_000), "Set Loopyard up."}

      owner ->
        {Links.mint("device", %{person_id: owner.id}, 60 * 60_000), "Sign in as #{owner.name}."}
    end
  end

  # The machine's own browser, where there is a way to ask for it. It is
  # handed a page kept in the home (owner-only) that goes on to the link, not
  # the link itself: a command's words can be read by anyone on the machine
  # while it runs, and the link lets its holder in.
  defp browse(url) do
    case System.find_executable("open") || System.find_executable("xdg-open") do
      nil ->
        :ok

      opener ->
        page = Loopyard.path("open.html")
        to = Plug.HTML.html_escape(url)

        Loopyard.write_private!(page, """
        <!doctype html>
        <meta charset="utf-8">
        <meta http-equiv="refresh" content="0; url=#{to}">
        <title>Opening Loopyard</title>
        <p>Opening Loopyard. <a href="#{to}">Go on</a> if nothing happens.</p>
        """)

        System.cmd(opener, [page], stderr_to_stdout: true)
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
      do: {:error, already_running()},
      else: :ok
  end

  @doc """
  What is said to someone who starts Loopyard where it is already going:
  most often they wanted to get to it, so that comes first.
  """
  def already_running do
    open = CLI.command("open")
    stop = CLI.command("server stop")
    help = CLI.command("help", home?: false)

    # Each command on a line of its own, so it is copied whole and a narrow
    # terminal does not fold what it does into it.
    """
    Loopyard is already running on this machine.

      Address   http://localhost:#{CLI.running_port()}
      Records   #{Loopyard.home()}

    Open it in your browser, signed in. The way back in if you are locked out:
      #{open}

    Stop it. Agents keep working, and it can be started again:
      #{stop}

    Everything else:
      #{help}
    """
    |> String.trim_trailing()
  end

  # Said here, in a sentence, so that a port in use is not a page of crash
  # report.
  defp origins(nil), do: :conn

  defp origins(url) do
    {:ok, origin} = CLI.origin(url)
    [origin]
  end

  @doc false
  # Whether this server may listen at `ip`:`port`: `:ok`, or why not.
  def free(ip, port) do
    family = if tuple_size(ip) == 8, do: [:inet6], else: []

    case :gen_tcp.listen(port, family ++ [ip: ip, reuseaddr: true]) do
      {:ok, socket} ->
        :gen_tcp.close(socket)

        # A listen can be allowed beside one already there: one bound to a
        # single address (or saying `reuseport`) shares the port, and takes
        # the connections meant for this server. So anything answering at
        # the port, at any address it would be reached at, is in use too.
        case Enum.find(reached_at(ip), &answers?(&1, port)) do
          nil ->
            :ok

          taken ->
            {:error,
             "Port #{port} is already answering at #{:inet.ntoa(taken)}. Is another Loopyard running? Choose another: --port"}
        end

      {:error, :eaddrinuse} ->
        {:error, "Port #{port} is in use. Is Loopyard already running? Choose another: --port"}

      {:error, :eaddrnotavail} ->
        {:error, "#{:inet.ntoa(ip)} is not an address of this machine."}

      {:error, reason} ->
        {:error, "Cannot listen on port #{port}: #{:inet.format_error(reason)}"}
    end
  end

  # The addresses a server listening at `ip` is reached at: every address of
  # this machine for an address that is all of them.
  defp reached_at({0, 0, 0, 0}) do
    case :inet.getifaddrs() do
      {:ok, ifs} ->
        for {_name, opts} <- ifs, {:addr, {_, _, _, _} = addr} <- opts, uniq: true, do: addr

      _ ->
        [{127, 0, 0, 1}]
    end
  end

  defp reached_at(ip), do: [ip]

  @doc false
  # Whether something accepts connections at `ip`:`port` right now.
  def answers?(ip, port) do
    case :gen_tcp.connect(ip, port, [:binary, active: false], 300) do
      {:ok, socket} ->
        :gen_tcp.close(socket)
        true

      _ ->
        false
    end
  end

  # The signing secret is made once and kept with the rest of the state.
  defp secret_key_base do
    file = Loopyard.path("secret_key_base")

    case File.read(file) do
      {:ok, secret} when byte_size(secret) >= 64 ->
        String.trim(secret)

      # There but not whole: not replaced, since every session would end.
      {:ok, _} ->
        raise "#{file} is there but too short to be this server's signing secret. " <>
                "Put it back. Moving it away starts a new one and signs every browser out (the app signs itself back in)."

      {:error, reason} when reason != :enoent ->
        raise "#{file} could not be read (#{reason}). Not replaced, since every session would end."

      {:error, :enoent} ->
        secret = 48 |> :crypto.strong_rand_bytes() |> Base.url_encode64()
        Loopyard.write_private!(file, secret)
        secret
    end
  end

  defp announce(ip, port, opts) do
    origins = Enum.map(Loopyard.Connect.addresses(), &elem(&1, 0))
    # For `loopyard server link`, run beside it: the addresses this server
    # really answers at, so it never offers one that is not listening.
    Loopyard.write_private!(Loopyard.path("origins"), Enum.join(origins, "\n"))

    {setup, guide} =
      if People.any?() do
        {"", nil}
      else
        {text, guide} = sign_in(port, People.list(), origins)
        {"\n" <> text, guide}
      end

    if Loopyard.Demo.open?(), do: say(Loopyard.Demo.warning())

    say("""
    Loopyard is running. Open it at:
    #{Enum.map_join(CLI.addresses(ip, port), "\n", &("  " <> &1))}
    #{setup}#{key_line(ip, guide)}\

    #{folders(CLI.runner_paths(opts), opts)}

    Everything is kept in #{Loopyard.home()}.
    Ctrl-C here, or "loopyard server stop" from anywhere, stops it.
    Agents keep working and are here when it starts again.#{at_login_line(port)}
    """)
  end

  # Started by hand from the packed program, with no login item for its
  # port: it does not come back after a restart. Said, never done for the
  # person.
  defp at_login_line(port) do
    kind = {:server, port}

    if CLI.exe() && Login.system().mac?() && Login.started_by(kind) == {"hand", nil} &&
         not Login.installed?(kind),
       do:
         "\n\nIt will not come back after this Mac restarts. To have it start at login, " <>
           "turn on Start at login on this machine's page in Loopyard.",
       else: ""
  end

  # Beyond loopback the server speaks only TLS with a certificate nobody
  # signed; what proves it is this server is its key. Said at start-up so
  # the owner can compare it with what a runner or the app shows.
  # And a QR code a phone's camera opens the Loopyard app with, pointed here
  # and holding the key (`Loopyard.Connect`), for the first address.
  defp key_line(ip, guide) do
    if CLI.exposed?(ip) do
      qr =
        case {guide, Loopyard.Connect.addresses()} do
          # Nobody is set up yet: the code is the setup link's guide, for a
          # phone's camera.
          {guide, _} when is_binary(guide) ->
            "\nTo set it up from a phone, point its camera here:\n\n" <>
              Loopyard.Connect.terminal(guide) <> "\n"

          {nil, [{origin, kind} | _]} ->
            "\nTo open this Loopyard in the Loopyard app (#{kind}), point a phone's camera here,\n" <>
              "or open Add a device in Loopyard:\n\n" <>
              Loopyard.Connect.terminal(Loopyard.Connect.link(origin)) <> "\n"

          _ ->
            ""
        end

      "\nThis server's key: #{Loopyard.ServerKey.pin()}\n" <> qr
    else
      ""
    end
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

  defp port_flag(4040), do: ""
  defp port_flag(port), do: " --port #{port}"

  defp server_log, do: CLI.server_log()

  # Under -noshell standard output is not in unicode mode, and a QR code's
  # blocks would be printed as escapes. Said once, then everything is text.
  defp say(text) do
    :io.setopts(:standard_io, encoding: :unicode)
    IO.puts(text)
  end

  defp quit(text), do: LoopyardRunner.Program.quit(text)

  # Reached from anywhere through a relay: the one named here (`--relay`), or
  # the one the owner chose on the Remote access page.
  defp remote(opts) do
    case opts[:relay] && CLI.relay(opts) do
      {:ok, remote} -> remote
      _ -> []
    end
  end

  @impl true
  def config_change(changed, _new, removed) do
    LoopyardWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
