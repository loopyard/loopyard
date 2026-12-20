defmodule LoopyardRunner.Login do
  @moduledoc """
  Loopyard as something a Mac keeps running: started at login, started
  again if it ends, with no terminal window to keep open.

  That is one launchd agent, a small file in `~/Library/LaunchAgents` that
  runs `loopyard server start` (the server, `:server`) or `loopyard runner
  start` (a runner for a server elsewhere, `:runner`) with the flags it was
  installed with. launchd does the keeping; nothing here watches anything.

  ## Start at login, as a setting

  Each machine's page shows whether Loopyard there starts at login, as
  launchd says it now (`report/2`), never as a wish kept somewhere else:

    * `"on"`: the file is there, launchd has it loaded, and it is not
      turned off;
    * `"waiting"`: the file is there and not turned off, but launchd has
      not loaded it (it is loaded at the next login);
    * `"off"`: turned off (`launchctl disable`);
    * `"none"`: there is no file.

  with how this very process was started (`"self"`: by that agent, by hand,
  or by another launchd job), and the two things that decide whether a
  restart comes back without anyone: automatic login and FileVault.

  Off is `launchctl disable`, on is `launchctl enable` (`set/3`). Disabling
  is launchd's own way to say "do not load this at login": it is kept by
  launchd across restarts, it leaves the file (and the flags in it) as it
  was, and it does not touch the job that is loaded now, so the process
  carrying the request keeps running until the Mac restarts or it is
  stopped. The other ways both fail that: rewriting the file with RunAtLoad
  off means nothing until the job is loaded again, and loading it again
  ends the process doing it; removing the file loses the flags, which "on"
  would have to make up again.

  On never loads the job while this process was started by hand: the one
  launchd started would find this one holding its folder
  (`LoopyardRunner.Single`) and stop, and launchd would start it again
  every ten seconds. It is loaded at the next login instead. Installing
  (`install/4`) turns a disabled job on first, or launchd refuses to load it.

  Every call to the system goes through `system/0`: `LoopyardRunner.Login.Mac`,
  or `LoopyardRunner.Login.Fake` in tests, which records what would be
  run and writes the files into a folder of its own.
  """

  # Loopyard 1 runs on these names without the 2; the two must not take
  # each other's place.
  @labels %{server: "ai.loopyard2.server", runner: "ai.loopyard2.runner"}

  @doc "The module that talks to the system: `LoopyardRunner.Login.Mac` unless configured."
  def system, do: Application.get_env(:loopyard_runner, :login_system, LoopyardRunner.Login.Mac)

  def label(kind), do: Map.fetch!(@labels, kind)
  def file(kind), do: Path.join(system().agents_dir(), label(kind) <> ".plist")
  def installed?(kind), do: File.exists?(file(kind))

  @doc """
  The launchd agent, as text. `flags` are the words after `words`
  (`server start`). The PATH is the one of the terminal it was installed
  from, so agents find what that terminal finds; launchd's own is nearly
  empty.
  """
  def plist(exe, flags, path, log, label \\ @labels.server, words \\ ["server", "start"]) do
    args =
      Enum.map_join([exe | words ++ flags], "\n", &"    <string>#{xml(&1)}</string>")

    """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
      <key>Label</key>
      <string>#{label}</string>
      <key>ProgramArguments</key>
      <array>
    #{args}
      </array>
      <key>EnvironmentVariables</key>
      <dict>
        <key>PATH</key>
        <string>#{xml(path)}</string>
      </dict>
      <key>RunAtLoad</key>
      <true/>
      <key>KeepAlive</key>
      <true/>
      <key>ProcessType</key>
      <string>Interactive</string>
      <key>StandardOutPath</key>
      <string>#{xml(log)}</string>
      <key>StandardErrorPath</key>
      <string>#{xml(log)}</string>
    </dict>
    </plist>
    """
  end

  defp xml(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  @doc """
  What `kind` runs at login: `%{exe:, flags:, log:}`, the program, the
  flags after `server start` or `runner start`, and where its output goes.
  """
  def spec(exe, flags, log), do: %{exe: exe, flags: flags, log: log}

  @doc """
  Write the agent for `kind` and hand it to launchd, which starts it at
  once, at every login, and again if it ends.
  """
  def install(kind, %{exe: exe, flags: flags, log: log}) do
    with :ok <- mac() do
      write(kind, exe, flags, log)
      launchctl(["bootout", service(kind)])
      # Turned off on the machine's page before: installing turns it on.
      launchctl(["enable", service(kind)])

      case launchctl(["bootstrap", target(), file(kind)]) do
        {_, 0} -> :ok
        {out, _} -> {:error, "launchd would not take it: " <> String.trim(out)}
      end
    end
  end

  @doc """
  Stop keeping `kind` going on this Mac. Its file goes first: a runner that
  takes itself off (removed, turned away) is stopped by the bootout, and
  must not leave a file that starts it again at the next login.
  """
  def uninstall(kind) do
    with :ok <- mac() do
      was = installed?(kind)
      File.rm(file(kind))
      launchctl(["bootout", service(kind)])
      if was, do: :ok, else: :not_installed
    end
  end

  @doc """
  Whether `kind` starts at login, as launchd says it now, with what decides
  whether a restart brings it back by itself. String keys, for a runner's
  facts. `spec` is what `set/3` would write when there is no file: without
  one (a checkout), `"installable"` is false.
  """
  def report(kind, spec \\ nil) do
    sys = system()

    if sys.mac?() do
      label = label(kind)
      present = installed?(kind)
      loaded = match?({_, 0}, launchctl(["print", service(kind)]))
      disabled = disabled?(launchctl(["print-disabled", target()]), label)
      {started_by, manager} = started_by(kind)

      service =
        cond do
          present and disabled -> "off"
          present and loaded -> "on"
          present -> "waiting"
          true -> "none"
        end

      user = sys.env("USER") || ""

      %{
        "service" => service,
        "self" => started_by,
        "auto_login" =>
          auto_login?(
            sys.cmd("/usr/bin/defaults", [
              "read",
              "/Library/Preferences/com.apple.loginwindow",
              "autoLoginUser"
            ]),
            user
          ),
        "filevault" => filevault(sys.cmd("/usr/bin/fdesetup", ["isactive"]))
      }
      |> put("manager", manager)
      |> put("installable", if(service == "none", do: spec != nil))
    else
      %{"service" => "unsupported"}
    end
  rescue
    error -> %{"service" => "unknown", "error" => Exception.message(error)}
  end

  @doc """
  Turn starting at login on or off for `kind`, and say how it stands then
  (`report/2`, with `"error"` when launchd refused). Off disables it, and
  this process keeps running; on enables it, writing the file from `spec`
  first when there is none.
  """
  def set(kind, on?, spec \\ nil) do
    with :ok <- mac(),
         :ok <- ours(kind),
         :ok <- if(on?, do: on(kind, spec), else: off(kind)) do
      report(kind, spec)
    else
      {:error, text} -> kind |> report(spec) |> Map.put("error", text)
    end
  end

  defp on(kind, spec) do
    with :ok <- written(kind, spec) do
      case launchctl(["enable", service(kind)]) do
        {_, 0} -> :ok
        {out, _} -> {:error, "launchd would not turn it on: " <> String.trim(out)}
      end
    end
  end

  defp off(kind) do
    if installed?(kind) do
      case launchctl(["disable", service(kind)]) do
        {_, 0} -> :ok
        {out, _} -> {:error, "launchd would not turn it off: " <> String.trim(out)}
      end
    else
      :ok
    end
  end

  defp written(kind, spec) do
    cond do
      installed?(kind) -> :ok
      spec == nil -> {:error, "Only the packed loopyard program can start at login."}
      true -> write(kind, spec.exe, spec.flags, spec.log)
    end
  end

  # Another launchd job keeps this process going (`loopyard-live`): this
  # setting is not the way to change that, and a second job would start a
  # second copy at login.
  defp ours(kind) do
    case started_by(kind) do
      {other, label} when other in ["submitted", "other"] ->
        {:error, "This is started by the launchd job #{label}, not by its own login item."}

      _ ->
        :ok
    end
  end

  defp write(kind, exe, flags, log) do
    words = if kind == :server, do: ["server", "start"], else: ["runner", "start"]
    File.mkdir_p!(Path.dirname(file(kind)))
    path = system().env("PATH") || ""
    File.write!(file(kind), plist(exe, flags, path, log, label(kind), words))
    :ok
  end

  @doc """
  How this process was started: `{"service", nil}` by its own agent,
  `{"hand", nil}` from a terminal (or anything else), and for the server
  also `{"submitted", label}`, a job handed to launchd with `launchctl
  submit` (as `loopyard-live` does: kept going, but gone after a restart),
  or `{"other", label}`, another login item.
  """
  def started_by(kind) do
    label = label(kind)

    case system().env("XPC_SERVICE_NAME") do
      ^label ->
        {"service", nil}

      name when kind == :server and is_binary(name) and name not in ["", "0"] ->
        if String.starts_with?(name, "application."),
          do: {"hand", nil},
          else: job(name)

      _ ->
        {"hand", nil}
    end
  end

  defp job(name) do
    case launchctl(["print", target() <> "/" <> name]) do
      {out, 0} -> if out =~ "(submitted by", do: {"submitted", name}, else: {"other", name}
      _ -> {"hand", nil}
    end
  end

  @doc """
  Whether `label` is turned off in what `launchctl print-disabled` printed:
  `"label" => disabled` (older macOS: `=> true`).
  """
  def disabled?({out, 0}, label) do
    Regex.match?(~r/"#{Regex.escape(label)}" => (disabled|true)\b/, out)
  end

  def disabled?(_answer, _label), do: false

  @doc """
  Whether this Mac logs `user` in by itself after a restart: what
  `defaults read /Library/Preferences/com.apple.loginwindow autoLoginUser`
  answered is that user. It fails when nobody is.
  """
  def auto_login?({out, 0}, user) when user != "", do: String.trim(out) == user
  def auto_login?(_answer, _user), do: false

  @doc "Whether FileVault is on, from `fdesetup isactive`'s exit: nil when it did not say."
  def filevault({_out, 0}), do: true
  def filevault({_out, 1}), do: false
  def filevault(_answer), do: nil

  defp put(map, _key, nil), do: map
  defp put(map, key, value), do: Map.put(map, key, value)

  defp mac do
    if system().mac?(),
      do: :ok,
      else: {:error, "Starting at login is only made for macOS so far."}
  end

  defp service(kind), do: target() <> "/" <> label(kind)
  defp target, do: "gui/" <> system().uid()
  defp launchctl(args), do: system().cmd("/bin/launchctl", args)
end

defmodule LoopyardRunner.Login.Mac do
  @moduledoc """
  The system `LoopyardRunner.Login` asks and changes: launchctl and the
  two read-only questions, run for real. Nothing else calls these.
  """

  def mac?, do: :os.type() == {:unix, :darwin}
  def agents_dir, do: Path.expand("~/Library/LaunchAgents")
  def env(name), do: System.get_env(name)

  def uid do
    {uid, 0} = System.cmd("/usr/bin/id", ["-u"])
    String.trim(uid)
  end

  def cmd(program, args) do
    System.cmd(program, args, stderr_to_stdout: true)
  rescue
    error -> {Exception.message(error), 127}
  end
end

defmodule LoopyardRunner.Login.Fake do
  @moduledoc """
  A stand-in for `LoopyardRunner.Login.Mac` in tests: launchd as a few
  sets (loaded, disabled, submitted), answers for automatic login and
  FileVault, and every command it was asked to run, in order. Its files go
  in a folder of its own. Unstarted, it is a Mac with nothing loaded.
  """
  use Agent

  @defaults %{
    dir: nil,
    uid: "501",
    mac: true,
    env: %{"USER" => "ana", "PATH" => "/usr/bin:/bin"},
    loaded: MapSet.new(),
    disabled: MapSet.new(),
    submitted: MapSet.new(),
    auto_login: nil,
    filevault: false,
    calls: []
  }

  @doc "Start it with `opts` over the defaults (`dir:` is required)."
  def start(opts) do
    Agent.start(fn -> Map.merge(@defaults, Map.new(opts)) end, name: __MODULE__)
  end

  def stop, do: if(Process.whereis(__MODULE__), do: Agent.stop(__MODULE__))
  def set(changes), do: Agent.update(__MODULE__, &Map.merge(&1, Map.new(changes)))
  def calls, do: Agent.get(__MODULE__, &Enum.reverse(&1.calls))
  def get(key), do: state()[key]

  defp state do
    if Process.whereis(__MODULE__),
      do: Agent.get(__MODULE__, & &1),
      else: Map.put(@defaults, :dir, Path.join(System.tmp_dir!(), "loopyard-fake-launch-agents"))
  end

  def mac?, do: state().mac
  def agents_dir, do: state().dir
  def uid, do: state().uid
  def env(name), do: state().env[name]

  def cmd(program, args) do
    if Process.whereis(__MODULE__) do
      Agent.get_and_update(__MODULE__, fn s ->
        {answer, s} = run(program, args, s)
        {answer, %{s | calls: [[program | args] | s.calls]}}
      end)
    else
      {answer, _} = run(program, args, state())
      answer
    end
  end

  defp run("/bin/launchctl", ["print", "gui/" <> rest], s) do
    label = rest |> String.split("/", parts: 2) |> List.last()

    cond do
      MapSet.member?(s.submitted, label) -> {{"path = (submitted by launchctl[1])", 0}, s}
      MapSet.member?(s.loaded, label) -> {{"path = #{s.dir}/#{label}.plist", 0}, s}
      true -> {{"Could not find service \"#{label}\"", 113}, s}
    end
  end

  defp run("/bin/launchctl", ["print-disabled", _target], s) do
    lines = Enum.map(s.disabled, &~s(\t\t"#{&1}" => disabled\n))
    {{"\tdisabled services = {\n#{lines}\t}\n", 0}, s}
  end

  defp run("/bin/launchctl", ["enable", service], s),
    do: {{"", 0}, %{s | disabled: MapSet.delete(s.disabled, label(service))}}

  defp run("/bin/launchctl", ["disable", service], s),
    do: {{"", 0}, %{s | disabled: MapSet.put(s.disabled, label(service))}}

  defp run("/bin/launchctl", ["bootout", service], s) do
    if MapSet.member?(s.loaded, label(service)),
      do: {{"", 0}, %{s | loaded: MapSet.delete(s.loaded, label(service))}},
      else: {{"Boot-out failed: 3: No such process", 3}, s}
  end

  defp run("/bin/launchctl", ["bootstrap", _target, file], s) do
    label = Path.basename(file, ".plist")

    if MapSet.member?(s.disabled, label),
      do: {{"Bootstrap failed: 119: Service is disabled", 119}, s},
      else: {{"", 0}, %{s | loaded: MapSet.put(s.loaded, label)}}
  end

  defp run("/usr/bin/defaults", _args, %{auto_login: nil} = s),
    do: {{"The domain/default pair does not exist", 1}, s}

  defp run("/usr/bin/defaults", _args, s), do: {{s.auto_login <> "\n", 0}, s}

  defp run("/usr/bin/fdesetup", ["isactive"], s),
    do: if(s.filevault, do: {{"true\n", 0}, s}, else: {{"false\n", 1}, s})

  defp run(_program, _args, s), do: {{"", 1}, s}

  defp label(service), do: service |> String.split("/") |> List.last()
end
